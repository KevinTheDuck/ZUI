#!/usr/bin/env bash
# Renders the course card in Chromium and in ZUI at each scale and compares them.
# Needs chromium and ImageMagick. Usage: examples/card/parity.sh [out-dir]
set -euo pipefail
export LC_ALL=C

here="$(cd "$(dirname "$0")" && pwd)"
root="$(cd "$here/../.." && pwd)"
out="${1:-$root/zig-out/parity}"
zig="${ZIG:-zig}"
fuzz="2%"
mkdir -p "$out"

(cd "$root" && "$zig" build card)

for scale in 1 2; do
  page="file://$here/reference.html"
  chromium --headless --disable-gpu --hide-scrollbars --force-device-scale-factor=$scale \
    --dump-dom "$page" 2>/dev/null | grep -o '<pre id="rects"[^>]*>[^<]*' | sed 's/.*>//' > "$out/rects-$scale.json"
  chromium --headless --disable-gpu --hide-scrollbars --force-device-scale-factor=$scale \
    --window-size=768,302 --screenshot="$out/chromium-$scale.png" "$page" >/dev/null 2>&1
  "$root/zig-out/bin/card" --out "$out/zui-$scale.png" --scale $scale --rects "$out/rects-$scale.json"

  total=$(magick identify -format "%[fx:w*h]" "$out/chromium-$scale.png")
  off=$(magick compare -metric AE -fuzz $fuzz "$out/chromium-$scale.png" "$out/zui-$scale.png" null: 2>&1 | cut -d' ' -f1 || true)
  max=$(magick "$out/chromium-$scale.png" "$out/zui-$scale.png" -compose difference -composite -separate \
    -evaluate-sequence max -format "%[fx:round(maxima*255)]" info:)
  magick "$out/chromium-$scale.png" "$out/zui-$scale.png" -compose difference -composite -evaluate multiply 12 "$out/diff-$scale.png"
  awk -v s=$scale -v o="$off" -v t="$total" -v m="$max" -v f=$fuzz \
    'BEGIN { printf "scale %s: %.3f%% of pixels differ by more than %s, max channel diff %s/255\n", s, 100 * o / t, f, m }'
done
echo "images in $out"
