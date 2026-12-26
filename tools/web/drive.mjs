// Uses the examples in Chromium as a person does, with its mouse, fingers and keys, and compares
// what they show with what the same steps do without a browser: see `steps.zig`.
//
//   node drive.mjs [--software] [--out <folder>] [--only <app>] <steps.wasm> <app.wasm>...
//
// Pictures that differ go to `--out`.
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import { basename, dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { setTimeout as sleep } from "node:timers/promises";
import { parseArgs } from "node:util";
import { open } from "./chromium.mjs";

const { values: opts, positionals: programs } = parseArgs({
  allowPositionals: true,
  options: { only: { type: "string" }, software: { type: "boolean", default: false }, out: { type: "string" } },
});
const here = dirname(fileURLToPath(import.meta.url));
const src = join(here, "../../src");
const files = {
  "/": [join(here, "drive.html"), "text/html"],
  "/zui.js": [join(src, "platform/backend/web/zui.js"), "text/javascript"],
  "/input.js": [join(src, "platform/backend/web/input.js"), "text/javascript"],
  "/webgl.js": [join(src, "render/backend/web/webgl.js"), "text/javascript"],
  ...Object.fromEntries(programs.map((p) => [`/${basename(p).replace("example-", "")}`, [p, "application/wasm"]])),
};
const server = createServer(async (request, response) => {
  const found = files[new URL(request.url, "http://localhost").pathname];
  if (!found) return response.writeHead(404).end();
  response.writeHead(200, { "content-type": found[1] }).end(await readFile(found[0]));
});
await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));

const problems = [];
const browser = await open("about:blank", {
  software: opts.software,
  driven: true,
  gone() {
    console.error("the browser ended");
    process.exit(1);
  },
});
const late = setTimeout(() => {
  console.error("not done in time");
  browser.close().then(() => process.exit(1));
}, 300_000);

// The DevTools protocol: JSON, each message ended by a zero.
const [to, from] = browser.pipes;
const asked = new Map();
let rest = "";
let session;
from.setEncoding("utf8").on("data", (data) => {
  const parts = (rest + data).split("\0");
  rest = parts.pop();
  for (const part of parts) {
    const m = JSON.parse(part);
    if (m.method === "Runtime.exceptionThrown") problems.push(m.params.exceptionDetails.exception?.description ?? m.params.exceptionDetails.text);
    if (m.method === "Runtime.consoleAPICalled" && m.params.type === "error") problems.push(m.params.args.map((a) => a.value ?? a.description).join(" "));
    if (!m.id) continue;
    const { resolve, reject } = asked.get(m.id);
    asked.delete(m.id);
    m.error ? reject(new Error(m.error.message)) : resolve(m.result);
  }
});
let id = 0;
function send(method, params = {}) {
  to.write(JSON.stringify({ id: ++id, method, params, sessionId: session }) + "\0");
  return new Promise((resolve, reject) => asked.set(id, { resolve, reject }));
}
async function page(expression) {
  const { result, exceptionDetails: e } = await send("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true });
  if (e) throw new Error(e.exception?.description ?? e.text);
  return result.value;
}

const mods = { shift: 8, ctrl: 2, alt: 1, super: 4, primary: process.platform === "darwin" ? 4 : 2 };
const bits = { shift: ["Shift", "ShiftLeft", 16], ctrl: ["Control", "ControlLeft", 17], alt: ["Alt", "AltLeft", 18] };
bits.primary = bits.ctrl;
const keys = {
  enter: ["Enter", "Enter", 13, "\r"], tab: ["Tab", "Tab", 9], backspace: ["Backspace", "Backspace", 8], delete: ["Delete", "Delete", 46],
  home: ["Home", "Home", 36], up: ["ArrowUp", "ArrowUp", 38], down: ["ArrowDown", "ArrowDown", 40], right: ["ArrowRight", "ArrowRight", 39],
  f5: ["F5", "F5", 116], "=": ["=", "Equal", 187], "-": ["-", "Minus", 189], "/": ["/", "Slash", 191], ".": [".", "Period", 190],
  "@": ["@", "Digit2", 50], "!": ["!", "Digit1", 49], " ": [" ", "Space", 32],
};
function key_of(name) {
  if (keys[name]) return keys[name];
  if (name === "ф") return [name, "KeyA", 65];
  if (/^\d$/.test(name)) return [name, `Digit${name}`, name.charCodeAt(0)];
  return [name, `Key${name.toUpperCase()}`, name.toUpperCase().charCodeAt(0)];
}
async function strike([key, code, vk, text], held = 0) {
  const e = { key, code, windowsVirtualKeyCode: vk, modifiers: held };
  if (!text && [...key].length === 1 && (held & ~mods.shift) === 0) text = key;
  await send("Input.dispatchKeyEvent", { type: text ? "keyDown" : "rawKeyDown", text, ...e });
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
// What an app does nothing with scrolls the page.
async function find() {
  origin = await page(`{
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
  move: async (p) => (await find(), await send("Input.dispatchMouseEvent", { type: "mouseMoved", ...at(p), button: held ? "left" : "none", buttons: held })),
  async down({ at: p, button, clicks }) {
    await find();
    held = 1 << [0, 2, 1][button];
    await send("Input.dispatchMouseEvent", { type: "mousePressed", ...at(p), button: buttons[button], buttons: held, clickCount: clicks });
    await page("driven.frame()");
  },
  async up({ at: p, button, clicks }) {
    held = 0;
    await send("Input.dispatchMouseEvent", { type: "mouseReleased", ...at(p), button: buttons[button], clickCount: clicks });
  },
  wheel: async ({ at: p, by }) => (await find(), await send("Input.dispatchMouseEvent", { type: "mouseWheel", ...at(p), deltaX: by[0], deltaY: by[1] })),
  pinch: ({ at: p, by }) => send("Input.dispatchMouseEvent", { type: "mouseWheel", ...at(p), deltaX: 0, deltaY: by, modifiers: mods.ctrl }),
  touch: ({ phase, at: p }) => send("Input.dispatchTouchEvent", { type: { start: "touchStart", move: "touchMove", end: "touchEnd" }[phase], touchPoints: phase === "end" ? [] : [at(p)] }),
  key: press,
  // The protocol has no AltGr. As Windows tells of it.
  altgr: ([key, code]) => page(`{
    const how = { key: "${key}", code: "${code}", bubbles: true, cancelable: true };
    const held = { ctrlKey: true, altKey: true, modifierAltGraph: true };
    document.activeElement.dispatchEvent(new KeyboardEvent("keydown", { ...how, ...held }));
    document.activeElement.dispatchEvent(new KeyboardEvent("keyup", how));
  }`),
  async type(text) {
    for (const c of text) await strike([c, ...key_of(c.toLowerCase()).slice(1)], /[A-Z@]/.test(c) ? mods.shift : 0);
  },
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
  async check(name) {
    const until = Date.now() + 8000;
    let off;
    let got;
    do {
      got = await shot();
      off = await page(`driven.differs(${JSON.stringify(`${app} ${name}`)}, "${got}", 4)`);
      if (off === null) return say(true, `${app}: ${name}`);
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

  await show("styles");
  await steps.move([60, 60]);
  await until("the pointer shows what it is on", `${canvas("styles")}.style.cursor === "pointer"`);

  await page(`window.opened = []; window.open = (...how) => (opened.push(how.join(" ")), null)`);
  await show("heard");
  await strike(keys.tab);
  await strike(keys.enter);
  await until("a link opens in a tab of its own", `opened.join() === "https://example.com/?a=b _blank noopener"`);

  // From the button before the apps through the first to the next, and back.
  await page("scrollTo(0, 0); document.querySelector('#before').focus()");
  await strike(keys.tab);
  await expect("Tab comes into an app", `document.activeElement === ${canvas(names[0])}`);
  for (let i = 0; i < 20 && (await page("document.activeElement.id")) === names[0]; i++) await strike(keys.tab);
  await expect("and goes out of it", `document.activeElement === ${canvas(names[1])}`);
  await strike(keys.tab, mods.shift);
  await expect("and back in", `document.activeElement === ${canvas(names[0])}`);
  for (let i = 0; i < 20 && (await page("document.activeElement.id")) === names[0]; i++) await strike(keys.tab, mods.shift);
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

// Command does on a Mac what Control does elsewhere.
async function mac(load, follow) {
  await send("Emulation.setUserAgentOverride", { userAgent: "Macintosh", platform: "MacIntel", userAgentMetadata: {
    platform: "macOS", platformVersion: "", architecture: "", model: "", mobile: false } });
  mods.primary = mods.super;
  bits.primary = ["Meta", "MetaLeft", 91];
  console.error("as on a Mac");
  await follow(await load(), ["actions", "forms"]);
}

try {
  const { targetInfos } = await send("Target.getTargets");
  ({ sessionId: session } = await send("Target.attachToTarget", { targetId: targetInfos.find((t) => t.type === "page").targetId, flatten: true }));
  await send("Runtime.enable");
  await send("Page.enable");
  await metrics();
  await steps.system({ dark: false, still: false });
  const load = async () => {
    await send("Page.navigate", { url: `http://127.0.0.1:${server.address().port}/` });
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
  if (!opts.only) await around(names);
  if (!opts.only || opts.only === "mac") await mac(load, follow);
  for (const p of problems) say(false, p);
} catch (e) {
  for (const p of problems) say(false, p);
  say(false, e.stack);
}
clearTimeout(late);
await browser.close();
server.close();
process.exitCode = failed ? 1 : 0;
