# p3 development environment (Zig 0.17.1 / Vulkan lavapipe / shader tools /
# Quint + Apalache / GUI over WSLg / spec-kit).
#
# Build:
#   docker build -t p3-dev /home/kitamura/projects/p3/tools/devenv
#
# Run (mount the p3 checkout at /work; GUI goes to WSLg):
#   docker run --rm -it \
#     -v /home/kitamura/projects/p3:/work \
#     -e DISPLAY="$DISPLAY" -v /tmp/.X11-unix:/tmp/.X11-unix \
#     p3-dev
#
# Inside the container:
#   vulkaninfo --summary          # lavapipe must report apiVersion 1.4.x
#   zig build test --summary all
#   quint run --invariant=allInvariants --max-samples=1000 specs/005-simulation-comparison/layer_sync.qnt

FROM ubuntu:26.04

ARG DEBIAN_FRONTEND=noninteractive

# --- Base, shader tools, Vulkan runtime, GUI libraries, Java for Apalache ---
# - glslang-tools / spirv-tools: build.zig finds glslangValidator / spirv-val on PATH.
# - libvulkan1 + mesa-vulkan-drivers: p3 dlopens libvulkan.so.1; lavapipe is the
#   CPU Vulkan device used when no GPU is passed through.
# - vulkan-validationlayers: counted as `validation_errors` by the test suite.
# - libxcb1: p3 dlopens libxcb.so.1 for the GUI window.
# - zenity / kdialog: native file dialogs (kdialog pulls in KDE libraries).
# - openjdk-21-jre-headless: `quint verify` runs Apalache, which needs JDK >= 21.
# - ffmpeg: MP4 / WebM / MKV export (without it p3 falls back to a PNG sequence).
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl xz-utils git bash python3 \
      ffmpeg \
      glslang-tools spirv-tools \
      libvulkan1 mesa-vulkan-drivers vulkan-validationlayers vulkan-tools \
      libxcb1 zenity kdialog \
      nodejs npm \
      openjdk-21-jre-headless \
 && rm -rf /var/lib/apt/lists/*

# --- Zig 0.17.1 (official tarball, checksum from ziglang.org/download/index.json) ---
ARG ZIG_VERSION=0.17.1
ARG ZIG_SHA256=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a
RUN set -eu; \
    url="https://ziglang.org/download/${ZIG_VERSION}/zig-x86_64-linux-${ZIG_VERSION}.tar.xz"; \
    curl -fsSL -o /tmp/zig.tar.xz "$url"; \
    echo "${ZIG_SHA256}  /tmp/zig.tar.xz" | sha256sum -c -; \
    mkdir -p /opt/zig; \
    tar -xJf /tmp/zig.tar.xz -C /opt/zig --strip-components=1; \
    rm -f /tmp/zig.tar.xz; \
    ln -s /opt/zig/zig /usr/local/bin/zig; \
    zig version

# --- Quint (Apalache is downloaded by quint on the first `quint verify`) and Gemini CLI ---
ARG QUINT_VERSION=latest
ARG GEMINI_CLI_VERSION=latest
RUN npm install -g "@informalsystems/quint@${QUINT_VERSION}" "@google/gemini-cli@${GEMINI_CLI_VERSION}" \
 && npm cache clean --force

# --- uv + spec-kit (specify-cli) ---
COPY --from=ghcr.io/astral-sh/uv:0.13.14 /uv /uvx /bin/
ARG SPECKIT_REF=main
ENV UV_TOOL_BIN_DIR=/usr/local/bin \
    UV_TOOL_DIR=/opt/uv-tools
RUN uv tool install specify-cli --from "git+https://github.com/github/spec-kit.git@${SPECKIT_REF}"

# --- Non-root user matching the host's uid/gid so files in /work stay owned by you ---
ARG USERNAME=dev
ARG UID=1000
ARG GID=1000
RUN set -eu; \
    if getent passwd "${UID}" >/dev/null; then userdel -r "$(getent passwd "${UID}" | cut -d: -f1)"; fi; \
    if ! getent group "${GID}" >/dev/null; then groupadd -g "${GID}" "${USERNAME}"; fi; \
    useradd -m -u "${UID}" -g "${GID}" -s /bin/bash "${USERNAME}"

USER ${USERNAME}
WORKDIR /work

# Zig caches live in the home directory (not in the mounted checkout's .zig-cache only).
ENV ZIG_GLOBAL_CACHE_DIR=/home/${USERNAME}/.cache/zig

CMD ["bash"]
