#!/usr/bin/env bash
# Builds the bundled LGPL ffmpeg for one target (PLAT-006).
#
# Usage (inside the zvr-ffmpeg-build image, repository mounted at /work):
#   tools/ffmpeg/build.sh <x86_64-linux|aarch64-linux|x86_64-windows|aarch64-macos|x86_64-macos>
#
# Output:
#   dist/ffmpeg/<target>/ffmpeg[.exe]      static ffmpeg (LGPL, VP9/AV1 encoders only)
#   dist/ffmpeg/<target>/configure.txt     the exact ffmpeg configure arguments
#   dist/ffmpeg/licenses/                  license texts taken from the source tarballs
#   dist/ffmpeg/sources/                   the source tarballs used (for the LGPL/BSD notices)
set -eEuo pipefail
# Names the command that stopped the build (set -E: also inside ( ) and functions).
trap 'rc=$?; echo "error: build.sh stopped at line ${LINENO} (exit ${rc}): ${BASH_COMMAND}" >&2' ERR

target="${1:?usage: build.sh <target>}"
here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
repo="$(cd "${here}/../.." && pwd)"
dist="${repo}/dist/ffmpeg"
work="${FFMPEG_BUILD_DIR:-/tmp/zvr-ffmpeg-build}/${target}"
static_ldflag="-static"

# --- Required tools (PLAT-008) -------------------------------------------------
# Checked before anything is created or downloaded. Only bash builtins are used
# here, so that a missing coreutils tool cannot stop the check itself.
# Entries are "<tool>:<Ubuntu package>"; an empty package means apt has none.
required=(
  make:build-essential cmake:cmake ninja:ninja-build nasm:nasm pkg-config:pkg-config
  curl:curl sha256sum:coreutils tar:tar perl:perl xz:xz-utils gzip:gzip nproc:coreutils
)
case "${target}" in
  x86_64-linux)
    required+=(gcc:build-essential g++:build-essential ar:build-essential
      ranlib:build-essential strip:build-essential nm:build-essential)
    ;;
  aarch64-linux)
    required+=(aarch64-linux-gnu-gcc:gcc-aarch64-linux-gnu aarch64-linux-gnu-g++:g++-aarch64-linux-gnu
      aarch64-linux-gnu-ar:gcc-aarch64-linux-gnu aarch64-linux-gnu-ranlib:gcc-aarch64-linux-gnu
      aarch64-linux-gnu-strip:gcc-aarch64-linux-gnu aarch64-linux-gnu-nm:gcc-aarch64-linux-gnu)
    ;;
  x86_64-windows)
    required+=(x86_64-w64-mingw32-gcc-posix:mingw-w64 x86_64-w64-mingw32-g++-posix:mingw-w64
      x86_64-w64-mingw32-ar:mingw-w64 x86_64-w64-mingw32-ranlib:mingw-w64
      x86_64-w64-mingw32-strip:mingw-w64 x86_64-w64-mingw32-nm:mingw-w64
      x86_64-w64-mingw32-windres:mingw-w64)
    ;;
  aarch64-macos | x86_64-macos)
    # The zig / cc wrappers are made by this script itself and are not checked.
    required+=(zig: llvm-nm:llvm llvm-strip:llvm)
    ;;
  *)
    echo "error: unsupported target '${target}'（使えるもの: x86_64-linux aarch64-linux x86_64-windows aarch64-macos x86_64-macos）" >&2
    exit 2
    ;;
esac
missing_lines=""
install_pkgs=""
for entry in "${required[@]}"; do
  tool="${entry%%:*}"
  pkg="${entry#*:}"
  command -v -- "${tool}" >/dev/null 2>&1 && continue
  if [[ -n "${pkg}" ]]; then
    missing_lines+="  足りない道具: ${tool}（パッケージ: ${pkg}）"$'\n'
    [[ " ${install_pkgs} " == *" ${pkg} "* ]] || install_pkgs+="${install_pkgs:+ }${pkg}"
  else
    missing_lines+="  足りない道具: ${tool}（パッケージ: apt には無い。ziglang.org の Zig 0.17.1 を入れる）"$'\n'
  fi
done
if [[ -n "${missing_lines}" ]]; then
  {
    echo "error: 足りない道具があります（ターゲット: ${target}）"
    printf '%s' "${missing_lines}"
    [[ -z "${install_pkgs}" ]] || echo "入れ方の例: sudo apt-get install -y ${install_pkgs}"
    echo "または、tools/ffmpeg/Dockerfile のイメージ（zvr-ffmpeg-build）の中で実行してください。"
  } >&2
  exit 3
fi
jobs="$(nproc)"

case "${target}" in
  x86_64-linux)
    host=""
    cc=gcc cxx=g++ ar=ar ranlib=ranlib strip=strip
    vpx_target=x86_64-linux-gcc
    ff_cross=()
    cmake_system=Linux cmake_proc=x86_64
    exe=ffmpeg
    ;;
  aarch64-linux)
    host=aarch64-linux-gnu
    cc="${host}-gcc" cxx="${host}-g++" ar="${host}-ar" ranlib="${host}-ranlib" strip="${host}-strip"
    vpx_target=arm64-linux-gcc
    ff_cross=(--enable-cross-compile --arch=aarch64 --target-os=linux "--cross-prefix=${host}-")
    cmake_system=Linux cmake_proc=aarch64
    exe=ffmpeg
    ;;
  x86_64-windows)
    host=x86_64-w64-mingw32
    # The posix thread model: libaom and SVT-AV1 use pthreads.
    cc="${host}-gcc-posix" cxx="${host}-g++-posix" ar="${host}-ar" ranlib="${host}-ranlib" strip="${host}-strip"
    vpx_target=x86_64-win64-gcc
    ff_cross=(--enable-cross-compile --arch=x86_64 --target-os=mingw32 "--cross-prefix=${host}-" "--cc=${cc}" "--cxx=${cxx}")
    cmake_system=Windows cmake_proc=AMD64
    exe=ffmpeg.exe
    ;;
  aarch64-macos | x86_64-macos)
    # Cross-compiled with `zig cc` (Zig ships the macOS libc headers and links
    # against libSystem without an Apple SDK). llvm-nm lets ffmpeg's configure
    # find the `_` symbol prefix the assembly needs. macOS has no static libc, so the
    # libraries are static and ffmpeg links libSystem dynamically.
    arch="${target%%-*}"
    tools="${work}/zigtools"
    mkdir -p "${tools}"
    for t in cc c++; do
      # - SVT-AV1 prints __DATE__ / __TIME__, which `zig cc` makes an error.
      # - ffmpeg's darwin configure adds -Wl,-dynamic,-search_paths_first, which
      #   Zig's Mach-O linker does not take (both are its defaults).
      cat > "${tools}/${t}" <<WRAPPER
#!/bin/sh
for a; do
  shift
  case "\$a" in
    -Wl,-dynamic,-search_paths_first) ;;
    *) set -- "\$@" "\$a" ;;
  esac
done
exec zig ${t} -target ${arch}-macos.11.0 -Wno-error=date-time "\$@"
WRAPPER
      chmod +x "${tools}/${t}"
    done
    for t in ar ranlib; do
      printf '#!/bin/sh\nexec zig %s "$@"\n' "${t}" > "${tools}/${t}"
      chmod +x "${tools}/${t}"
    done
    host="${arch}-apple-darwin"
    # llvm-strip rewrites the ad-hoc code signature that Apple Silicon requires.
    cc="${tools}/cc" cxx="${tools}/c++" ar="${tools}/ar" ranlib="${tools}/ranlib" strip=llvm-strip
    if [[ "${arch}" == aarch64 ]]; then vpx_target=arm64-darwin20-gcc; ff_arch=aarch64; cmake_proc=arm64
    else vpx_target=x86_64-darwin20-gcc; ff_arch=x86_64; cmake_proc=x86_64; fi
    ff_cross=(--enable-cross-compile "--arch=${ff_arch}" --target-os=darwin "--cc=${cc}" "--cxx=${cxx}" "--ar=${ar}" "--ranlib=${ranlib}" "--nm=llvm-nm" "--strip=${strip}")
    if [[ "${arch}" == x86_64 ]]; then
      # Zig's Mach-O linker crashes on the experimental swscale x86 assembly
      # (libswscale/x86/ops_int.o, ops_float.o), built only with "unstable".
      ff_cross+=(--disable-unstable)
    fi
    cmake_system=Darwin
    exe=ffmpeg
    static_ldflag=""
    ;;
esac

prefix="${work}/prefix"
src="${work}/src"
mkdir -p "${prefix}" "${src}" "${dist}/sources" "${dist}/licenses" "${dist}/${target}"

# --- Fetch and verify the pinned sources -------------------------------------
while read -r name sha url; do
  [[ -z "${name}" || "${name}" == \#* ]] && continue
  file="${dist}/sources/${name}"
  if [[ ! -f "${file}" ]]; then
    curl -fsSL -o "${file}.part" "${url}"
    mv -- "${file}.part" "${file}"
  fi
  echo "${sha}  ${file}" | sha256sum -c -
done < "${here}/sources.txt"

extract() {
  local name="$1" dir="$2"
  rm -rf -- "${src:?}/${dir}"
  mkdir -p "${src}/${dir}"
  tar -xf "${dist}/sources/${name}" -C "${src}/${dir}" --strip-components=1
}
extract ffmpeg-9.1.tar.xz ffmpeg
extract libvpx-1.17.0.tar.gz libvpx
extract libaom-3.15.3.tar.gz libaom
extract SVT-AV1-v4.3.0.tar.gz svtav1

export PKG_CONFIG_LIBDIR="${prefix}/lib/pkgconfig"
export PKG_CONFIG_PATH="${prefix}/lib/pkgconfig"

cmake_common=(
  -G Ninja
  -DCMAKE_BUILD_TYPE=Release
  "-DCMAKE_INSTALL_PREFIX=${prefix}"
  -DCMAKE_INSTALL_LIBDIR=lib
  -DBUILD_SHARED_LIBS=OFF
  "-DCMAKE_C_COMPILER=${cc}"
  "-DCMAKE_CXX_COMPILER=${cxx}"
  "-DCMAKE_AR=$(command -v "${ar}")"
  "-DCMAKE_RANLIB=$(command -v "${ranlib}")"
)
if [[ -n "${host}" ]]; then
  cmake_common+=("-DCMAKE_SYSTEM_NAME=${cmake_system}" "-DCMAKE_SYSTEM_PROCESSOR=${cmake_proc}")
fi
if [[ "${target}" == x86_64-windows ]]; then
  cmake_common+=("-DCMAKE_RC_COMPILER=${host}-windres")
fi
if [[ "${target}" == *-macos ]]; then
  # Only static libraries are built, so install_name_tool is never run.
  cmake_common+=("-DCMAKE_INSTALL_NAME_TOOL=$(command -v true)" "-DCMAKE_OSX_ARCHITECTURES=${cmake_proc}")
fi

# --- libvpx (VP9 encoder only) -----------------------------------------------
(
  cd "${src}/libvpx"
  CROSS="${host:+${host}-}" CC="${cc}" CXX="${cxx}" AR="${ar}" \
  ./configure --target="${vpx_target}" --prefix="${prefix}" \
    --enable-static --disable-shared --enable-pic \
    --disable-examples --disable-tools --disable-docs --disable-unit-tests \
    --disable-vp8 --enable-vp9 --disable-vp9-decoder
  make -j"${jobs}"
  make install
)

# --- libaom (AV1 encoder only) -----------------------------------------------
cmake -S "${src}/libaom" -B "${work}/build-aom" "${cmake_common[@]}" \
  -DENABLE_DOCS=0 -DENABLE_EXAMPLES=0 -DENABLE_TESTS=0 -DENABLE_TOOLS=0 \
  -DCONFIG_AV1_DECODER=0
cmake --build "${work}/build-aom" -j"${jobs}"
cmake --install "${work}/build-aom"

# --- SVT-AV1 (encoder library only) ------------------------------------------
cmake -S "${src}/svtav1" -B "${work}/build-svt" "${cmake_common[@]}" \
  -DBUILD_APPS=OFF -DBUILD_TESTING=OFF
cmake --build "${work}/build-svt" -j"${jobs}"
cmake --install "${work}/build-svt"

# --- ffmpeg (LGPL, only what zvr uses) ----------------------------------------
# zvr pipes `-f rawvideo -pix_fmt rgba -i -` and may add `-vf pad=...`; the
# rgba -> yuv420p conversion inserts scale/format automatically.
ff_args=(
  "--prefix=${prefix}"
  --pkg-config=pkg-config
  --pkg-config-flags=--static
  "--extra-cflags=-I${prefix}/include"
  "--extra-ldflags=-L${prefix}/lib ${static_ldflag}"
  --enable-static --disable-shared
  --disable-autodetect --disable-everything
  --disable-network --disable-doc --disable-debug
  --disable-ffplay --disable-ffprobe
  --enable-protocol=pipe,file,fd
  --enable-demuxer=rawvideo
  --enable-decoder=rawvideo
  --enable-libvpx --enable-libaom --enable-libsvtav1
  --enable-encoder=libvpx_vp9,libaom_av1,libsvtav1
  --enable-muxer=mp4,webm,matroska
  --enable-bsf=vp9_superframe,av1_metadata,extract_extradata
  --enable-filter=pad,scale,format,null
  --enable-swscale --enable-avfilter
)
if [[ "${target}" == x86_64-windows ]]; then
  ff_args+=(--enable-w32threads)
else
  ff_args+=(--enable-pthreads)
fi
ff_args+=("${ff_cross[@]}")
(
  cd "${src}/ffmpeg"
  ./configure "${ff_args[@]}"
  make -j"${jobs}"
)
if [[ "${target}" == *-macos ]]; then
  # ffmpeg's make has already run llvm-strip on `ffmpeg` (re-signing it);
  # llvm-strip crashes on a second pass.
  cp -f -- "${src}/ffmpeg/${exe}" "${dist}/${target}/${exe}"
else
  "${strip}" -o "${dist}/${target}/${exe}" "${src}/ffmpeg/${exe}"
fi
printf '%s\n' "${ff_args[@]}" > "${dist}/${target}/configure.txt"

# --- License texts from the tarballs (PLAT-005) ------------------------------
cp -f -- "${src}/ffmpeg/COPYING.LGPLv2.1" "${dist}/licenses/FFmpeg-COPYING.LGPLv2.1.txt"
cp -f -- "${src}/ffmpeg/LICENSE.md" "${dist}/licenses/FFmpeg-LICENSE.md"
cp -f -- "${src}/libvpx/LICENSE" "${dist}/licenses/libvpx-LICENSE.txt"
cp -f -- "${src}/libvpx/PATENTS" "${dist}/licenses/libvpx-PATENTS.txt"
cp -f -- "${src}/libaom/LICENSE" "${dist}/licenses/libaom-LICENSE.txt"
cp -f -- "${src}/libaom/PATENTS" "${dist}/licenses/libaom-PATENTS.txt"
cp -f -- "${src}/svtav1/LICENSE.md" "${dist}/licenses/SVT-AV1-LICENSE.md"
cp -f -- "${src}/svtav1/PATENTS.md" "${dist}/licenses/SVT-AV1-PATENTS.md"

echo "built ${dist}/${target}/${exe}"
