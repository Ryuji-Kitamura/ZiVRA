#!/usr/bin/env bash
# Builds assets/icon/zvr.ico from assets/icon/zvr_icon.svg (014 FR-014).
#
# The SVG is drawn by the ffmpeg of the zvr-dev image (librsvg), with no
# network: 16, 32 and 48 px as raw BGRA pixels (stored as 32bpp BMP images with
# an AND mask) and 256 px as a PNG (the usual form of the large Windows icon).
# Python (standard library only) packs them into one .ico. Run it from the
# repository root after changing the SVG:
#   tools/icon/build.sh
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
svg="${root}/assets/icon/zvr_icon.svg"
out="${root}/assets/icon/zvr.ico"
image="${ZVR_ICON_IMAGE:-zvr-dev:latest}"

[[ -f "${svg}" ]] || { echo "missing ${svg}" >&2; exit 1; }

work="$(mktemp -d)"
trap 'rm -rf -- "${work:?}"' EXIT
chmod 777 "${work}"
cp -- "${svg}" "${work}/icon.svg"

docker run --rm --network none --memory=1g --user "$(id -u):$(id -g)" \
    -v "${work}":/w --entrypoint sh "${image}" -c '
set -e
for s in 16 32 48; do
  ffmpeg -nostdin -hide_banner -loglevel error -y -i /w/icon.svg \
    -vf "scale=${s}:${s}:flags=lanczos" -f rawvideo -pix_fmt bgra "/w/icon_${s}.bgra"
done
ffmpeg -nostdin -hide_banner -loglevel error -y -i /w/icon.svg \
  -vf "scale=256:256:flags=lanczos" -pix_fmt rgba -fflags +bitexact -flags +bitexact /w/icon_256.png
'

python3 -I - "${work}" "${out}" <<'PY'
import struct
import sys

work, out = sys.argv[1], sys.argv[2]


def bmp_image(size, bgra):
    """32bpp BMP for an .ico entry: header, bottom-up BGRA rows, AND mask."""
    assert len(bgra) == size * size * 4
    row = size * 4
    pixels = b"".join(bgra[(size - 1 - y) * row:(size - y) * row] for y in range(size))
    mask_row = ((size + 31) // 32) * 4
    mask = bytes(mask_row * size)  # all zero: the alpha channel decides.
    header = struct.pack("<IiiHHIIiiII", 40, size, size * 2, 1, 32, 0,
                         len(pixels) + len(mask), 0, 0, 0, 0)
    return header + pixels + mask


images = []
for s in (16, 32, 48):
    with open(f"{work}/icon_{s}.bgra", "rb") as f:
        images.append((s, bmp_image(s, f.read())))
with open(f"{work}/icon_256.png", "rb") as f:
    images.append((256, f.read()))

head = struct.pack("<HHH", 0, 1, len(images))
offset = 6 + 16 * len(images)
entries = b""
for s, data in images:
    dim = 0 if s == 256 else s
    entries += struct.pack("<BBBBHHII", dim, dim, 0, 0, 1, 32, len(data), offset)
    offset += len(data)
with open(out, "wb") as f:
    f.write(head + entries + b"".join(d for _, d in images))
print(f"wrote {out} ({offset} bytes)")
PY
