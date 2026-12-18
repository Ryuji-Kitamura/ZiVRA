#!/usr/bin/env bash
# Builds the zvr bundle of one target (PLAT-007): the zvr executable, the bundled
# ffmpeg next to it, LICENSE, README.md and licenses/, as a zip (Windows) or a
# tar.gz (Linux, macOS) in dist/packages/.
#
# Run inside the zvr-dev image from the repository root, after
# tools/ffmpeg/build.sh <target> has written dist/ffmpeg/<target>/:
#   docker run --rm -v "$PWD":/work zvr-dev bash -c 'cd /work && tools/package.sh x86_64-linux'
set -euo pipefail

usage() {
    echo "usage: $0 <x86_64-linux|aarch64-linux|x86_64-windows|aarch64-macos|x86_64-macos>" >&2
    exit 2
}

[[ $# -eq 1 ]] || usage
target="$1"
case "${target}" in
    x86_64-linux | aarch64-linux | aarch64-macos | x86_64-macos) exe_suffix="" ;;
    x86_64-windows) exe_suffix=".exe" ;;
    *) usage ;;
esac

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "${repo_root}"

ffmpeg_bin="dist/ffmpeg/${target}/ffmpeg${exe_suffix}"
if [[ ! -f "${ffmpeg_bin}" ]]; then
    echo "error: ${ffmpeg_bin} not found; run tools/ffmpeg/build.sh ${target} first" >&2
    exit 1
fi

prefix="dist/zvr-build/${target}"
# Linux needs glibc: Zig's default for `*-linux` is static musl, which cannot
# load libvulkan.so.1 at run time.
zig_target="${target}"
[[ "${target}" == *-linux ]] && zig_target="${target}-gnu"
zig build -Dtarget="${zig_target}" -Doptimize=ReleaseFast --prefix "${prefix}"

name="zvr-${target}"
stage_root="dist/packages/stage"
stage="${stage_root}/${name}"
rm -rf -- "${stage:?}"
mkdir -p -- "${stage}/licenses"

cp -- "${prefix}/bin/zvr${exe_suffix}" "${stage}/"
cp -- "${ffmpeg_bin}" "${stage}/"
cp -- LICENSE README.md "${stage}/"
cp -- licenses/* "${stage}/licenses/"
# The configure arguments of this ffmpeg (PLAT-006); the source tarballs are in
# dist/ffmpeg/sources/ and are published next to the bundle.
cp -- "dist/ffmpeg/${target}/configure.txt" "${stage}/licenses/FFmpeg-configure.txt"

out_dir="${repo_root}/dist/packages"
if [[ "${target}" == *-windows ]]; then
    archive="${out_dir}/${name}.zip"
    rm -f -- "${archive:?}"
    (cd "${stage_root}" && python3 -I -m zipfile -c "${archive}" "${name}")
else
    archive="${out_dir}/${name}.tar.gz"
    rm -f -- "${archive:?}"
    tar -C "${stage_root}" -czf "${archive}" "${name}"
fi
echo "packaged ${archive}"
