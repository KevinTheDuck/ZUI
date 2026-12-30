// Runs a ZUI app in a page:
//
//   import { start } from "./zui.js";
//   await start("app.wasm", { canvas: document.querySelector("canvas") });

import { board } from "./clipboard.js";
import { disk as make_disk } from "./disk.js";
import { files as give_files } from "./files.js";
import { fonts } from "./fonts.js";
import { graphics as give_graphics } from "./graphics.js";
import * as input from "./input.js";
import { typing } from "./text.js";
import { tree as make_tree } from "./tree.js";

// Leaves `main` with all on its stack: the page takes over its loop.
class Held extends Error {}
class Exit extends Error {
  constructor(code) {
    super(`the app exited with ${code}`);
    this.code = code;
  }
}

// What an app fails with. `reason` is "browser" where the browser has no graphics or cannot run the
// file, "download" when a file did not come, and "app" when the app itself failed.
export class Failed extends Error {
  constructor(reason, message, cause) {
    super(message, { cause });
    this.reason = reason;
  }
}

const until_event = -1;
const closed = -2;

// Seconds without graphics after which an app has failed, as on the desktop.
const patience = 10;

// Starts the app at `url` in `canvas`, as large as the page lays it out, or else as large as the
// app's window. Done once the app runs, with `close()`, which ends it as closing its window would,
// and `ended`, done when it has. Both fail with `Failed`.
//
// A page can have several, each with its own canvas. `scale` is device pixels per CSS pixel, the
// display's when left out. A canvas with `autofocus` gets keys from the start, and one whose CSS has
// a `touch-action` lets the page scroll by the fingers that names. An app is light or dark as the
// `color-scheme` of its canvas is, and as the system is where that leaves both. `files` are there for the app from
// the start: `{ "fonts/arabic.ttf": "/fonts/NotoSansArabic.ttf" }` is one it opens by the first name,
// fetched from the second. `args` are the app's arguments. `progress` is called with how many bytes
// of the app have come and how many there are, 0 when the server does not say. An app draws with
// WebGPU, or WebGL 2 where that is missing; `graphics` is "webgpu" or "webgl" to have only that one.
export async function start(url, { canvas, scale, files = {}, args = [], progress, graphics }) {
  let exports = null;
  const memory = () => exports.memory;
  const over = new AbortController();
  const { promise: ended, resolve: end, reject: fail } = Promise.withResolvers();
  // Not the browser's to report where the page does not ask.
  ended.catch(() => {});
  const on = (target, type, f) => target.addEventListener(type, f, { signal: over.signal });
  over.signal.addEventListener("abort", () => {
    cancelAnimationFrame(frame);
    clearTimeout(timer);
    clearTimeout(awaiting);
    exports = null;
    end();
  });

  // The app does one thing at a time: what the browser tells while it runs, as when it moves focus,
  // waits.
  let busy = false;
  const waiting = [];
  function call(name, ...args) {
    if (!exports) return 0;
    if (busy) {
      waiting.push([name, args]);
      return 0;
    }
    busy = true;
    try {
      return exports[name](...put(args));
    } catch (e) {
      fail(new Failed("app", e.message, e));
      over.abort();
      throw e;
    } finally {
      busy = false;
      if (waiting.length > 0) tell(...waiting.shift().flat());
    }
  }
  // Has text go where the app has room for it, by its place and length.
  function put(args) {
    if (!args.some((a) => typeof a === "string")) return args;
    const encoder = new TextEncoder();
    const all = args.map((a) => (typeof a === "string" ? encoder.encode(a) : a));
    let at = exports.zui_room(all.reduce((n, a) => n + (a.length ?? 0), 0));
    if (at === 0) throw new Error("the app has no memory left");
    return all.flatMap((a) => {
      if (a.length === undefined) return [a];
      new Uint8Array(memory().buffer, at, a.length).set(a);
      return [(at += a.length) - a.length, a.length];
    });
  }
  function tell(name, ...args) {
    const took = call(name, ...args) !== 0;
    wake();
    return took;
  }

  let timer = 0;
  let frame = 0;
  // The app comes while the browser is asked for its graphics.
  const coming = get(url);
  coming.catch(() => {});
  const gpu = await give_graphics(canvas, memory, {
    only: graphics,
    signal: over.signal,
    gone: () => await_graphics(patience),
    restored: () => tell("zui_event", input.exposed),
  });
  if (!gpu) throw new Failed("browser", "WebGPU is not available");
  // The app waits for its graphics, but not forever while somebody looks.
  let awaiting = 0;
  function await_graphics(seconds) {
    clearTimeout(awaiting);
    if (!exports || gpu.present()) return;
    if (seconds > 0) return void (awaiting = setTimeout(await_graphics, 1000, document.hidden ? seconds : seconds - 1));
    fail(new Failed("app", "the browser took the graphics away and did not give them back"));
    over.abort();
  }
  function turn() {
    cancelAnimationFrame(frame);
    clearTimeout(timer);
    frame = 0;
    // Until the browser gives the graphics back: see `webgl.js`.
    if (!exports || !gpu.present()) return;
    place();
    // The browser tells of a moved caret later, and the app would put its own back.
    typed.selected();
    const rest = call("zui_turn");
    typed.hold();
    if (rest === closed) return over.abort();
    if (rest === until_event) return;
    if (rest <= 0) wake();
    else timer = setTimeout(wake, rest);
  }
  function wake() {
    if (!exports || frame !== 0) return;
    if (!document.hidden) return void (frame = requestAnimationFrame(turn));
    // A page out of sight has no frames, but its apps go on.
    clearTimeout(timer);
    timer = setTimeout(turn);
  }

  const shown = { scale: scale ?? devicePixelRatio, origin: [0, 0], in_view: true };
  const is_seen = () => shown.in_view && !document.hidden;
  let was_seen = is_seen();
  function look() {
    if (is_seen() === was_seen) return;
    was_seen = is_seen();
    tell("zui_event", was_seen ? input.seen : input.unseen);
  }
  // Draws again before the browser shows the canvas, which loses its picture. A new size can come
  // well before the news of the zoom that made it.
  function resize(width, height) {
    const zoom = scale ?? devicePixelRatio;
    const zoomed = zoom !== shown.scale;
    if (width === 0 || height === 0 || (!zoomed && width === canvas.width && height === canvas.height)) return;
    shown.scale = zoom;
    // Setting them clears it even when they are the same.
    if (width !== canvas.width) canvas.width = width;
    if (height !== canvas.height) canvas.height = height;
    call("zui_event", zoomed ? input.scale_changed : input.resized);
    turn();
  }
  const guess = () => laid_out(canvas).map((v) => Math.round(v * (scale ?? devicePixelRatio)));
  // The browser's own count of pixels is the better one, where it agrees with its zoom: one that
  // pretends to be a phone may not.
  function fit(count) {
    const to = guess();
    const slack = 1 + (scale ?? devicePixelRatio);
    resize(...(count.every((n, i) => Math.abs(n - to[i]) <= slack) ? count : to));
  }

  if (!canvas.hasAttribute("tabindex")) canvas.tabIndex = 0;
  const origin = () => shown.origin;
  const tree = make_tree(canvas, { tell, turn, memory, mac: input.on_mac, signal: over.signal });
  const typed = typing(canvas, { tell, tree, mac: input.on_mac, signal: over.signal });
  const clipboard = board({ tell, area: tree.area, mac: input.on_mac, signal: over.signal });
  function place() {
    const size = [canvas.width / shown.scale, canvas.height / shown.scale];
    tree.cover(canvas.offsetLeft + canvas.clientLeft + origin()[0], canvas.offsetTop + canvas.clientTop + origin()[1], ...size);
  }

  const given = give_files(canvas, { disk: () => disk, tell, ...input.about(origin), signal: over.signal });
  const disk = make_disk(memory, { closed: given.closed });

  // The page has the name the app gives it, unless it has its own.
  let names_page = false;
  const text = (ptr, len) => new TextDecoder().decode(new Uint8Array(memory().buffer, ptr, len));
  const dark = matchMedia("(prefers-color-scheme: dark)");
  const still = matchMedia("(prefers-reduced-motion: reduce)");
  // The browser takes a moment to hold the pointer, and may be asked to let go before it does.
  let holds = false;
  function let_go() {
    if (!holds && document.pointerLockElement === canvas) document.exitPointerLock();
  }
  function is_dark() {
    const kinds = getComputedStyle(canvas).colorScheme.split(" ");
    return kinds.includes("dark") === kinds.includes("light") ? dark.matches : kinds.includes("dark");
  }
  const zui = {
    ...gpu,
    ...fonts(memory),
    ...tree.calls,
    hold() {
      throw new Held();
    },
    canvas_open(width, height) {
      settle(canvas, width, height);
      [canvas.width, canvas.height] = guess();
    },
    canvas_size(size) {
      new Uint32Array(memory().buffer, size, 2).set([canvas.width, canvas.height]);
      return shown.scale;
    },
    set_title(ptr, len) {
      tree.named(text(ptr, len));
      names_page ||= document.title === "";
      if (names_page) document.title = text(ptr, len);
    },
    has_focus: () => typed.has_focus() && document.hasFocus(),
    is_seen,
    is_full_screen: () => document.fullscreenElement === canvas,
    set_full_screen(to) {
      const refused = (e) => console.warn(`ZUI: no full screen (${e.message})`);
      if (to) canvas.requestFullscreen?.().catch(refused);
      else if (document.fullscreenElement === canvas) document.exitFullscreen().catch(refused);
    },
    text_input: typed.input,
    text_area: typed.area,
    text_field(id, ptr, len, before, selected, how) {
      const upto = (n) => text(ptr, n);
      const start = upto(before).length;
      typed.show(id, upto(len), start, start + text(ptr + before, selected).length, how);
    },
    copy: (ptr, len) => clipboard.copy(text(ptr, len)),
    pasting() {
      if (clipboard.pasting() === null) return false;
      put([clipboard.pasting()]);
      return true;
    },
    ask_clipboard: clipboard.ask,
    choose_files: (id, accept, len, many) => given.open(id, text(accept, len), many !== 0),
    save_as: (ptr, len) => void put([given.save(text(ptr, len))]),
    set_cursor(ptr, len) {
      canvas.style.cursor = text(ptr, len);
    },
    hold_pointer(on) {
      holds = on !== 0;
      if (holds) canvas.requestPointerLock?.()?.catch((e) => console.warn(`ZUI: the pointer is not held (${e.message})`));
      else let_go();
    },
    open_url(ptr, len) {
      const to = URL.parse(text(ptr, len), location.href);
      // One that runs in the page is no address to go to.
      if (!to || to.protocol === "javascript:") return false;
      open(to, "_blank", "noopener");
      return true;
    },
    prefers_dark: is_dark,
    prefers_less_motion: () => still.matches,
    clock_ahead: (seconds) => -new Date(seconds * 1000).getTimezoneOffset() || 0,
    locale: (to) => new Uint8Array(memory().buffer, to, 4).set(locale()),
  };

  try {
    const [{ instance }] = await Promise.all([
      run(url, coming, { zui, wasi_snapshot_preview1: wasi(memory, { args: ["app", ...args], disk }) }, progress),
      ...Object.entries(files).map(async ([name, from]) => {
        const data = await (await get(from)).arrayBuffer().catch((e) => lost(from, e));
        disk.put(new URL(name, "file:///").pathname, new Uint8Array(data));
      }),
    ]);
    exports = instance.exports;
  } catch (e) {
    over.abort();
    throw e;
  }
  if (input.on_mac) exports.zui_mac();
  try {
    exports._start();
    throw new Exit(0);
  } catch (e) {
    if (!(e instanceof Held)) {
      over.abort();
      if (gpu.missing()) throw new Failed("browser", "WebGPU and WebGL 2 are not available", e);
      if (e.code !== 0) throw new Failed("app", e.message, e);
      // It ended without a window.
      return { close() {}, ended };
    }
  }

  // The app shows what has focus.
  canvas.style.outline = "none";
  if (getComputedStyle(canvas).touchAction === "auto") canvas.style.touchAction = "none";
  input.listen(canvas, { tell, turn, origin, text: typed, tree, clipboard, signal: over.signal });
  if (canvas.autofocus) typed.focus();
  if (!typed.has_focus()) tell("zui_event", input.focus_lost);

  on(document, "visibilitychange", () => {
    // A frame asked for in sight does not come out of it.
    cancelAnimationFrame(frame);
    frame = 0;
    look();
    wake();
  });
  on(document, "pointerlockchange", let_go);
  on(document, "fullscreenchange", () => tell("zui_event", input.resized));
  let was_dark = is_dark();
  function scheme() {
    if (is_dark() === was_dark) return;
    was_dark = !was_dark;
    tell("zui_event", input.theme);
  }
  on(dark, "change", scheme);
  // Pages with a theme of their own switch it by an attribute of these.
  const themes = new MutationObserver(scheme);
  for (const e of [document.documentElement, document.body]) themes.observe(e, { attributes: true });
  on(still, "change", () => tell("zui_event", input.motion));
  const in_view = new IntersectionObserver((entries) => {
    shown.in_view = entries.at(-1).isIntersecting;
    look();
  });
  in_view.observe(canvas);
  // Safari does not count device pixels.
  const counts = scale === undefined && "devicePixelContentBoxSize" in ResizeObserverEntry.prototype;
  const sizes = new ResizeObserver((entries) => {
    const { contentRect, devicePixelContentBoxSize } = entries.at(-1);
    shown.origin = [contentRect.left, contentRect.top];
    if (counts) fit([devicePixelContentBoxSize[0].inlineSize, devicePixelContentBoxSize[0].blockSize]);
    else resize(...guess());
  });
  sizes.observe(canvas, { box: counts ? "device-pixel-content-box" : "content-box" });
  over.signal.addEventListener("abort", () => {
    themes.disconnect();
    in_view.disconnect();
    sizes.disconnect();
  });
  // Zoomed, or moved to another display.
  function watch_scale() {
    matchMedia(`(resolution: ${devicePixelRatio}dppx)`).addEventListener("change", () => {
      fit([canvas.width, canvas.height]);
      watch_scale();
    }, { once: true, signal: over.signal });
  }
  if (scale === undefined) watch_scale();
  wake();
  return { close: () => tell("zui_event", input.close), ended };
}

function lost(from, e) {
  throw new Failed("download", `${from}: ${e.message}`, e);
}

async function get(from) {
  const got = await fetch(from).catch((e) => lost(from, e));
  if (!got.ok) throw new Failed("download", `${from}: ${got.status}`);
  return got;
}

async function run(url, coming, imports, progress) {
  let got = await coming;
  const { headers } = got;
  if (progress) {
    // Of a compressed file the server says how long it is compressed.
    const all = headers.has("Content-Encoding") ? 0 : Number(headers.get("Content-Length"));
    let come = 0;
    got = new Response(got.body.pipeThrough(new TransformStream({
      transform(part, to) {
        progress((come += part.length), all);
        to.enqueue(part);
      },
    })), { headers });
  }
  try {
    // Not every server knows what a .wasm file is.
    if (headers.get("Content-Type") !== "application/wasm") return await WebAssembly.instantiate(await got.arrayBuffer(), imports);
    return await WebAssembly.instantiateStreaming(got, imports);
  } catch (e) {
    if (e instanceof TypeError) lost(url, e);
    throw new Failed("browser", e.message, e);
  }
}

// The size of a canvas's content in CSS pixels.
function laid_out(canvas) {
  const css = getComputedStyle(canvas);
  const px = (name) => parseFloat(css[name]) || 0;
  return [canvas.clientWidth - px("paddingLeft") - px("paddingRight"), canvas.clientHeight - px("paddingTop") - px("paddingBottom")];
}

// Gives `canvas` the size `width` × `height` in CSS pixels where the page leaves it open, so that
// it depends on how many pixels it has.
function settle(canvas, width, height) {
  [canvas.width, canvas.height] = [1, 1];
  const before = laid_out(canvas);
  [canvas.width, canvas.height] = [2, 2];
  const after = laid_out(canvas);
  if (before[0] !== after[0]) canvas.style.width = `${width}px`;
  if (before[1] !== after[1]) canvas.style.height = `${height}px`;
}

// The user's country, the order of a date, and whether the clock has 24 hours, as `readLocale` takes it.
export function locale() {
  const country = new Intl.Locale(navigator.language).maximize().region ?? "";
  const first = new Intl.DateTimeFormat(navigator.language).formatToParts().find((p) => p.type !== "literal").type;
  const day = new Intl.DateTimeFormat(navigator.language, { hour: "numeric" }).resolvedOptions();
  const code = /^[A-Z]{2}$/.test(country) ? [...country].map((c) => c.charCodeAt(0)) : [0, 0];
  return [...code, { year: 0, day: 1, month: 2 }[first] ?? 0, day.hour12 ? 0 : 1];
}

// What the app asks of a system, as far as a page has it: clocks, chance, a console and the files of
// `disk`.
export function wasi(memory, { args = ["app"], print = null, disk = make_disk(memory) } = {}) {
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
      if (fd !== 1 && fd !== 2) return disk.calls.fd_write(fd, list, count, written);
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
      throw new Exit(code);
    },
  };
  return new Proxy(known, { get: (calls, name) => calls[name] ?? disk.calls[name] ?? (() => bad_file) });
}
