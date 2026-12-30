// Uses the examples in Chromium as a person does, with its mouse, fingers and keys, and compares
// what they show with what the same steps do without a browser: see `steps.zig`.
//
//   node drive.mjs [--software] [--webgpu] [--firefox <address>] [--chromium <address>] [--port <port>] [--out <folder>] [--only <app>] <steps.wasm> <app.wasm>...
//
// `--firefox` uses one that listens at an address, such as ws://127.0.0.1:9222: see `firefox.mjs`.
// `--chromium` uses one at such as http://127.0.0.1:9223; it finds the files given to apps only on this machine.
// Pictures that differ go to `--out`.
import { mkdir, mkdtemp, readFile, rm, writeFile } from "node:fs/promises";
import { createHash } from "node:crypto";
import { createServer } from "node:http";
import { tmpdir } from "node:os";
import { basename, dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { setTimeout as sleep } from "node:timers/promises";
import { parseArgs } from "node:util";
import { scripts } from "./scripts.mjs";
import { given, wanted } from "./tree.mjs";

const { values: opts, positionals: programs } = parseArgs({
  allowPositionals: true,
  options: { only: { type: "string" }, software: { type: "boolean", default: false }, webgpu: { type: "boolean", default: false }, out: { type: "string" }, firefox: { type: "string" }, chromium: { type: "string" }, port: { type: "string", default: "0" }, packed: { type: "string" } },
});
const here = dirname(fileURLToPath(import.meta.url));
const files = {
  "/": [join(here, "drive.html"), "text/html"],
  "/font.ttf": [join(here, "../../assets/fonts/noto-sans/NotoSans[wdth,wght].ttf"), "font/ttf"],
  ...Object.fromEntries((await scripts()).map((p) => [`/${basename(p)}`, [p, "text/javascript"]])),
  ...Object.fromEntries(programs.map((p) => [`/${basename(p)}`, [p, "application/wasm"]])),
};
// The page apps get, and with what can go wrong for it.
if (opts.packed) {
  const app = programs.find((p) => basename(p) === "example-forms.wasm");
  for (const at of ["page", "gone", "cut", "ends", "typeless"]) {
    files[`/${at}/`] = [join(here, "page.html"), "text/html"];
    files[`/${at}/zui.js`] = [opts.packed, "text/javascript"];
    if (at !== "gone") files[`/${at}/app.wasm`] = [app, at === "typeless" ? "application/octet-stream" : "application/wasm"];
  }
}
// As strict as a page with WebAssembly can be, but for the scripts and styles in the page itself.
function policy(html) {
  const hashes = (tag) => [...html.matchAll(new RegExp(`<${tag}[^>]*>([^]*?)</${tag}>`, "g"))].map(([, text]) => `'sha256-${createHash("sha256").update(text).digest("base64")}'`).join(" ");
  return `default-src 'none'; connect-src 'self' data:; script-src 'self' 'wasm-unsafe-eval' ${hashes("script")}; style-src ${hashes("style")}`;
}
const server = createServer(async (request, response) => {
  const { pathname } = new URL(request.url, "http://localhost");
  const found = files[pathname];
  if (!found) return response.writeHead(404).end();
  const data = await readFile(found[0]);
  const headers = { "content-type": found[1], "content-length": data.length, "cache-control": found[1] === "text/javascript" ? "no-cache" : "max-age=600" };
  if (found[1] === "text/html") headers["content-security-policy"] = policy(data.toString());
  response.writeHead(200, headers);
  if (pathname !== "/cut/app.wasm") return response.end(data);
  response.write(data.subarray(0, data.length / 2), () => response.destroy());
});
await new Promise((resolve) => server.listen(Number(opts.port), "127.0.0.1", resolve));

const problems = [];
// What apps said on the console.
const told = [];
let chooser = null;
const { drive } = await import(opts.firefox ? "./firefox.mjs" : "./chromium.mjs");
const browser = await drive({
  software: opts.software,
  webgpu: opts.webgpu,
  at: opts.firefox ?? opts.chromium,
  gone() {
    console.error("the browser ended");
    process.exit(1);
  },
}, {
  problem: (text) => problems.push(text),
  line: (text) => told.push(text),
  chooser: (asked) => chooser?.(asked),
});
const { send } = browser;
const late = setTimeout(() => {
  console.error("not done in time");
  browser.close().then(() => process.exit(1));
}, opts.firefox || opts.chromium ? 560_000 : 300_000);

async function page(expression) {
  const { result, exceptionDetails: e } = await send("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true });
  if (e) throw new Error(e.exception?.description ?? e.text);
  return result.value;
}

const mods = { shift: 8, ctrl: 2, alt: 1, super: 4, primary: process.platform === "darwin" ? 4 : 2 };
const bits = { shift: ["Shift", "ShiftLeft", 16], ctrl: ["Control", "ControlLeft", 17], alt: ["Alt", "AltLeft", 18] };
bits.primary = bits.ctrl;
const keys = {
  escape: ["Escape", "Escape", 27], enter: ["Enter", "Enter", 13, "\r"], tab: ["Tab", "Tab", 9], backspace: ["Backspace", "Backspace", 8], delete: ["Delete", "Delete", 46],
  left: ["ArrowLeft", "ArrowLeft", 37], end: ["End", "End", 35], f6: ["F6", "F6", 117], z: ["z", "KeyZ", 90],
  home: ["Home", "Home", 36], up: ["ArrowUp", "ArrowUp", 38], down: ["ArrowDown", "ArrowDown", 40], right: ["ArrowRight", "ArrowRight", 39],
  f5: ["F5", "F5", 116], "=": ["=", "Equal", 187], "-": ["-", "Minus", 189], "/": ["/", "Slash", 191], ".": [".", "Period", 190],
  "@": ["@", "Digit2", 50], "!": ["!", "Digit1", 49], " ": [" ", "Space", 32],
};
function key_of(name) {
  if (name.length > 1 && !keys[name]) throw new Error(`no key ${name}`);
  if (keys[name]) return keys[name];
  if (name === "ф") return [name, "KeyA", 65];
  if (/^\d$/.test(name)) return [name, `Digit${name}`, name.charCodeAt(0)];
  return [name, `Key${name.toUpperCase()}`, name.toUpperCase().charCodeAt(0)];
}
async function strike([key, code, vk, text], held = 0) {
  const e = { key, code, windowsVirtualKeyCode: vk, modifiers: held };
  if (!text && [...key].length === 1 && (held & ~mods.shift) === 0) text = key;
  // What the browser itself does with a key, which the protocol leaves out.
  const main = process.platform === "darwin" ? mods.super : mods.ctrl;
  const commands = held === main ? { v: ["paste"], c: ["copy"], x: ["cut"] }[key] : undefined;
  await send("Input.dispatchKeyEvent", { type: text ? "keyDown" : "rawKeyDown", text, commands, ...e });
  await send("Input.dispatchKeyEvent", { type: "keyUp", ...e });
}
async function press(combo) {
  const parts = combo.split(/-(?=.)/);
  const name = parts.pop();
  let held = 0;
  for (const m of parts) {
    held |= mods[m];
    const [key, code, vk] = bits[m];
    await send("Input.dispatchKeyEvent", { type: "rawKeyDown", key, code, windowsVirtualKeyCode: vk, modifiers: held });
  }
  let k = key_of(name);
  if (held & mods.shift && /^[a-z]$/.test(name)) k = [name.toUpperCase(), ...k.slice(1)];
  if (held & mods.shift && name === "1") k = keys["!"];
  await strike(k, held);
  for (const m of parts.reverse()) {
    held &= ~mods[m];
    const [key, code, vk] = bits[m];
    await send("Input.dispatchKeyEvent", { type: "keyUp", key, code, windowsVirtualKeyCode: vk, modifiers: held });
  }
}

let app;
let origin;
let scale = 1;
const at = ([x, y]) => ({ x: x + origin.x, y: y + origin.y });
async function show(name) {
  app = name;
  await page(`driven.apps.get("${name}").canvas.scrollIntoView({ block: "center" })`);
  await find();
}
// What an app does nothing with scrolls the page. `p` is to be in sight.
async function find([, y] = [0, 0]) {
  origin = await page(`{
    const top = driven.apps.get("${app}").canvas.getBoundingClientRect().y + ${y};
    if (${y} > 0 && (top < 0 || top >= innerHeight)) scrollBy(0, top - innerHeight / 2);
    const r = driven.apps.get("${app}").canvas.getBoundingClientRect();
    ({ x: r.x, y: r.y, width: r.width, height: r.height, top: scrollY })
  }`);
}
async function shot() {
  await find();
  const clip = { x: origin.x, y: origin.y + origin.top, width: origin.width, height: origin.height, scale: 1 };
  return (await send("Page.captureScreenshot", { format: "png", clip })).data;
}
const metrics = () => send("Emulation.setDeviceMetricsOverride", { width: 1000, height: 800, deviceScaleFactor: scale, mobile: false });
const buttons = ["left", "middle", "right"];

const steps = {
  async app({ name }) {
    await page(`driven.run("${name}")`);
    await show(name);
  },
  move: async (p) => (await find(p), await send("Input.dispatchMouseEvent", { type: "mouseMoved", ...at(p), button: held ? "left" : "none", buttons: held })),
  async down({ at: p, button, clicks }) {
    await find(p);
    held = 1 << [0, 2, 1][button];
    await send("Input.dispatchMouseEvent", { type: "mousePressed", ...at(p), button: buttons[button], buttons: held, clickCount: clicks });
    await page("driven.frame()");
  },
  async up({ at: p, button, clicks }) {
    held = 0;
    await send("Input.dispatchMouseEvent", { type: "mouseReleased", ...at(p), button: buttons[button], clickCount: clicks });
    await page("driven.frame()");
  },
  wheel: async ({ at: p, by }) => (await find(p), await send("Input.dispatchMouseEvent", { type: "mouseWheel", ...at(p), deltaX: by[0], deltaY: by[1] })),
  pinch: ({ at: p, by }) => send("Input.dispatchMouseEvent", { type: "mouseWheel", ...at(p), deltaX: 0, deltaY: by, modifiers: mods.ctrl }),
  touch: ({ phase, at: p }) => send("Input.dispatchTouchEvent", { type: { start: "touchStart", move: "touchMove", end: "touchEnd" }[phase], touchPoints: phase === "end" ? [] : [at(p)] }),
  // Things are where they were until the app has drawn.
  key: async (combo) => (await press(combo), await page("driven.frame()")),
  // The protocol has no AltGr. As Windows tells of it.
  altgr: ([key, code]) => page(`{
    const how = { key: "${key}", code: "${code}", keyCode: ${code.charCodeAt(3)}, bubbles: true, cancelable: true };
    const held = { ctrlKey: true, altKey: true, modifierAltGraph: true };
    document.activeElement.dispatchEvent(new KeyboardEvent("keydown", { ...how, ...held }));
    document.activeElement.dispatchEvent(new KeyboardEvent("keyup", how));
  }`),
  async type(text) {
    for (const c of text) await strike([c, ...key_of(c.toLowerCase()).slice(1)], /[A-Z@]/.test(c) ? mods.shift : 0);
  },
  async compose({ text, cursor }) {
    await page("driven.frame()");
    await send("Input.imeSetComposition", { text, selectionStart: cursor, selectionEnd: cursor });
  },
  commit: (text) => send("Input.insertText", { text }),
  async resize({ size, scale: s }) {
    scale = s;
    await metrics();
    await page(`{ const s = driven.apps.get("${app}").canvas.style; s.width = "${size[0]}px"; s.height = "${size[1]}px"; }`);
    await sleep(100);
    await show(app);
  },
  system: ({ dark, still }) => send("Emulation.setEmulatedMedia", { features: [
    { name: "prefers-color-scheme", value: dark ? "dark" : "light" },
    { name: "prefers-reduced-motion", value: still ? "reduce" : "no-preference" },
  ] }),
  wait: (ms) => sleep(ms),
  async read(name) {
    // Its clock goes on while a Firefox elsewhere is asked.
    if (opts.firefox && app === "views") return;
    const want = wanted(await page(`driven.tree(${JSON.stringify(`${app} ${name}`)})`));
    const until = Date.now() + 5000;
    let got;
    do {
      const unseen = await page(`driven.unseen("${app}")`);
      got = await (browser.given ? browser.given(app, unseen) : given(send, app, unseen));
      if (got.join("\n") === want.join("\n")) return say(true, `${app}: ${name}, read: ${want.length} nodes`);
      await sleep(100);
    } while (Date.now() < until);
    const i = want.findIndex((line, i) => line !== got[i]);
    say(false, `${app}: ${name}, read: line ${i + 1} is ${got[i]}, not ${want[i]}`);
    if (!opts.out) return;
    await mkdir(opts.out, { recursive: true });
    await writeFile(join(opts.out, `${app} ${name} got.txt`), got.join("\n") + "\n");
    await writeFile(join(opts.out, `${app} ${name} want.txt`), want.join("\n") + "\n");
  },
  async check(name) {
    const until = Date.now() + 8000;
    let off;
    let got;
    do {
      got = await shot();
      off = await page(`driven.differs(${JSON.stringify(`${app} ${name}`)}, "${got}", 4)`);
      if (off === null) {
        say(true, `${app}: ${name}`);
        return steps.read(name);
      }
      await sleep(40);
    } while (Date.now() < until);
    say(false, `${app}: ${name}: ${off}${opts.out ? ` (see ${opts.out})` : ""}`);
    if (!opts.out) return;
    await mkdir(opts.out, { recursive: true });
    await writeFile(join(opts.out, `${app} ${name} got.png`), got, "base64");
    await writeFile(join(opts.out, `${app} ${name} want.png`), await page(`driven.png(${JSON.stringify(`${app} ${name}`)})`), "base64");
  },
};
let held = 0;
let failed = false;
function say(ok, what) {
  console.error(`${ok ? "ok  " : "FAIL"} ${what}`);
  failed ||= !ok;
}
async function expect(what, expression) {
  const got = await page(expression);
  say(got === true, got === true ? what : `${what}: ${got}`);
}
async function until(what, expression) {
  for (let i = 0; i < 40 && (await page(expression)) !== true; i++) await sleep(50);
  await expect(what, expression);
}

// Whether the page's corner becomes dark or light.
async function expect_shot(what, scheme, change) {
  await page(change);
  let light;
  for (let i = 0; i < 40; i++) {
    const { data } = await send("Page.captureScreenshot", { format: "png", clip: { x: 0, y: 0, width: 4, height: 4, scale: 1 } });
    light = await page(`(async () => {
      const cx = new OffscreenCanvas(1, 1).getContext("2d");
      cx.drawImage(await createImageBitmap(new Blob([Uint8Array.from(atob("${data}"), (c) => c.charCodeAt(0))])), 0, 0);
      return cx.getImageData(0, 0, 1, 1).data[1];
    })()`);
    if (scheme === "dark" ? light < 80 : light > 180) return say(true, what);
    await sleep(50);
  }
  say(false, `${what}: its corner is ${light} of 255`);
}

async function windows() {
  const before = problems.length;
  await page("driven.run('windows')");
  await show("windows");
  const inside = (role, name) => `driven.element("windows", "${role}", "${name}")`;
  await until("an app that opens windows is there", `${inside("button", "New note")} !== undefined`);
  await page(`${inside("button", "New note")}.focus()`);
  await page(`${inside("button", "New note")}.click()`);
  await until("a second window opens in the canvas, and has the focus", `${inside("dialog", "Note")} !== undefined && document.activeElement === ${inside("dialog", "Note")}`);
  const place = async () => (await find(), await page(`{ const r = ${inside("dialog", "Note")}.getBoundingClientRect(); [r.x - ${origin.x}, r.y - ${origin.y}, r.width, r.height] }`));
  const drag = async (from, to) => {
    await steps.down({ at: from, button: 0, clicks: 1 });
    await steps.move(to);
    await steps.up({ at: to, button: 0, clicks: 1 });
    await sleep(300);
  };
  const [x, y, w, h] = await place();
  await drag([x + 30, y + 15], [x + 10, y + 25]);
  const moved = await place();
  say(Math.abs(moved[0] - x + 20) < 2 && Math.abs(moved[1] - y - 10) < 2, `it is moved by its title bar: ${moved}`);
  const right = moved[0] + moved[2];
  await drag([right, moved[1] + 60], [right - 40, moved[1] + 60]);
  const sized = await place();
  say(Math.abs(sized[2] - w + 40) < 2 && Math.abs(sized[3] - h) < 2, `and resized by an edge: ${sized}`);
  await steps.down({ at: [sized[0] + 60, sized[1] + 80], button: 0, clicks: 1 });
  await steps.up({ at: [sized[0] + 60, sized[1] + 80], button: 0, clicks: 1 });
  await steps.type("milk");
  await until("what is typed goes to it", `document.activeElement.value === "milk"`);
  await page(`${inside("button", "Close")}.click()`);
  problems.splice(before, problems.length, ...problems.slice(before).filter((p) => !p.includes("no tray icon")));
  await until("and it closes", `${inside("dialog", "Note")} === undefined && ${inside("button", "New note")} !== undefined`);
}

async function around(names) {
  const canvas = (name) => `driven.apps.get("${name}").canvas`;
  await expect("the page keeps its title", `document.title === "Driven"`);
  await show("drawing");
  await page("scrollBy(0, -100)");
  await show("board");
  const top = await page("scrollY");
  await steps.wheel({ at: [100, 100], by: [0, 240] });
  await until("a wheel the app has no use for scrolls the page", `scrollY > ${top}`);
  await show("lists");
  const kept = await page("scrollY");
  await steps.wheel({ at: [200, 200], by: [0, 240] });
  await sleep(300);
  await expect("one it has a use for does not", `scrollY === ${kept}`);

  // Where the page lets fingers scroll it.
  const swipe = async (name) => {
    await show(name);
    await page(`${canvas(name)}.style.touchAction = "pan-y"`);
    const from = await page("scrollY");
    await page(`{ window.kept = 0; window.watching = (e) => (kept += e.defaultPrevented); addEventListener("touchmove", watching); }`);
    await steps.touch({ phase: "start", at: [200, 200] });
    for (let y = 195; y >= 100; y -= 5) (await steps.touch({ phase: "move", at: [200, y] }), await sleep(16));
    await steps.touch({ phase: "end", at: [200, 100] });
    await sleep(300);
    await page(`{ ${canvas(name)}.style.touchAction = "none"; removeEventListener("touchmove", watching); }`);
    return [(await page("scrollY")) - from, await page("kept")];
  };
  const [[in_list, by_app], [past, by_none]] = [await swipe("lists"), await swipe("board")];
  // The fingers of Firefox's protocol scroll no page.
  say(in_list === 0 && by_app > 10 && by_none === 0 && (past > 50 || opts.firefox), `a finger scrolls a list, or the page where the app has no use for it: ${[in_list, by_app, past, by_none]}`);

  await show("styles");
  await steps.move([60, 60]);
  await until("the pointer shows what it is on", `${canvas("styles")}.style.cursor === "pointer"`);

  await page(`window.opened = []; window.open = (...how) => (opened.push(how.join(" ")), null)`);
  await show("heard");
  await page(`${canvas("heard")}.focus()`);
  // Checked in Chromium alone.
  if (!opts.firefox) {
    const locked = `(document.pointerLockElement === ${canvas("heard")})`;
    await steps.move([240, 100]);
    await steps.down({ at: [240, 100], button: 1, clicks: 1 });
    await until("the page holds the pointer in place", locked);
    await steps.move([200, 90]);
    await steps.move([120, 100]);
    await until("and tells the app how far it moved", `document.body.textContent.includes("held by -80, 10 to 120, 100")`);
    await steps.up({ at: [120, 100], button: 1, clicks: 1 });
    await until("and lets go of it with the button", `!${locked}`);
    await steps.move([240, 100]);
  }
  await strike(keys.tab);
  await strike(keys.enter);
  await until("a link opens in a tab of its own", `opened.join() === "https://example.com/?a=b _blank noopener"`);

  // From the button before the apps through the first to the next, and back.
  await page("scrollTo(0, 0); document.querySelector('#before').focus()");
  await strike(keys.tab);
  await expect("Tab comes into an app", `driven.focused() === "${names[0]}"`);
  for (let i = 0; i < 20 && (await page("driven.focused()")) === names[0]; i++) await strike(keys.tab);
  await expect("and goes out of it", `driven.focused() === "${names[1]}"`);
  await press("shift-tab");
  await expect("and back in", `driven.focused() === "${names[0]}"`);
  for (let i = 0; i < 20 && (await page("driven.focused()")) === names[0]; i++) await press("shift-tab");
  await expect("and out before it", `document.activeElement.id === "before"`);

  // The clock and the dot go on by themselves.
  await page("driven.apps.get('views').app.close(); driven.apps.get('motion').app.close()");
  await page("scrollTo(0, document.body.scrollHeight)");
  await sleep(1500);
  const before = await page("driven.frames()");
  await sleep(1500);
  const asked_for = (await page("driven.frames()")) - before;
  say(asked_for === 0, `apps at rest ask for no frames: ${asked_for}`);

  // One that moves rests out of sight, and starts again on a canvas it left.
  await page("driven.run('motion')");
  await sleep(1000);
  const unseen = await page("driven.frames()");
  await sleep(500);
  const wasted = (await page("driven.frames()")) - unseen;
  say(wasted === 0, `nor does one that moves, out of sight: ${wasted}`);
  await show("motion");
  await sleep(300);
  const seen = await page("driven.frames()");
  await sleep(500);
  const drawn = (await page("driven.frames()")) - seen;
  say(drawn > 5, `until it is seen: ${drawn}`);

  // In a tab behind another, its timers go on but it draws nothing.
  await page("scrollTo(0, 0); driven.hide(true)");
  await show("tasks");
  await sleep(300);
  const behind = await page("driven.frames()");
  await sleep(1200);
  await expect("a hidden page asks for no frames", `driven.frames() === ${behind}`);
  await page("driven.hide(false)");
  await steps.check("deleted");
}

async function says(what, line, more = false) {
  for (let i = 0; i < 60 && !told.includes(line); i++) await sleep(50);
  const ok = told.includes(line);
  say(ok, ok ? what : `${what}: not ${line} but ${JSON.stringify(told.slice(-3))}`);
  if (!more) told.length = 0;
}

// Typing as input methods, corrections and phones do it, the clipboard, and files.
async function writing() {
  const folder = await mkdtemp(join(tmpdir(), "zui-driven-"));
  const origins = { origin: `http://127.0.0.1:${server.address().port}` };
  await send("Browser.grantPermissions", { ...origins, permissions: ["clipboardReadWrite", "clipboardSanitizedWrite"] });
  await show("typed");
  const name = [240, 45], notes = [240, 110], pin = [240, 215];
  const click = async (p) => (await steps.down({ at: p, button: 0, clicks: 1 }), await steps.up({ at: p, button: 0, clicks: 1 }), await page("driven.frame()"));
  const field = "document.activeElement";
  const clear = async () => (await press("primary-a"), await press("backspace"), await page("driven.frame()"), (told.length = 0));

  await click([240, 380]);
  await expect("a tapped field has the focus before the tap is over, for a phone's keyboard", `{
    const canvas = driven.apps.get("typed").canvas;
    const r = canvas.getBoundingClientRect();
    const [clientX, clientY] = [r.x + ${name[0]}, r.y + ${name[1]}];
    canvas.focus();
    const was = ${field}.tagName;
    canvas.setPointerCapture = () => {};
    for (const type of ["pointerdown", "pointerup"]) canvas.dispatchEvent(new PointerEvent(type, { pointerId: 9, pointerType: "touch", isPrimary: true, clientX, clientY, bubbles: true, cancelable: true }));
    delete canvas.setPointerCapture;
    was + " " + ${field}.tagName === "DIV INPUT" || was + " " + ${field}.tagName;
  }`);
  await page(`{
    const canvas = driven.apps.get("typed").canvas;
    for (const type of ["mousedown", "mouseup"]) canvas.dispatchEvent(new MouseEvent(type, { detail: 1, bubbles: true, cancelable: true }));
    driven.frame();
  }`);
  await expect("and keeps it when the browser has the tap click as well", `${field}.tagName === "INPUT" || ${field}.tagName`);
  await click(name);
  await clear();
  await steps.type("ab日d");
  await page("driven.frame()");
  await page(`${field}.setSelectionRange(1, 3)`);
  await sleep(50);
  await page("driven.frame()");
  await steps.type("c");
  told.splice(0, told.length - 1);
  await says("what the keyboard of a phone selects is selected", 'name: "acd"');
  await clear();
  await steps.type("teh");
  await says("keys type", 'name: "teh"');
  await page("driven.frame()");
  // As a phone's keyboard does.
  await page(`${field}.setSelectionRange(0, 3); document.execCommand("insertText", false, "the ")`);
  await says("a word is corrected", 'name: "the "');
  await page("driven.frame()");
  await page(`document.execCommand("delete")`);
  await says("a character is taken back without a key", 'name: "the"');
  await page("driven.frame()");
  await steps.compose({ text: "日", cursor: 1 });
  await click(notes);
  await says("a press elsewhere keeps what is composed", 'name: "the日"');
  await clear();
  await steps.type("one");
  await page("driven.frame()");
  await page(`document.execCommand("insertText", false, "\\n")`);
  await says("a phone's Enter starts a line", 'notes: "one\\n"');
  await steps.type("two");
  await page("driven.frame()");
  await expect("the field holds what is typed", `${field}.value === "one\\ntwo" && ${field}.selectionStart === 7`);
  const at = await page(`{ const r = ${field}.getBoundingClientRect(), c = driven.apps.get("typed").canvas.getBoundingClientRect(); [r.x - c.x, r.y - c.y, r.height] }`);
  say(at[0] > 30 && at[0] < 80 && at[1] > notes[1] && at[1] < notes[1] + 40 && at[2] > 10, `it is at the caret: ${at.map(Math.round)}`);
  await expect("and scrolled to it, for what an input method shows", `${field}.scrollLeft > 10`);
  told.length = 0;
  await press("primary-z");
  await says("the app undoes, not the browser", 'notes: "one\\n"');

  await press("primary-a");
  await press("primary-x");
  await says("cut", 'notes: ""');
  // Windows' own ends lines with two characters.
  await until("to the clipboard", `navigator.clipboard.readText().then((t) => t.replaceAll("\\r", "") === "one\\n")`);
  await press("primary-v");
  await press("primary-v");
  await says("and pasted twice", 'notes: "one\\none\\n"');
  await press("primary-a");
  await press("primary-c");
  await until("copied", `navigator.clipboard.readText().then((t) => t.replaceAll("\\r", "") === "one\\none\\n")`);
  await page(`navigator.clipboard.writeText("asked")`);
  await click(name);
  await clear();
  await press("f6");
  await says("pasted by the app's own command", 'name: "asked"');

  // On a page that did not come by HTTPS there is none.
  await page(`Object.defineProperty(navigator, "clipboard", { configurable: true, value: undefined })`);
  await steps.type("!");
  await press("primary-a");
  await press("primary-c");
  await press("end");
  await page("delete navigator.clipboard");
  await until("copied without HTTPS", `navigator.clipboard.readText().then((t) => t === "asked!")`);
  await press("backspace");

  await click(pin);
  await steps.type("12");
  await says("a secret is typed", 'pin: "12"');
  await page("driven.frame()");
  await expect("the page does not get it", `${field}.type === "password" && ${field}.value === "••" && ${field}.inputMode === "numeric"`);
  await click(name);
  await expect("and gets the next text", `${field}.type === "text" && ${field}.value === "asked"`);

  const files = [join(folder, "a.txt"), join(folder, "b c.md")];
  await writeFile(files[0], "first");
  await writeFile(files[1], "zweité");
  await send("Page.setInterceptFileChooserDialog", { enabled: true });
  const button = async (x) => {
    const [y, asked] = [252, new Promise((resolve) => (chooser = resolve))];
    await click([x, y]);
    const got = await Promise.race([asked, sleep(5000)]);
    if (!got && opts.out) await writeFile(join(opts.out, "unasked.png"), await shot(), "base64");
    if (!got) throw new Error("the browser did not ask for files");
    return got;
  };
  const open = await button(45);
  const asking = `document.querySelectorAll("body > input[type=file]").length`;
  await expect("with an element of the page, which Safari keeps", `${asking} === 1`);
  say(open.mode === "selectMultiple", `the browser asks for files: ${open.mode}`);
  await send("DOM.setFileInputFiles", { files, backendNodeId: open.backendNodeId });
  await says("they are opened", 'opened b c.md: "zweité"');
  const again = await button(45);
  const { object } = await send("DOM.resolveNode", { backendNodeId: again.backendNodeId });
  const accept = await send("Runtime.callFunctionOn", { objectId: object.objectId, returnByValue: true,
    functionDeclaration: "function () { this.dispatchEvent(new Event('cancel')); return this.accept }" });
  say(accept.result.value === ".txt,.md", `of the kinds named: ${accept.result.value}`);
  await says("or none", "opened nothing");
  await expect("and leaves none behind", `${asking} === 0`);

  await click(notes);
  await clear();
  await steps.type("kept");
  await send("Browser.setDownloadBehavior", { behavior: "allow", downloadPath: folder });
  await click([112, 252]);
  let got = "";
  for (let i = 0; i < 60 && got === ""; i++) (await sleep(50), (got = await readFile(join(folder, "notes.txt"), "utf8").catch(() => "")));
  say(got === "kept", `what is saved is downloaded: ${JSON.stringify(got)}`);

  await find();
  const drag = async (data, p) => {
    for (const type of ["dragEnter", "dragOver", "drop"]) await send("Input.dispatchDragEvent", { type, ...at_app(p), data: { items: [], dragOperationsMask: 1, ...data } });
  };
  const at_app = ([x, y]) => ({ x: x + origin.x, y: y + origin.y });
  told.length = 0;
  await drag({ files: [files[0]] }, [240, 350]);
  await says("a file is dropped", 'dropped a.txt: "first"');
  await click(name);
  await clear();
  await drag({ items: [{ mimeType: "text/plain", data: "dragged" }] }, name);
  await says("text is dropped in a field", 'name: "dragged"');

  told.length = 0;
  await click([180, 252]);
  await click([180, 252]);
  await says("a setting is kept", "count 2");
  await rm(folder, { recursive: true });
}

// Uses apps by their elements alone, as screen readers do: no pointer, and no key but what types.
async function reading() {
  const element = (app, role, name) => `driven.element("${app}", "${role}", "${name}")`;
  await page("driven.run('forms')");
  await show("forms");
  await until("its elements are there", `${element("forms", "textbox", "Name")} !== undefined`);
  await page(`${element("forms", "textbox", "Name")}.focus()`);
  await page("driven.frame()");
  await steps.type("Ada");
  await until("a field a reader goes to is typed in", `document.activeElement.value === "Ada" && document.activeElement.ariaLabel === "Name"`);
  await page(`${element("forms", "button", "Save")}.click()`);
  await until("a button it clicks tells what is wrong", `document.activeElement.ariaLabel === "Email" && document.activeElement.ariaInvalid === "true"`);
  await steps.type("ada@example.com");
  await page("driven.frame()");
  await page(`${element("forms", "button", "Save")}.click()`);
  await until("the form is sent, and it is said", `driven.said("forms")[0].includes("Saved")`);

  await page(`${element("forms", "spinbutton", "Seats")}.focus()`);
  await page("driven.frame()");
  await expect("a number field a reader goes past stays what it is", `document.activeElement === ${element("forms", "spinbutton", "Seats")}`);
  const place = () => page(`{ const r = ${element("forms", "spinbutton", "Seats")}.getBoundingClientRect(), c = driven.apps.get("forms").canvas.getBoundingClientRect(); [r.x - c.x + 10, r.y - c.y + r.height / 2] }`);
  // Elements follow what is drawn a moment later, here past the error that is gone.
  let seats = await place();
  for (let was; `${was}` !== `${seats}`; ) (await sleep(300), (was = seats), (seats = await place()));
  // The browser may have scrolled to what got the focus.
  await find(seats);
  await steps.down({ at: seats, button: 0, clicks: 1 });
  await steps.up({ at: seats, button: 0, clicks: 1 });
  await until("until it is pressed", `document.activeElement.nodeName === "INPUT"`);
  await press("up");
  await until("and takes keys", `document.activeElement.nodeName === "INPUT" && document.activeElement.ariaValueNow === "5"`);
  await steps.type("1");
  await until("and text", `document.activeElement.value.includes("1")`);

  await page("driven.run('parts')");
  await show("parts");
  await until("with all kinds of them", `${element("parts", "checkbox", "Wrap")} !== undefined`);
  await page(`${element("parts", "checkbox", "Wrap")}.click()`);
  await until("a checkbox it clicks", `${element("parts", "checkbox", "Wrap")}.ariaChecked === "false"`);
  await page(`${element("parts", "slider", "Volume")}.focus()`);
  await page("driven.frame()");
  await strike(keys.right);
  await until("a slider it goes to takes keys", `Number(${element("parts", "slider", "Volume")}.ariaValueNow) > 30`);
  await page(`${element("parts", "tab", "Lists")}.click()`);
  await until("a tab it clicks", `${element("parts", "option", "File 1")} !== undefined`);
  const nine = `((row, list) => row !== undefined && row.getBoundingClientRect().top >= list.getBoundingClientRect().top - 1 &&
    row.getBoundingClientRect().bottom <= list.getBoundingClientRect().bottom + 1)(${element("parts", "option", "File 9")}, ${element("parts", "listbox", "Files")})`;
  await page(`${element("parts", "option", "File 9")}.scrollIntoView()`);
  await until("what it has in view the app scrolls to", nine);
  // As early as can be, and with the browser too slow to tell of it before the elements are put in place.
  for (const [when, busy] of [["as the list appears", 0], ["and in a slow browser", 200]]) {
    await page(`${element("parts", "tab", "Controls")}.click()`);
    await until("another tab", `${element("parts", "option", "File 9")} === undefined`);
    await page(`{
      const seen = new MutationObserver(() => {
        const row = ${element("parts", "option", "File 9")};
        if (!row) return;
        seen.disconnect();
        row.scrollIntoView();
        for (const to = performance.now() + ${busy}; performance.now() < to; );
      });
      seen.observe(driven.apps.get("parts").canvas.nextElementSibling, { childList: true, subtree: true });
      ${element("parts", "tab", "Lists")}.click();
    }`);
    await until(`the same ${when}`, nine);
  }
  await page("driven.frame()");
  await pages("a reader");
}

// As a reader does with a gesture of its own: a list goes on by what shows of it, and back.
async function pages(who) {
  const list = `driven.element("parts", "listbox", "Files")`;
  // The rows in sight, once what the app does is in the page.
  const seen = () => page(`new Promise((done) => {
    const turn = (left) => {
      driven.frame();
      if (left > 0) return setTimeout(turn, 60, left - 1);
      const at = ${list}.getBoundingClientRect();
      done([...${list}.querySelectorAll("[role=option]")].filter((el) => {
        const r = el.getBoundingClientRect();
        return r.top >= at.top - 1 && r.bottom <= at.bottom + 1;
      }).map((el) => Number(/\\d+/.exec(el.ariaLabel ?? el.textContent)[0])));
    };
    turn(4);
  })`);
  // The same, but no longer `old`.
  const after = async (old) => {
    for (let i = 0; i < 10 && String(await seen()) === String(old); i++);
    return seen();
  };
  await page(`${list}.scrollTo(0, 0)`);
  const first = await seen();
  await page(`${list}.scrollTop += ${list}.clientHeight`);
  const next = await after(first);
  await page(`${list}.scrollTop += ${list}.clientHeight`);
  const third = await after(next);
  await page(`${list}.scrollTop -= 2 * ${list}.clientHeight`);
  const back = await after(third);
  const follows = (a, b) => a.length > 1 && b.length > 1 && b[0] - a.at(-1) >= 1 && b[0] - a.at(-1) <= 2;
  say(follows(first, next) && follows(next, third) && String(back) === String(first), `${who} scrolls a list by pages: ${[first, next, third, back].map((r) => `${r[0]}-${r.at(-1)}`)}`);
}

// Command does on a Mac what Control does elsewhere.
async function mac(load, follow) {
  await send("Emulation.setUserAgentOverride", { userAgent: "Macintosh", platform: "MacIntel", userAgentMetadata: {
    platform: "macOS", platformVersion: "", architecture: "", model: "", mobile: false } });
  mods.primary = mods.super;
  bits.primary = ["Meta", "MetaLeft", 91];
  console.error("as on a Mac");
  await follow(await load(), ["actions", "forms", "typed"]);
  await says("a file of the page's is there from the start", "given hello", true);
  await says("files work as on any system", "files work");
  await show("typed");
  await steps.down({ at: [180, 252], button: 0, clicks: 1 });
  await steps.up({ at: [180, 252], button: 0, clicks: 1 });
  await says("a setting is there on the next visit", "count 3");
}

// Fields whose keyboard is on the screen.
async function phone(load) {
  await send("Emulation.setUserAgentOverride", { userAgent: "iPhone", platform: "iPhone", userAgentMetadata: {
    platform: "iPhone", platformVersion: "", architecture: "", model: "", mobile: true } });
  await send("Emulation.setTouchEmulationEnabled", { enabled: true, maxTouchPoints: 5 });
  console.error("as on an iPhone");
  await load();
  for (const name of ["typed", "forms"]) await page(`driven.run("${name}")`);
  const field = "document.activeElement";
  const tap = async (at) => {
    for (const phase of ["start", "end"]) await steps.touch({ phase, at });
    await page("driven.frame()");
  };
  await show("typed");
  await tap([240, 110]);
  await send("Input.insertText", { text: "first\nsecond one" });
  await page("driven.frame()");
  const caret = (at) => page(`{
    const el = ${field};
    el.setSelectionRange(${at}, ${at});
    new Promise((done) => setTimeout(() => {
      driven.frame();
      driven.frame();
      const r = el.getBoundingClientRect(), c = driven.apps.get("typed").canvas.getBoundingClientRect();
      done([r.x - c.x, r.y - c.y, r.width, r.height].map(Math.round));
    }, 50));
  }`);
  const [end, start] = [await caret(16), await caret(6)];
  say(Math.abs(end[0] - start[0]) < 25 && end[1] === start[1] && end[2] > 80 && end[3] > 30, `a field is where its text is, for a finger on the keyboard: ${start}, ${end}`);
  await expect("which moves the caret", `${field}.selectionStart === 6`);
  // Moved again after the app has heard of 8 and before it draws, and the browser tells of 3 only later.
  await page(`{
    const el = ${field};
    addEventListener("selectionchange", () => requestAnimationFrame(() => el.setSelectionRange(3, 3)), { capture: true, once: true });
    el.setSelectionRange(8, 8);
  }`);
  await page("driven.frame()");
  await page("driven.frame()");
  await expect("also right before the app draws", `${field}.selectionStart === 3`);

  await show("forms");
  const place = (role, name) => page(`{
    const r = driven.element("forms", "${role}", "${name}").getBoundingClientRect(), c = driven.apps.get("forms").canvas.getBoundingClientRect();
    [r.x - c.x + Math.min(r.width / 2, 20), r.y - c.y + r.height / 2];
  }`);
  const seats = await place("textbox", "Seats");
  await expect("a number field is a text field that says its number", `driven.element("forms", "textbox", "Seats").textContent === "4" && !document.querySelector("[role=spinbutton], [aria-valuenow]")`);
  await tap(await place("button", "Increase"));
  await expect("a field's buttons bring up no keyboard", `${field}.ariaLabel === "Seats" && ${field}.inputMode === "none" || ${field}.outerHTML`);
  await tap(seats);
  await expect("a tap on it does", `${field}.ariaLabel === "Seats" && ${field}.inputMode === "numeric" || ${field}.outerHTML`);
  // By a tap outside the app, or the keyboard's own button.
  await page(`${field}.blur()`);
  await page("driven.frame()");
  await steps.touch({ phase: "start", at: seats });
  await page("driven.frame()");
  const early = await page(`${field} === document.body`);
  await steps.touch({ phase: "end", at: seats });
  say(early && await page(`${field}.ariaLabel === "Seats" && ${field}.inputMode === "numeric"`), "a tap on it after the keyboard was closed gives it the focus as the finger lifts, for the keyboard to come");

  // VoiceOver's double tap: a finger that goes down and up at once, then a click on the element.
  const press = (role, name) => page(`{
    const el = driven.element("forms", "${role}", "${name}"), r = el.getBoundingClientRect(), { canvas } = driven.apps.get("forms");
    const at = { clientX: r.x + r.width / 2, clientY: r.y + r.height / 2, pointerType: "touch", pointerId: 77, isPrimary: true, bubbles: true, cancelable: true };
    for (const type of ["pointerdown", "pointerup"]) canvas.dispatchEvent(new PointerEvent(type, at));
    el.click();
    const now = document.activeElement.ariaLabel;
    new Promise((done) => setTimeout(() => (driven.frame(), done(now)), 150));
  }`);
  const is_on = `driven.element("forms", "switch", "Email me about updates").ariaChecked`;
  const was_on = await page(is_on);
  await press("switch", "Email me about updates");
  await until("VoiceOver switches a switch once", `${is_on} === "${was_on !== "true"}"`);
  await press("button", "Decrease");
  const seats_now = `(document.activeElement.ariaLabel === "Seats" ? document.activeElement.value : driven.element("forms", "textbox", "Seats").textContent)`;
  const count_was = Number(await page(seats_now));
  await press("button", "Decrease");
  await until("and steps a number once", `Number(${seats_now}) === ${count_was - 1}`);
  say((await press("textbox", "Seats")) === "Seats", "a field it clicks has the focus at once, for the keyboard to come");
  await expect("and takes digits", `${field}.nodeName === "INPUT" && ${field}.inputMode === "numeric" || ${field}.outerHTML`);
  await send("Input.insertText", { text: "7" });
  await page("driven.frame()");
  await press("switch", "Email me about updates");
  await until("which are its number", `driven.element("forms", "textbox", "Seats").textContent === "7"`);

  await page("driven.run('parts')");
  await show("parts");
  await until("another app is there", `driven.element("parts", "tab", "Lists") !== undefined`);
  await page(`driven.element("parts", "tab", "Lists").click()`);
  await until("with its lists", `driven.element("parts", "option", "File 1") !== undefined`);
  await pages("VoiceOver");
  await expect("which it does to what a finger could", `getComputedStyle(driven.element("parts", "listbox", "Files")).overflowY === "auto"`);
}

// The page that comes with ZUI, and what it says when something goes wrong.
async function started() {
  const words = "document.querySelector('p').textContent";
  // A page leaves WebGPU without a GPU to WebGL 2.
  const as_fast = opts.webgpu && opts.software ? 'Object.defineProperty(GPUAdapterInfo.prototype, "isFallbackAdapter", { value: false });' : "";
  const open = async (at, before = "") => {
    const { identifier } = await send("Page.addScriptToEvaluateOnNewDocument", { source: `
      document.addEventListener("securitypolicyviolation", (e) => console.error("refused by the page's policy: " + e.violatedDirective + " " + e.blockedURI));
      window.said = [];
      addEventListener("DOMContentLoaded", () => new MutationObserver(() => said.push(${words})).observe(document.querySelector("p"), { childList: true }));
      ${as_fast}
      ${before}` });
    await send("Page.navigate", { url: `http://127.0.0.1:${server.address().port}/${at}/` });
    const settled = `location.pathname === "/${at}/" && document.readyState === "complete" && window.said?.length > 0 && !/^Loading/.test(${words})`;
    for (let i = 0; i < 200 && (await page(settled).catch(() => false)) !== true; i++) await sleep(50);
    await send("Page.removeScriptToEvaluateOnNewDocument", { identifier });
  };
  const runs = `${words} === "" && document.title === "Account" && document.querySelector("[role=switch]") !== null`;
  await open("page");
  await until("the page that comes with ZUI runs an app, under a strict policy", runs);
  say(await page("said.some((s) => /^Loading [0-9]+%$/.test(s))"), "and tells how much has come");
  const looks = (scheme) => expect_shot(`and is ${scheme} as the page is`, scheme, `document.documentElement.style.colorScheme = "${scheme}"`);
  await looks("dark");
  await looks("light");
  await open("typeless");
  await until("a server need not know what a .wasm file is", runs);
  const fails = async (what, at, says, before) => {
    const known = problems.length;
    await open(at, before);
    await until(what, `${words}.startsWith("${says}") && document.querySelector("p").role === "alert"`);
    // It tells the console too.
    say(problems.splice(known).length > 0, "and says so on the console");
  };
  await fails("a page whose app is not there says so", "gone", "The app could not be loaded");
  await fails("and one whose app comes only in part", "cut", "The app could not be loaded");
  const without = `
    const get = HTMLCanvasElement.prototype.getContext;
    HTMLCanvasElement.prototype.getContext = function (kind, ...how) { return kind === "webgl2" ? null : get.call(this, kind, ...how); };`;
  const no_webgpu = 'Object.defineProperty(Navigator.prototype, "gpu", { value: undefined });';
  await fails("and one in a browser without WebGPU and WebGL 2", "page", "This app needs a newer browser", without + no_webgpu);
  // As where the browser draws with another GPU.
  const drew = `
    const get = HTMLCanvasElement.prototype.getContext;
    HTMLCanvasElement.prototype.getContext = function (kind, ...how) { (window.drew ??= []).push(kind); return get.call(this, kind, ...how); };`;
  const black = "OffscreenCanvasRenderingContext2D.prototype.getImageData = (x, y, w, h) => new ImageData(w, h);";
  if (opts.webgpu) {
    await open("page", drew);
    await until("a page draws with WebGPU by itself", `${runs} && drew?.includes("webgpu") && !drew.includes("webgl2")`);
    await open("page", drew + black);
    await until("and with WebGL 2 where that would stay black", `${runs} && drew?.includes("webgl2")`);
  }
  // Its seconds are shorter here.
  const hurry = "const wait = setTimeout; window.setTimeout = (f, ms, ...how) => wait(f, ms === 1000 ? 100 : ms, ...how);";
  const lose = opts.webgpu ? `${hurry}
    let away = false;
    const [adapter, device] = [GPU.prototype.requestAdapter, GPUAdapter.prototype.requestDevice];
    GPU.prototype.requestAdapter = async function (...how) { return away ? null : adapter.call(this, ...how); };
    GPUAdapter.prototype.requestDevice = async function (...how) {
      const got = await device.call(this, ...how);
      window.graphics = { loseContext: () => { away = true; got.destroy(); }, restoreContext: () => { away = false; } };
      return got;
    };` : `${hurry}
    const get = HTMLCanvasElement.prototype.getContext;
    HTMLCanvasElement.prototype.getContext = function (kind, ...how) {
      const gl = get.call(this, kind, ...how);
      if (kind === "webgl2") window.graphics ??= gl.getExtension("WEBGL_lose_context");
      return gl;
    };`;
  const before = problems.length;
  await open("page", lose);
  await page("graphics.loseContext(); new Promise((done) => setTimeout(done, 100)).then(() => graphics.restoreContext())");
  await sleep(600);
  await until("a page whose graphics come back goes on", runs);
  const more = problems.splice(before).filter((p) => !/GPU|GpuDevice/.test(p));
  say(more.length === 0, `and says no more of it than that they were gone${more.map((p) => `: ${p}`)}`);
  await fails("and one whose graphics stay away says so", "page", "The app has stopped", `${lose}
    addEventListener("load", () => { const at = setInterval(() => document.querySelector("[role=switch]") && (clearInterval(at), graphics.loseContext()), 20); });`);
  await fails("and one whose app stops", "ends", "The app has stopped", `
    const run = WebAssembly.instantiateStreaming;
    WebAssembly.instantiateStreaming = async (from, imports) => {
      const { module, instance } = await run(from, imports);
      let turns = 0;
      return { module, instance: { exports: { ...instance.exports, zui_turn: () => (++turns > 3 ? imports.wasi_snapshot_preview1.proc_exit(1) : (instance.exports.zui_turn(), 0)) } } };
    };`);
}

try {
  await metrics();
  await steps.system({ dark: false, still: false });
  const load = async () => {
    await send("Page.navigate", { url: `http://127.0.0.1:${server.address().port}/?${opts.webgpu ? "webgpu" : "webgl"}` });
    while (!(await page("window.driven !== undefined").catch(() => false))) await sleep(20);
    return page("driven.plan()");
  };
  const plan = await load();
  const names = plan.filter((s) => s.app).map((s) => s.app.name);
  const follow = async (plan, only) => {
    let skipped = false;
    for (const step of plan) {
      const [what, how] = Object.entries(step)[0];
      if (what === "app") skipped = only && !only.includes(how.name);
      if (!skipped) await steps[what](how);
    }
  };
  await follow(plan, opts.only && [opts.only]);
  if (!opts.only || opts.only === "windows") await windows();
  if (!opts.only) await around(names);
  if (!opts.only || opts.only === "typed") await writing();
  if (!opts.only || opts.only === "reading") await reading();
  if (opts.packed && (!opts.only || opts.only === "page")) await started();
  if (!opts.only || opts.only === "mac") await mac(load, follow);
  if (!opts.firefox && (!opts.only || opts.only === "phone")) await phone(load);
  for (const p of problems) say(false, p);
} catch (e) {
  for (const p of problems) say(false, p);
  say(false, e.stack);
}
clearTimeout(late);
await browser.close();
server.close();
process.exitCode = failed ? 1 : 0;
