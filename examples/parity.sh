#!/usr/bin/env bash
# Renders an example's reference.html in Chromium and the example in ZUI at each scale, and
# compares them. Needs chromium, node and ImageMagick. Usage: examples/parity.sh <example> [out-dir]
# SET=theme=light,pack=moss-light passes settings to both: the page's hash and the example's --set.
# SIZE=719,804 renders both at another size than the page's zui-size.
# MOUSE="move:x,y down:x,y wait:ms" moves and presses the mouse in both before the capture.
set -euo pipefail
export LC_ALL=C

name="$1"
root="$(cd "$(dirname "$0")/.." && pwd)"
here="$root/examples/$name"
set_opts="${SET:-}"
out="${2:-$root/zig-out/parity/$name${set_opts:+-${set_opts//[=,]/-}}${SIZE:+-${SIZE/,/x}}${MOUSE:+-${MOUSE//[ :,]/-}}}"
zig="${ZIG:-zig}"
fuzz="2%"
mkdir -p "$out"

(cd "$root" && "$zig" build "$name")
size=${SIZE:-$(grep -o 'name="zui-size" content="[0-9,]*"' "$here/reference.html" | grep -o '[0-9]*,[0-9]*')}

for scale in 1 2; do
  page="file://$here/reference.html${set_opts:+#$set_opts}"
  args=(--size "$size")
  if [ -n "$set_opts" ]; then args+=(--set "$set_opts"); fi
  chromium --headless --disable-gpu --virtual-time-budget=3000 --force-device-scale-factor=$scale \
    --dump-dom "$page" 2>/dev/null | grep -o '<pre id="rects"[^>]*>[^<]*' | sed 's/.*>//' > "$out/rects-$scale.json" || true
  if [ -s "$out/rects-$scale.json" ]; then args+=(--rects "$out/rects-$scale.json"); fi
  if [ -n "${MOUSE:-}" ]; then args+=(--mouse "$MOUSE"); fi
  node "$root/examples/shot.mjs" "$page" "$size" $scale "$out/chromium-$scale.png" "${MOUSE:-}"
  "$root/zig-out/bin/$name" --out "$out/zui-$scale.png" --scale $scale "${args[@]}"

  total=$(magick identify -format "%[fx:w*h]" "$out/chromium-$scale.png")
  off=$(magick compare -metric AE -fuzz $fuzz "$out/chromium-$scale.png" "$out/zui-$scale.png" null: 2>&1 | cut -d' ' -f1 || true)
  max=$(magick "$out/chromium-$scale.png" "$out/zui-$scale.png" -compose difference -composite -separate \
    -evaluate-sequence max -format "%[fx:round(maxima*255)]" info:)
  magick "$out/chromium-$scale.png" "$out/zui-$scale.png" -compose difference -composite -evaluate multiply 12 "$out/diff-$scale.png"
  awk -v s=$scale -v o="$off" -v t="$total" -v m="$max" -v f=$fuzz \
    'BEGIN { printf "scale %s: %.3f%% of pixels differ by more than %s, max channel diff %s/255\n", s, 100 * o / t, f, m }'
done
echo "images in $out"
