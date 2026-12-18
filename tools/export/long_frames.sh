#!/usr/bin/env bash
# Long one-off checks of frame-count-independent export (SC-010-3, SC-010-4).
# Not part of `zig build test`; run by hand on the host (it needs /usr/bin/time
# for the peak memory, which the zvr-dev image lacks). Uses the zig-out/bin/zvr
# built in zvr-dev, with --software. Neither ffmpeg nor ffprobe is used; frames
# inside the files are counted with the host's `python3 -I`.
#
#   tools/export/long_frames.sh memory   # SC-010-3: 256x144, 200 and 1,600 frames (minutes)
#   tools/export/long_frames.sh long     # SC-010-4: 64x64, 1,000 and 20,000 frames (about 1 hour)
#
# Environment (to try the script itself against a build that cannot write
# 20,000 frames):
#   ZVR_BIN             zvr executable                       (default: zig-out/bin/zvr)
#   MEM_FRAMES_SMALL   memory: small frame count           (default: 200)
#   MEM_FRAMES_LARGE   memory: large frame count           (default: 1600)
#   HD_FRAMES          memory: 1280x720 Animated SVG counts (default: "50 600")
#   LONG_FRAMES_SMALL  long: small frame count             (default: 1000)
#   LONG_FRAMES_BIG    long: large frame count             (default: 20000)
#   MEM_TOLERANCE_KB   allowed peak-memory difference      (default: 10240 = 10MB)
set -eEuo pipefail

stage="start"
trap 'rc=$?; echo "error: long_frames.sh stopped at stage \"${stage}\" (line ${LINENO}, exit ${rc}): ${BASH_COMMAND}" >&2' ERR

repo="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "${repo}"

zvr="${ZVR_BIN:-${repo}/zig-out/bin/zvr}"
mem_small="${MEM_FRAMES_SMALL:-200}"
mem_large="${MEM_FRAMES_LARGE:-1600}"
hd_frames="${HD_FRAMES:-50 600}"
long_small="${LONG_FRAMES_SMALL:-1000}"
long_big="${LONG_FRAMES_BIG:-20000}"
tolerance_kb="${MEM_TOLERANCE_KB:-10240}"

usage() {
    echo "usage: tools/export/long_frames.sh <memory|long>" >&2
    exit 2
}
[[ $# -eq 1 ]] || usage
command="$1"
[[ "${command}" == "memory" || "${command}" == "long" ]] || usage

stage="preflight"
[[ -x "${zvr}" ]] || { echo "error: zvr executable not found or not executable: ${zvr} (set ZVR_BIN)" >&2; exit 2; }
[[ -x /usr/bin/time ]] || { echo "error: /usr/bin/time is missing (run on the host, not in zvr-dev)" >&2; exit 2; }
command -v python3 > /dev/null || { echo "error: python3 is missing" >&2; exit 2; }

# Environment values: reject nonsense before any export runs (exit 2, like the checks above).
need_count() { # need_count <name> <value>: a positive integer of at most 9 digits
    [[ "$2" =~ ^[1-9][0-9]{0,8}$ ]] || { echo "error: ${1}='${2}' must be a positive integer (up to 9 digits)" >&2; exit 2; }
}
need_count MEM_FRAMES_SMALL "${mem_small}"
need_count MEM_FRAMES_LARGE "${mem_large}"
need_count LONG_FRAMES_SMALL "${long_small}"
need_count LONG_FRAMES_BIG "${long_big}"
[[ "${hd_frames//[[:space:]]/}" != "" ]] || { echo "error: HD_FRAMES must list at least one frame count" >&2; exit 2; }
for hd_n in ${hd_frames}; do need_count HD_FRAMES "${hd_n}"; done
[[ "${tolerance_kb}" =~ ^[0-9]{1,9}$ ]] || { echo "error: MEM_TOLERANCE_KB='${tolerance_kb}' must be a non-negative integer (up to 9 digits)" >&2; exit 2; }
[[ "${mem_small}" -lt "${mem_large}" ]] || { echo "error: MEM_FRAMES_SMALL (${mem_small}) must be smaller than MEM_FRAMES_LARGE (${mem_large}); the memory growth would always be 0" >&2; exit 2; }
[[ "${long_small}" -lt "${long_big}" ]] || { echo "error: LONG_FRAMES_SMALL (${long_small}) must be smaller than LONG_FRAMES_BIG (${long_big}); the memory growth would always be 0" >&2; exit 2; }

tmp="$(mktemp -d)"
trap 'rm -rf -- "${tmp:?}"' EXIT

failures=0
check() { # check <label> <expected> <actual>
    if [[ "$3" == "$2" ]]; then
        echo "ok   $1: $3"
    else
        echo "FAIL $1: expected '$2', got '$3'"
        failures=$((failures + 1))
    fi
}
check_le() { # check_le <label> <actual> <limit>
    if [[ "$2" -le "$3" ]]; then
        echo "ok   $1: $2 <= $3"
    else
        echo "FAIL $1: $2 > $3"
        failures=$((failures + 1))
    fi
}

# --- Test data: a 30x30x30 structured grid (legacy VTK, ASCII).
stage="make data"
grid="${tmp}/grid.vtk"
python3 -I - "${grid}" << 'PY'
import sys
n = 30
with open(sys.argv[1], "w") as f:
    f.write("# vtk DataFile Version 3.0\ngrid\nASCII\nDATASET STRUCTURED_POINTS\n")
    f.write(f"DIMENSIONS {n} {n} {n}\nORIGIN 0 0 0\nSPACING 1 1 1\nPOINT_DATA {n ** 3}\n")
    f.write("SCALARS v float 1\nLOOKUP_TABLE default\n")
    for k in range(n):
        for j in range(n):
            f.write(" ".join(f"{(i * i + j * j + k * k) ** 0.5:.3f}" for i in range(n)) + "\n")
PY

# --- Counting frames inside a written file (host python3 -I).
count_in_file() { # count_in_file <apng|gif|animated-svg|png-seq> <path>
    python3 -I - "$1" "$2" << 'PY'
import os
import struct
import sys

fmt, path = sys.argv[1], sys.argv[2]


if fmt == "apng":
    # Prints "<acTL frames> <fcTL chunks> end", or "... noend(last=<chunk>,truncated=<yes|no>)".
    actl, fctl, last, pos, clean = None, 0, b"", 8, True
    size = os.path.getsize(path)
    with open(path, "rb") as f:
        if f.read(8) != b"\x89PNG\r\n\x1a\n":
            sys.exit("not a PNG")
        while pos < size:
            head = f.read(8)
            if len(head) < 8:
                clean = False
                break
            length, kind = struct.unpack(">I4s", head)
            last = kind
            if kind == b"acTL":
                actl = struct.unpack(">I", f.read(4))[0]
                f.seek(length, 1)
            elif kind == b"fcTL":
                fctl += 1
                f.seek(length + 4, 1)
            else:
                f.seek(length + 4, 1)
            pos += 12 + length
            if pos > size:
                clean = False
                break
    if clean and last == b"IEND":
        end = "end"
    else:
        end = f"noend(last={last.decode('latin-1')},truncated={'no' if clean else 'yes'})"
    print(f"{actl} {fctl} {end}")
elif fmt == "gif":
    with open(path, "rb") as f:
        data = f.read()
    if data[:6] not in (b"GIF87a", b"GIF89a"):
        sys.exit("not a GIF")
    flags = data[10]
    pos = 13 + (3 * (2 << (flags & 7)) if flags & 0x80 else 0)
    # Prints "<images> end" (trailer 0x3B is the last byte), or "<images> noend".
    images, ended = 0, False
    try:
        while pos < len(data):
            b = data[pos]
            if b == 0x3B:
                ended = pos == len(data) - 1
                break
            if b == 0x21:
                pos += 2
            elif b == 0x2C:
                images += 1
                lflags = data[pos + 9]
                pos += 10
                if lflags & 0x80:
                    pos += 3 * (2 << (lflags & 7))
                pos += 1  # LZW minimum code size
            else:
                sys.exit(f"unexpected GIF block 0x{b:02x} at {pos}")
            while data[pos] != 0:  # sub-blocks
                pos += data[pos] + 1
            pos += 1
    except IndexError:
        pass  # cut off in the middle of a block: no trailer
    print(f"{images} {'end' if ended else 'noend'}")
elif fmt == "animated-svg":
    needle = b'class="p3f"'
    total, tail = 0, b""
    with open(path, "rb") as f:
        while True:
            chunk = f.read(1 << 20)
            if not chunk:
                break
            data = tail + chunk
            total += data.count(needle)
            # keep a tail shorter than the needle so no match is counted twice
            tail = data[-(len(needle) - 1):]
    # Prints "<frames> end" (the file ends with </svg>, whitespace aside), or "<frames> noend".
    with open(path, "rb") as f:
        f.seek(max(0, os.path.getsize(path) - 64))
        ended = f.read().rstrip().endswith(b"</svg>")
    print(f"{total} {'end' if ended else 'noend'}")
elif fmt == "png-seq":
    print(len([n for n in os.listdir(path) if n.endswith(".png")]))
PY
}

seq_ends_ok() { # seq_ends_ok <dir>: the last 12 bytes of every PNG are the IEND chunk
    python3 -I - "$1" << 'PY'
import os
import sys

d = sys.argv[1]
iend = b"\x00\x00\x00\x00IEND\xaeB`\x82"
names = sorted(n for n in os.listdir(d) if n.endswith(".png"))
bad = []
for n in names:
    with open(os.path.join(d, n), "rb") as f:
        f.seek(0, 2)
        f.seek(max(0, f.tell() - 12))
        if f.read() != iend:
            bad.append(n)
print("yes" if not bad else f"no ({len(bad)} of {len(names)} files do not end with IEND, first: {bad[0]})")
PY
}

seq_names_ok() { # seq_names_ok <dir> <total>: names are frame_<0-padded, max(4, digits)>.png, 0..total-1
    python3 -I - "$1" "$2" << 'PY'
import os
import sys

d, total = sys.argv[1], int(sys.argv[2])
width = max(4, len(str(total)))
want = {f"frame_{i:0{width}d}.png" for i in range(total)}
have = set(os.listdir(d))
print("yes" if have == want else f"no (missing {len(want - have)}, extra {len(have - want)}, width {width})")
PY
}

# --- One export, timed. Sets: r_rc r_kb r_sec r_frames r_mode r_stdout (and the output).
run_p3() { # run_p3 <fmt> <out> <frames> <width> <height>
    local fmt="$1" out="$2" frames="$3" w="$4" h="$5"
    local timef="${tmp}/time.txt" stdoutf="${tmp}/stdout.txt"
    r_rc=0
    /usr/bin/time -f '%M %e' -o "${timef}" \
        "${zvr}" export "${grid}" -o "${out}" --format "${fmt}" --mode turntable \
        --frames "${frames}" --width "${w}" --height "${h}" --software \
        > "${stdoutf}" 2> "${tmp}/stderr.txt" || r_rc=$?
    if [[ ! -s "${timef}" ]]; then
        echo "error: stage \"${stage}\": /usr/bin/time wrote nothing (zvr exit ${r_rc}); stderr: $(head -c 300 "${tmp}/stderr.txt")" >&2
        exit 1
    fi
    if [[ "${r_rc}" -ne 0 ]]; then
        echo "info ${fmt} ${frames} frames: zvr exited ${r_rc}; stderr: $(head -c 300 "${tmp}/stderr.txt")"
    fi
    # /usr/bin/time prints a "Command exited with non-zero status" line first on failure.
    read -r r_kb r_sec < <(tail -n 1 "${timef}")
    r_frames="$(sed -n 's/^frames_written: *//p' "${stdoutf}")"
    r_mode="$(sed -n 's/^svg_used_mode: *//p' "${stdoutf}")"
}

out_path() { # out_path <fmt> <name>: where an export of that format goes
    case "$1" in
        png-seq) echo "${tmp}/$2/" ;;
        animated-svg) echo "${tmp}/$2.svg" ;;
        *) echo "${tmp}/$2.$1" ;;
    esac
}

remove_out() { # remove_out <fmt> <name>
    local p
    : "${tmp:?}"
    p="$(out_path "$1" "$2")"
    rm -rf -- "${p:?}"
}

formats=(apng animated-svg gif png-seq)
declare -A kb # kb["<fmt>:<frames>"]

# growth_check <fmt> <ref_kb>: judge fmt's growth minus ref_kb against the tolerance. When the
# 1st run fails, measure that format at both counts once more and judge by the 2nd run.
growth_check() {
    local fmt="$1" ref="$2" label first n out kb2_small kb2_large second
    label="${fmt} growth minus max(gif, png-seq) growth (KB)"
    first=$((kb["${fmt}:${mem_large}"] - kb["${fmt}:${mem_small}"] - ref))
    if [[ "${first}" -le "${tolerance_kb}" ]]; then
        check_le "${label}" "${first}" "${tolerance_kb}"
        return
    fi
    echo "info ${fmt}: 1st run growth minus max(gif, png-seq) growth = ${first} KB > ${tolerance_kb}" \
        "(${mem_small} frames ${kb["${fmt}:${mem_small}"]} KB, ${mem_large} frames ${kb["${fmt}:${mem_large}"]} KB); measuring ${fmt} again at both counts"
    for n in "${mem_small}" "${mem_large}"; do
        stage="memory ${fmt} ${n} frames (2nd run)"
        out="$(out_path "${fmt}" m)"
        run_p3 "${fmt}" "${out}" "${n}" 256 144
        check "${fmt} ${n} frames (2nd run): exit code" 0 "${r_rc}"
        check "${fmt} ${n} frames (2nd run): frames_written" "${n}" "${r_frames}"
        printf 'info %s %s frames (2nd run): max_rss_kb=%s elapsed_s=%s\n' "${fmt}" "${n}" "${r_kb}" "${r_sec}"
        if [[ "${n}" == "${mem_small}" ]]; then kb2_small="${r_kb}"; else kb2_large="${r_kb}"; fi
        remove_out "${fmt}" m
    done
    second=$((kb2_large - kb2_small - ref))
    echo "info ${fmt}: 2nd run growth minus max(gif, png-seq) growth = ${second} KB (1st run ${first} KB)"
    check_le "${label}, judged by the 2nd run" "${second}" "${tolerance_kb}"
}

do_memory() {
    echo "== SC-010-3: peak memory, 256x144, 30x30x30 grid, turntable, ${mem_small} and ${mem_large} frames"
    local fmt n out
    for fmt in "${formats[@]}"; do
        for n in "${mem_small}" "${mem_large}"; do
            stage="memory ${fmt} ${n} frames"
            out="$(out_path "${fmt}" m)"
            [[ "${fmt}" == "png-seq" ]] && mkdir -p -- "${out}"
            run_p3 "${fmt}" "${out}" "${n}" 256 144
            check "${fmt} ${n} frames: exit code" 0 "${r_rc}"
            check "${fmt} ${n} frames: frames_written" "${n}" "${r_frames}"
            kb["${fmt}:${n}"]="${r_kb}"
            printf 'info %s %s frames: max_rss_kb=%s elapsed_s=%s%s\n' "${fmt}" "${n}" "${r_kb}" "${r_sec}" \
                "$([[ -n "${r_mode}" ]] && echo " svg_used_mode=${r_mode}")"
            if [[ "${fmt}" == "animated-svg" ]]; then
                check "animated-svg ${n} frames: svg_used_mode" hybrid "${r_mode}"
            fi
            remove_out "${fmt}" m
        done
    done

    stage="memory summary"
    echo "-- peak memory growth from ${mem_small} to ${mem_large} frames (KB)"
    local -A growth
    local ref
    for fmt in "${formats[@]}"; do
        growth["${fmt}"]=$((kb["${fmt}:${mem_large}"] - kb["${fmt}:${mem_small}"]))
        echo "info ${fmt}: ${growth["${fmt}"]}"
    done
    ref=$((growth[gif] > growth[png-seq] ? growth[gif] : growth[png-seq]))
    growth_check apng "${ref}"
    growth_check animated-svg "${ref}"

    echo "== US2 AS-2: Animated SVG at 1280x720"
    local first=""
    for n in ${hd_frames}; do
        stage="memory animated-svg 1280x720 ${n} frames"
        out="$(out_path animated-svg hd)"
        run_p3 animated-svg "${out}" "${n}" 1280 720
        check "animated-svg 1280x720 ${n} frames: exit code" 0 "${r_rc}"
        check "animated-svg 1280x720 ${n} frames: frames_written" "${n}" "${r_frames}"
        check "animated-svg 1280x720 ${n} frames: svg_used_mode" hybrid "${r_mode}"
        printf 'info animated-svg 1280x720 %s frames: max_rss_kb=%s elapsed_s=%s svg_used_mode=%s\n' \
            "${n}" "${r_kb}" "${r_sec}" "${r_mode}"
        if [[ -z "${first}" ]]; then
            first="${r_kb}"
        else
            echo "info animated-svg 1280x720 growth from the first count to ${n} frames (KB): $((r_kb - first))"
        fi
        remove_out animated-svg hd
    done
}

do_long() {
    echo "== SC-010-4: 64x64, 30x30x30 grid, turntable, ${long_small} and ${long_big} frames"
    local fmt n out counts names ends
    for fmt in "${formats[@]}"; do
        for n in "${long_small}" "${long_big}"; do
            stage="long ${fmt} ${n} frames"
            out="$(out_path "${fmt}" l)"
            [[ "${fmt}" == "png-seq" ]] && mkdir -p -- "${out}"
            run_p3 "${fmt}" "${out}" "${n}" 64 64
            check "${fmt} ${n} frames: exit code" 0 "${r_rc}"
            check "${fmt} ${n} frames: frames_written" "${n}" "${r_frames}"
            kb["${fmt}:${n}"]="${r_kb}"
            printf 'info %s %s frames: max_rss_kb=%s elapsed_s=%s\n' "${fmt}" "${n}" "${r_kb}" "${r_sec}"
            if [[ "${r_rc}" -eq 0 ]]; then
                stage="long ${fmt} ${n} frames: count frames in the file"
                counts="$(count_in_file "${fmt}" "${out}")" || counts="error (counting failed, exit $?)"
                case "${fmt}" in
                    apng) check "apng ${n} frames: acTL frames / fcTL chunks / last chunk IEND" "${n} ${n} end" "${counts}" ;;
                    gif) check "gif ${n} frames: images (0x2C) / trailer 0x3B as last byte" "${n} end" "${counts}" ;;
                    animated-svg) check "animated-svg ${n} frames: class=\"p3f\" / ends with </svg>" "${n} end" "${counts}" ;;
                    png-seq) check "png-seq ${n} frames: files in the directory" "${n}" "${counts}" ;;
                esac
                if [[ "${fmt}" == "png-seq" ]]; then
                    ends="$(seq_ends_ok "${out}")" || ends="error (checking IEND failed, exit $?)"
                    check "png-seq ${n} frames: last chunk of every file is IEND (all ${n} files, last 12 bytes each)" yes "${ends}"
                    names="$(seq_names_ok "${out}" "${n}")" || names="error (checking names failed, exit $?)"
                    check "png-seq ${n} frames: file names" yes "${names}"
                fi
            fi
            remove_out "${fmt}" l
        done
    done

    stage="long summary"
    echo "-- peak memory growth from ${long_small} to ${long_big} frames (KB)"
    local d
    for fmt in apng animated-svg; do
        d=$((kb["${fmt}:${long_big}"] - kb["${fmt}:${long_small}"]))
        check_le "${fmt} growth (KB)" "${d}" "${tolerance_kb}"
    done
}

stage="${command}"
if [[ "${command}" == "memory" ]]; then
    do_memory
else
    do_long
fi

stage="done"
if [[ "${failures}" -ne 0 ]]; then
    echo "${failures} check(s) failed"
    exit 1
fi
echo "all checks passed"
