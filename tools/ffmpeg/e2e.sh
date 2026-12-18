#!/usr/bin/env bash
# End-to-end test of video export with the bundled ffmpeg (SC-007-1, SC-007-2,
# EXP-014..016). Not part of `zig build test`: it needs dist/ffmpeg/x86_64-linux/
# from tools/ffmpeg/build.sh, and an ffprobe / full ffmpeg on PATH to check the
# output (the zvr-dev image has Ubuntu's).
#
#   docker run --rm -v "$PWD":/work zvr-dev bash -c 'cd /work && tools/ffmpeg/e2e.sh'
set -eEuo pipefail
trap 'rc=$?; echo "error: e2e.sh stopped at line ${LINENO} (exit ${rc}): ${BASH_COMMAND}" >&2' ERR

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${repo}"
tmp="$(mktemp -d)"
trap 'rm -rf -- "${tmp:?}"' EXIT

failures=0
check() {
    local label="$1" expected="$2" actual="$3"
    if [[ "${actual}" == "${expected}" ]]; then
        echo "ok   ${label}: ${actual}"
    else
        echo "FAIL ${label}: expected '${expected}', got '${actual}'"
        failures=$((failures + 1))
    fi
}

# --- PLAT-008 / SC-008-7: the tool check of build.sh. Needs neither the bundled
# ffmpeg nor a build, so it runs first and on its own.
bash_bin="$(command -v bash)"
dirname_bin="$(command -v dirname)"
tc="${tmp}/toolcheck"
mkdir -p -- "${tc}/repo/tools/ffmpeg"
cp -- tools/ffmpeg/build.sh tools/ffmpeg/sources.txt "${tc}/repo/tools/ffmpeg/"
common_tools=(make cmake ninja nasm pkg-config curl sha256sum tar perl xz gzip nproc)
windows_tools=(x86_64-w64-mingw32-gcc-posix x86_64-w64-mingw32-g++-posix x86_64-w64-mingw32-ar
    x86_64-w64-mingw32-ranlib x86_64-w64-mingw32-strip x86_64-w64-mingw32-nm x86_64-w64-mingw32-windres)
fake_path() { # fake_path <dir> <tool...>: a PATH dir with the real dirname and `exit 0` stand-ins
    local dir="$1"
    shift
    mkdir -p -- "${dir}"
    ln -s -- "${dirname_bin}" "${dir}/dirname"
    local t
    for t in "$@"; do printf '#!/bin/sh\nexit 0\n' > "${dir}/${t}"; chmod +x -- "${dir}/${t}"; done
}
check_text() { # check_text <label> <expected> <actual>: like check, plus a diff of the differing lines
    local before="${failures}"
    check "$@"
    if [[ "${failures}" -ne "${before}" ]]; then
        diff <(printf '%s\n' "$2") <(printf '%s\n' "$3") | sed 's/^/    /' || true
    fi
}
run_build() { # run_build <target> <PATH>: stderr -> tc/err, exit code on stdout
    local code=0
    env -i "PATH=$2" "FFMPEG_BUILD_DIR=${tc}/work" "${bash_bin}" "${tc}/repo/tools/ffmpeg/build.sh" "$1" \
        > "${tc}/out" 2> "${tc}/err" || code=$?
    echo "${code}"
}

echo "== PLAT-008: build.sh reports every missing tool (exit 3, nothing created)"
fake_path "${tc}/only-dirname"
expected_a='error: 足りない道具があります（ターゲット: x86_64-windows）
  足りない道具: make（パッケージ: build-essential）
  足りない道具: cmake（パッケージ: cmake）
  足りない道具: ninja（パッケージ: ninja-build）
  足りない道具: nasm（パッケージ: nasm）
  足りない道具: pkg-config（パッケージ: pkg-config）
  足りない道具: curl（パッケージ: curl）
  足りない道具: sha256sum（パッケージ: coreutils）
  足りない道具: tar（パッケージ: tar）
  足りない道具: perl（パッケージ: perl）
  足りない道具: xz（パッケージ: xz-utils）
  足りない道具: gzip（パッケージ: gzip）
  足りない道具: nproc（パッケージ: coreutils）'
for t in "${windows_tools[@]}"; do expected_a+=$'\n'"  足りない道具: ${t}（パッケージ: mingw-w64）"; done
expected_a+='
入れ方の例: sudo apt-get install -y build-essential cmake ninja-build nasm pkg-config curl coreutils tar perl xz-utils gzip mingw-w64
または、tools/ffmpeg/Dockerfile のイメージ（zvr-ffmpeg-build）の中で実行してください。'
check "no tools: exit code" "3" "$(run_build x86_64-windows "${tc}/only-dirname")"
check_text "no tools: message" "${expected_a}" "$(cat -- "${tc}/err")"
check "no tools: nothing created" "none" "$([[ -e "${tc}/repo/dist" || -e "${tc}/work" ]] && echo created || echo none)"

fake_path "${tc}/no-ar" "${common_tools[@]}" "${windows_tools[@]}"
rm -- "${tc}/no-ar/x86_64-w64-mingw32-ar"
expected_b='error: 足りない道具があります（ターゲット: x86_64-windows）
  足りない道具: x86_64-w64-mingw32-ar（パッケージ: mingw-w64）
入れ方の例: sudo apt-get install -y mingw-w64
または、tools/ffmpeg/Dockerfile のイメージ（zvr-ffmpeg-build）の中で実行してください。'
check "only ar missing: exit code" "3" "$(run_build x86_64-windows "${tc}/no-ar")"
check_text "only ar missing: message" "${expected_b}" "$(cat -- "${tc}/err")"

fake_path "${tc}/macos" "${common_tools[@]}"
expected_c='error: 足りない道具があります（ターゲット: aarch64-macos）
  足りない道具: zig（パッケージ: apt には無い。ziglang.org の Zig 0.17.1 を入れる）
  足りない道具: llvm-nm（パッケージ: llvm）
  足りない道具: llvm-strip（パッケージ: llvm）
入れ方の例: sudo apt-get install -y llvm
または、tools/ffmpeg/Dockerfile のイメージ（zvr-ffmpeg-build）の中で実行してください。'
check "macos: exit code" "3" "$(run_build aarch64-macos "${tc}/macos")"
check_text "macos: only zig / llvm-nm / llvm-strip" "${expected_c}" "$(cat -- "${tc}/err")"
check "macos: no wrapper folder" "none" "$([[ -e "${tc}/work" ]] && echo created || echo none)"

for bad in x86_64-linxu foo-macos; do
    check "bad target ${bad}: exit code" "2" "$(run_build "${bad}" "${tc}/only-dirname")"
    check_text "bad target ${bad}: message" \
        "error: unsupported target '${bad}'（使えるもの: x86_64-linux aarch64-linux x86_64-windows aarch64-macos x86_64-macos）" \
        "$(cat -- "${tc}/err")"
    check "bad target ${bad}: nothing created" "none" "$([[ -e "${tc}/repo/dist" || -e "${tc}/work" ]] && echo created || echo none)"
done

bundled_src="dist/ffmpeg/x86_64-linux/ffmpeg"
[[ -x "${bundled_src}" ]] || { echo "error: ${bundled_src} not found; run tools/ffmpeg/build.sh x86_64-linux" >&2; exit 1; }
command -v ffprobe >/dev/null || { echo "error: ffprobe is needed on PATH to check the output" >&2; exit 1; }
system_ffmpeg="$(command -v ffmpeg)" || { echo "error: a full ffmpeg (with libx264) is needed on PATH" >&2; exit 1; }

zig build -Doptimize=ReleaseFast

bundle="${tmp}/bundle"
out="${tmp}/out"
mkdir -p -- "${bundle}" "${out}"
cp -- zig-out/bin/zvr "${bundle}/zvr"
cp -- "${bundled_src}" "${bundle}/ffmpeg"
zvr="${bundle}/zvr"
no_path="/nonexistent-zvr-e2e"

cat > "${tmp}/model.vtk" <<'EOF'
# vtk DataFile Version 3.0
zvr e2e
ASCII
DATASET POLYDATA
POINTS 4 float
0 0 0
1 0 0
0 1 0
0 0 1
POLYGONS 4 16
3 0 1 2
3 0 1 3
3 0 2 3
3 1 2 3
POINT_DATA 4
SCALARS s float 1
LOOKUP_TABLE default
0 0.3 0.6 1
EOF

field() { # field <result file> <key>
    sed -n "s/^$2:[[:space:]]*//p" "$1" | head -n 1
}
export_with() { # export_with <result name> <env...> -- <zvr args...>
    local name="$1"
    shift
    local envs=()
    while [[ "$1" != "--" ]]; do envs+=("$1"); shift; done
    shift
    local code=0
    env "${envs[@]}" "${zvr}" export "${tmp}/model.vtk" --software --mode turntable --frames 12 \
        --width 321 --height 241 "$@" > "${out}/${name}.txt" 2> "${out}/${name}.err" || code=$?
    # Not a failure by itself (the checks decide); shown so that a failed check has its cause.
    if [[ "${code}" -ne 0 ]]; then
        echo "note: zvr export (${name}) exited ${code}; its stderr:"
        sed 's/^/    /' "${out}/${name}.err"
    fi
}
probe() { # probe <file> -> codec,width,height,frames
    ffprobe -v error -count_frames -select_streams v:0 \
        -show_entries stream=codec_name,width,height,nb_read_frames -of csv=p=0 "$1"
}

echo "== SC-007-2: the bundled ffmpeg has no GPL / H.264 / HEVC parts"
# Read first, so that an ffmpeg that does not run stops here instead of counting 0.
encoders="$("${bundle}/ffmpeg" -hide_banner -encoders)"
decoders="$("${bundle}/ffmpeg" -hide_banner -decoders)"
buildconf="$("${bundle}/ffmpeg" -hide_banner -buildconf)"
check "libx264/libx265 encoders" "0" "$(grep -cE 'libx26[45]' <<< "${encoders}" || true)"
check "h264/hevc decoders" "0" "$(grep -cE ' (h264|hevc) ' <<< "${decoders}" || true)"
check "gpl/nonfree in buildconf" "0" "$(grep -cE 'enable-(gpl|nonfree)' <<< "${buildconf}" || true)"

echo "== SC-007-1: bundled ffmpeg only (no ffmpeg on PATH)"
for ext in mp4 webm mkv; do
    export_with "${ext}" "PATH=${no_path}" -- -o "${out}/clip.${ext}"
    check "${ext} format" "${ext}" "$(field "${out}/${ext}.txt" actual_format)"
    check "${ext} ffmpeg" "bundled ${bundle}/ffmpeg" "$(field "${out}/${ext}.txt" ffmpeg)"
    expected_codec="av1"
    [[ "${ext}" == webm ]] && expected_codec="vp9"
    # pad=ceil(iw/2)*2 makes the odd 321x241 even.
    check "${ext} stream" "${expected_codec},322,242,12" "$(probe "${out}/clip.${ext}" || echo missing)"
done

echo "== SC-009-1: the MP4 has the size that was asked for (--mode turntable --frames 2)"
# Even sizes only, so the pad filter adds nothing. Checked with the real ffprobe.
for size in 1280x720 1920x1080 2560x1440 3840x2160 64x64 7680x4320; do
    size_code=0
    env "PATH=${no_path}" "${zvr}" export "${tmp}/model.vtk" --software --mode turntable --frames 2 \
        --width "${size%x*}" --height "${size#*x}" -o "${out}/size-${size}.mp4" \
        > "${out}/size-${size}.txt" 2> "${out}/size-${size}.err" || size_code=$?
    if [[ "${size_code}" -ne 0 ]]; then
        echo "note: zvr export (${size}) exited ${size_code}; its stderr:"
        sed 's/^/    /' "${out}/size-${size}.err"
    fi
    check "mp4 ${size} format" "mp4" "$(field "${out}/size-${size}.txt" actual_format)"
    check "mp4 ${size} stream" "av1,${size%x*},${size#*x},2" "$(probe "${out}/size-${size}.mp4" || echo missing)"
    rm -f -- "${out}/size-${size}.mp4"
done

echo "== EXP-014: --ffmpeg and ZVR_FFMPEG come first; an explicit one is used alone"
export_with env "PATH=${no_path}" "ZVR_FFMPEG=${system_ffmpeg}" -- -o "${out}/env.webm"
check "ZVR_FFMPEG" "env ${system_ffmpeg}" "$(field "${out}/env.txt" ffmpeg)"
export_with opt "PATH=${no_path}" "ZVR_FFMPEG=${system_ffmpeg}" -- -o "${out}/opt.webm" --ffmpeg "${bundle}/ffmpeg"
check "--ffmpeg over ZVR_FFMPEG" "option ${bundle}/ffmpeg" "$(field "${out}/opt.txt" ffmpeg)"
export_with missing "PATH=${no_path}" "ZVR_FFMPEG=${tmp}/no-such-ffmpeg" -- -o "${out}/missing.mp4"
check "missing ZVR_FFMPEG: fallback" "ffmpeg_not_found" "$(field "${out}/missing.txt" fallback_reason)"
check "missing ZVR_FFMPEG: no other ffmpeg" "env ${tmp}/no-such-ffmpeg" "$(field "${out}/missing.txt" ffmpeg)"

echo "== EXP-014 / EXP-016: H.264 uses the PATH ffmpeg and warns"
export_with h264 "PATH=$(dirname "${system_ffmpeg}"):/usr/bin:/bin" -- -o "${out}/h264.mp4" --codec h264
check "h264 ffmpeg" "path ${system_ffmpeg}" "$(field "${out}/h264.txt" ffmpeg)"
check "h264 stream" "h264,322,242,12" "$(probe "${out}/h264.mp4" || echo missing)"
h264_warning_count="$(grep -cxF 'warning: H.264・H.265 は同梱の ffmpeg に含まれていません。指定した ffmpeg か、PATH にある ffmpeg を使います。' "${out}/h264.err" || true)"
check "h264 warning" "1" "${h264_warning_count}"
if [[ "${h264_warning_count}" != 1 ]]; then
    echo "     h264 stderr of zvr:"
    sed 's/^/    /' -- "${out}/h264.err"
fi
export_with h264none "PATH=${no_path}" -- -o "${out}/h264none.mp4" --codec h264
check "h264 without PATH ffmpeg: fallback" "encoder_unavailable" "$(field "${out}/h264none.txt" fallback_reason)"
check "h264 without PATH ffmpeg: format" "png_sequence" "$(field "${out}/h264none.txt" actual_format)"

if [[ "${failures}" -ne 0 ]]; then
    echo "${failures} check(s) failed"
    exit 1
fi
echo "all checks passed"
