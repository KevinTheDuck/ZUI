// Draws characters from the user's fonts for an app that has none for them: see `Drawn.zig`.

const italic = 1 << 16, color = 1 << 17;
const emoji = '"Apple Color Emoji", "Segoe UI Emoji", "Noto Color Emoji", emoji, sans-serif';
// Left to choose, Chromium has colors for symbols asked for as text.
const symbols = 'sans-serif, "Segoe UI Symbol", "Apple Symbols", "Noto Sans Symbols2", "Noto Sans Symbols", "DejaVu Sans", "Noto Sans CJK JP"';
// No atlas takes larger ones.
const largest = 4096;

export function fonts(memory) {
  const canvas = document.createElement("canvas");
  const cx = canvas.getContext("2d", { willReadFrequently: true });
  let drawn = null;

  function set(ptr, len, how, px) {
    const text = new TextDecoder().decode(new Uint8Array(memory().buffer, ptr, len));
    // Those that can be either are text here.
    const symbol = !(how & color) && /\p{Emoji}/u.test(text);
    cx.font = `${how & italic ? "italic " : ""}${how & 0xffff} ${px}px ${how & color ? emoji : symbol ? symbols : "sans-serif"}`;
    return symbol ? text + "\ufe0e" : text;
  }

  return {
    glyph_measure(ptr, len, how, em, to) {
      const m = cx.measureText(set(ptr, len, how, em));
      new Float32Array(memory().buffer, to, 3).set([m.width, m.fontBoundingBoxAscent, m.fontBoundingBoxDescent]);
    },
    glyph_draw(ptr, len, how, px, shift, to) {
      const m = cx.measureText(set(ptr, len, how, px));
      // A pixel around for smooth edges.
      const left = Math.floor(shift - m.actualBoundingBoxLeft) - 1;
      const top = -Math.ceil(m.actualBoundingBoxAscent) - 1;
      const width = Math.ceil(shift + m.actualBoundingBoxRight) + 1 - left;
      const height = Math.ceil(m.actualBoundingBoxDescent) + 1 - top;
      if (width <= 2 || height <= 2 || width > largest || height > largest) return false;
      if (width > canvas.width || height > canvas.height) {
        canvas.width = Math.max(width, canvas.width);
        canvas.height = Math.max(height, canvas.height);
      }
      const text = set(ptr, len, how, px);
      cx.clearRect(0, 0, width, height);
      cx.fillStyle = how & color ? "black" : "white";
      cx.fillText(text, shift - left, -top);
      drawn = cx.getImageData(0, 0, width, height).data;
      new Int32Array(memory().buffer, to, 4).set([width, height, left, top]);
      return true;
    },
    glyph_pixels(to, how) {
      const count = drawn.length / 4;
      const out = new Uint8Array(memory().buffer, to, how & color ? drawn.length : count);
      for (let i = 0; i < count; i++) {
        const alpha = drawn[i * 4 + 3];
        if (!(how & color)) {
          out[i] = alpha;
          continue;
        }
        for (let c = 0; c < 3; c++) out[i * 4 + c] = Math.round((drawn[i * 4 + c] * alpha) / 255);
        out[i * 4 + 3] = alpha;
      }
      drawn = null;
    },
  };
}
