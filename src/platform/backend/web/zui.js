// Runs a ZUI app in a page:
//
//   import { start } from "./zui.js";
//   await start("app.wasm", { canvas: document.querySelector("canvas") });

import { webgl } from "./webgl.js";

// Leaves `main` with all on its stack: the page takes over its loop.
class Held extends Error {}
class Exit extends Error {}

const until_event = -1;
const ended = -2;

// Starts the app at `url` in `canvas`, as large as the page lays it out, or else as large as the
// app's window. `scale` is device pixels per CSS pixel, the display's when left out. The promise
// is done once the app runs.
export async function start(url, { canvas, scale = devicePixelRatio }) {
  let exports = null;
  let timer = 0;
  let frame = 0;
  const memory = () => exports.memory;

  const gpu = webgl(canvas, memory, () => {
    exports?.zui_exposed();
    wake();
  });
  const zui = {
    ...gpu,
    hold() {
      throw new Held();
    },
    canvas_open(width, height) {
      fit(canvas, width, height, scale);
    },
    canvas_size(size) {
      new Uint32Array(memory().buffer, size, 2).set([canvas.width, canvas.height]);
      return scale;
    },
  };

  function turn() {
    frame = 0;
    clearTimeout(timer);
    // Until the browser gives the graphics back: see `webgl`.
    if (!gpu.present()) return;
    const rest = exports.zui_turn();
    if (rest === ended || rest === until_event) return;
    if (rest <= 0) wake();
    else timer = setTimeout(wake, rest);
  }

  function wake() {
    if (exports) frame ||= requestAnimationFrame(turn);
  }

  const { instance } = await WebAssembly.instantiateStreaming(fetch(url), { zui, wasi_snapshot_preview1: wasi(memory) });
  exports = instance.exports;
  try {
    exports._start();
  } catch (e) {
    if (!(e instanceof Held)) throw e;
    wake();
  }
}

// Gives `canvas` the pixels of the size the page lays it out at, or of `width` × `height` CSS
// pixels when the page leaves its size open.
function fit(canvas, width, height, scale) {
  const laid_out = () => [canvas.clientWidth, canvas.clientHeight];
  [canvas.width, canvas.height] = [1, 1];
  const before = laid_out();
  [canvas.width, canvas.height] = [2, 2];
  const after = laid_out();
  if (before[0] !== after[0]) canvas.style.width = `${width}px`;
  if (before[1] !== after[1]) canvas.style.height = `${height}px`;
  const size = laid_out();
  [canvas.width, canvas.height] = size.map((v) => Math.round(v * scale));
}

// What the app asks of a system, as far as a page has it: clocks, chance and a console. There are
// no files.
export function wasi(memory, { args = ["app"], print = null } = {}) {
  const ok = 0, bad_file = 8;
  const view = () => new DataView(memory().buffer);
  const bytes = (ptr, len) => new Uint8Array(memory().buffer, ptr, len);
  const lines = ["", ""];
  const names = args.map((a) => new TextEncoder().encode(a + "\0"));

  function write(fd, text) {
    if (print) return print(fd, text);
    const parts = (lines[fd - 1] + text).split("\n");
    lines[fd - 1] = parts.pop();
    for (const line of parts) (fd === 2 ? console.error : console.log)(line);
  }

  const known = {
    args_sizes_get(count, size) {
      view().setUint32(count, names.length, true);
      view().setUint32(size, names.reduce((n, a) => n + a.length, 0), true);
      return ok;
    },
    args_get(list, at) {
      names.forEach((a, i) => {
        view().setUint32(list + i * 4, at, true);
        bytes(at, a.length).set(a);
        at += a.length;
      });
      return ok;
    },
    environ_sizes_get(count, size) {
      view().setUint32(count, 0, true);
      view().setUint32(size, 0, true);
      return ok;
    },
    environ_get: () => ok,
    clock_res_get(_, to) {
      view().setBigUint64(to, 1000n, true);
      return ok;
    },
    clock_time_get(id, _, to) {
      const ms = id === 0 ? Date.now() : performance.now();
      view().setBigUint64(to, BigInt(Math.round(ms * 1e6)), true);
      return ok;
    },
    random_get(ptr, len) {
      // As much as a browser gives at once.
      for (let i = 0; i < len; i += 65536) crypto.getRandomValues(bytes(ptr + i, Math.min(65536, len - i)));
      return ok;
    },
    fd_write(fd, list, count, written) {
      if (fd !== 1 && fd !== 2) return bad_file;
      const decoder = new TextDecoder();
      let text = "";
      let total = 0;
      for (let i = 0; i < count; i++) {
        const [ptr, len] = [view().getUint32(list + i * 8, true), view().getUint32(list + i * 8 + 4, true)];
        text += decoder.decode(bytes(ptr, len), { stream: true });
        total += len;
      }
      write(fd, text);
      view().setUint32(written, total, true);
      return ok;
    },
    sched_yield: () => ok,
    proc_exit(code) {
      throw new Exit(`the app exited with ${code}`);
    },
  };
  return new Proxy(known, { get: (calls, name) => calls[name] ?? (() => bad_file) });
}
