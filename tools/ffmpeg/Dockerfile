# Build environment for the bundled LGPL ffmpeg (PLAT-006).
#
# Build the image:
#   docker build -t zvr-ffmpeg-build tools/ffmpeg
# Build one target (writes dist/ffmpeg/<target>/ and dist/ffmpeg/sources/):
#   docker run --rm -v "$PWD":/work zvr-ffmpeg-build tools/ffmpeg/build.sh x86_64-linux
FROM ubuntu:26.04

ARG DEBIAN_FRONTEND=noninteractive
RUN apt-get update \
 && apt-get install -y --no-install-recommends \
      ca-certificates curl xz-utils bash perl python3 \
      build-essential pkg-config nasm cmake ninja-build \
      gcc-aarch64-linux-gnu g++-aarch64-linux-gnu \
      mingw-w64 \
      llvm \
 && rm -rf /var/lib/apt/lists/*

# --- Zig 0.17.1 as the macOS cross compiler (`zig cc`), same tarball as zvr-dev ---
ARG ZIG_VERSION=0.17.1
ARG ZIG_SHA256=3581863e3cbcfd0fce0efc682ce7e9e93da96668a977791d356a26d2a7e9b17a
RUN set -eu; \
    url="https://ziglang.org/download/${ZIG_VERSION}/zig-x86_64-linux-${ZIG_VERSION}.tar.xz"; \
    curl -fsSL -o /tmp/zig.tar.xz "$url"; \
    echo "${ZIG_SHA256}  /tmp/zig.tar.xz" | sha256sum -c -; \
    mkdir -p /opt/zig; \
    tar -xJf /tmp/zig.tar.xz -C /opt/zig --strip-components=1; \
    rm -f -- /tmp/zig.tar.xz; \
    ln -s /opt/zig/zig /usr/local/bin/zig
ENV ZIG_GLOBAL_CACHE_DIR=/tmp/zig-cache

ARG UID=1000
ARG GID=1000
RUN set -eu; \
    if getent passwd "${UID}" >/dev/null; then userdel -r "$(getent passwd "${UID}" | cut -d: -f1)"; fi; \
    if ! getent group "${GID}" >/dev/null; then groupadd -g "${GID}" dev; fi; \
    useradd -m -u "${UID}" -g "${GID}" -s /bin/bash dev
USER dev
WORKDIR /work
