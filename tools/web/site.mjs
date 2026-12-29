// Runs the examples on the documentation's pages in Chromium, as a reader would:
// node site.mjs [--software] [--out <folder>] <site> <examples.wasm> <zui.js>
import { mkdir, readdir, readFile, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import { extname, join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { parseArgs } from "node:util";
import { drive } from "./chromium.mjs";

const { values: opts, positionals: [site, examples, script] } = parseArgs({
  allowPositionals: true,
  options: { software: { type: "boolean", default: false }, out: { type: "string" } },
});
const kinds = { ".html": "text/html", ".js": "text/javascript", ".css": "text/css", ".wasm": "application/wasm", ".svg": "image/svg+xml", ".png": "image/png", ".jpg": "image/jpeg", ".ttf": "font/ttf", ".json": "application/json" };
const server = createServer(async (request, response) => {
  const name = new URL(request.url, "http://localhost").pathname.slice(1);
  const from = { "examples.wasm": examples, "zui.js": script }[name] ?? join(site, name);
  const data = await readFile(from).catch(() => null);
  if (!data) return response.writeHead(404).end();
  response.writeHead(200, { "content-type": kinds[extname(name)] ?? "application/octet-stream", "content-length": data.length, "cache-control": "max-age=600" }).end(data);
});
await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));

const problems = [];
const { send, close } = await drive({ software: opts.software, gone: () => process.exit(1) }, { problem: (text) => problems.push(text), line() {}, chooser() {} });
async function page(expression) {
  const { result, exceptionDetails } = await send("Runtime.evaluate", { expression, awaitPromise: true, returnByValue: true });
  if (exceptionDetails) throw new Error(exceptionDetails.exception?.description ?? exceptionDetails.text);
  return result.value;
}
function say(fine, what) {
  console.log(`${fine ? "ok  " : "FAIL"} ${what}`);
  if (!fine) process.exitCode = 1;
}
async function until(what, expression) {
  let got;
  for (let i = 0; i < 200 && !(got = await page(expression).catch(() => false)); i++) await sleep(50);
  say(Boolean(got), what);
}
async function shot() {
  return (await send("Page.captureScreenshot", { format: "png" })).data;
}
if (opts.out) await mkdir(opts.out, { recursive: true });

// What an app has more of than its window ends with an element of its own there. What is not in a box
// that scrolls ends above the window's end.
const whole = `[...document.querySelectorAll("figure[data-example] canvas")].every((canvas) => {
  const shown = canvas.nextElementSibling.firstElementChild;
  const scrolls = (el) => el !== shown && (["auto", "hidden"].includes(el.style.overflow) || scrolls(el.parentElement));
  const end = shown.getBoundingClientRect().bottom + 1;
  return !shown.querySelector(":scope > [aria-hidden]:not([id])") && [...shown.querySelectorAll("[id]")].every((el) => el.getBoundingClientRect().bottom <= end || scrolls(el.parentElement));
})`;
// Each size with the theme the page is switched to.
const readers = [{ width: 1280, height: 900, mobile: false, theme: "dark" }, { width: 390, height: 844, mobile: true, theme: "light" }];
let ran = 0;
for (const name of (await readdir(site)).filter((f) => f.endsWith(".html")).sort()) {
  if (!(await readFile(join(site, name), "utf8")).includes("data-example=")) continue;
  for (const { theme, ...size } of readers) {
    await send("Emulation.setDeviceMetricsOverride", { ...size, deviceScaleFactor: 1 });
    await send("Page.navigate", { url: `http://127.0.0.1:${server.address().port}/${name}` });
    const at = `${name}, ${size.width} wide`;
    await until(`${at}: has its examples`, `location.pathname === "/${name}" && document.querySelectorAll("figure[data-example]").length > 0 && document.readyState === "complete"`);
    say(await page(`document.documentElement.scrollWidth <= innerWidth`), `${at}: is no wider than the window`);
    if ((await page("document.documentElement.dataset.theme")) !== theme) await page(`document.querySelector(".theme").click()`);
    for (let i = 0; i < await page(`document.querySelectorAll("figure[data-example]").length`); i++) {
      const figure = `document.querySelectorAll("figure[data-example]")[${i}]`;
      const example = await page(`${figure}.dataset.example`);
      const seen = (what) => `${figure}.querySelector("${what}").getClientRects().length > 0`;
      if (!(await page(`!${seen("picture")} && (${figure}.classList.contains("runs") || ${seen(".loading")})`))) say(false, `${at}: ${example} shows that it loads, and no picture`);
      await page(`${figure}.scrollIntoView({ block: "center" })`);
      await until(`${at}: ${example} runs`, `${figure}.classList.contains("runs") && ${figure}.querySelector("canvas").offsetHeight > 100 && ${figure}.querySelector("canvas").parentElement.querySelectorAll("[role]").length > 1 && ${figure}.querySelector("figcaption").hidden`);
      ran++;
      if (opts.out) {
        await sleep(400);
        await writeFile(join(opts.out, `${name}-${size.width}-${example}.png`), await shot(), "base64");
      }
    }
    say(await page(`document.activeElement === document.body`), `${at}: no example took the focus`);
    await sleep(400);
    say(await page(whole), `${at}: all of each example shows without scrolling`);
  }
}
say(ran > 0, `${ran} runs`);

// One that gets longer as it is used, in a page that gets narrower.
await send("Emulation.setDeviceMetricsOverride", { width: 1280, height: 900, mobile: false, deviceScaleFactor: 1 });
await send("Page.navigate", { url: `http://127.0.0.1:${server.address().port}/first-app.html` });
await until("the task list runs", `location.pathname === "/first-app.html" && document.querySelector("figure").classList.contains("runs")`);
const place = await page(`(() => { const { x, y } = document.querySelector("canvas").getBoundingClientRect(); return { x: x + 100, y: y + 42 }; })()`);
for (const type of ["mousePressed", "mouseReleased"]) await send("Input.dispatchMouseEvent", { type, ...place, button: "left", clickCount: 1 });
const long = `document.querySelector("canvas").offsetHeight > 400 && ${whole}`;
await until("a click on its field gives that the focus", `document.activeElement.matches("figure input")`);
for (let i = 0; i < 6; i++) {
  await send("Input.insertText", { text: `Task ${i}` });
  for (const type of ["keyDown", "keyUp"]) await send("Input.dispatchKeyEvent", { type, key: "Enter", code: "Enter", windowsVirtualKeyCode: 13, text: type === "keyDown" ? "\r" : undefined });
  await until(`has task ${i + 4}`, `document.querySelectorAll("figure [role=checkbox]").length === ${i + 4}`);
}
await until("it is as tall as nine tasks are", long);
await send("Emulation.setDeviceMetricsOverride", { width: 390, height: 844, mobile: true, deviceScaleFactor: 1 });
await until("and in a narrow page", `document.querySelector("canvas").offsetWidth < 400 && ${long}`);

// Browsers that lack something, as `script` makes this one.
async function lacking(script, what, then) {
  const { identifier } = await send("Page.addScriptToEvaluateOnNewDocument", { source: script });
  await send("Page.navigate", { url: `http://127.0.0.1:${server.address().port}/index.html?${encodeURIComponent(what)}` });
  await until(`${what}: the page is there`, `location.search !== "" && decodeURIComponent(location.search.slice(1)) === ${JSON.stringify(what)} && document.readyState === "complete"`);
  await then();
  await send("Page.removeScriptToEvaluateOnNewDocument", { identifier });
}
const figures = `[...document.querySelectorAll("figure[data-example]")]`;
const first = `${figures}[0]`;
const pictured = `(${first}.querySelector("img").offsetHeight > 0 && ${first}.querySelector("img").naturalWidth > 0 && ${first}.querySelector(".loading").offsetHeight === 0)`;
await send("Emulation.setDeviceMetricsOverride", { width: 1280, height: 900, mobile: false, deviceScaleFactor: 1 });
await lacking(`Object.defineProperty(navigator, "connection", { value: { saveData: true } })`, "a reader who saves data", async () => {
  await page(`${first}.scrollIntoView({ block: "center" })`);
  await sleep(500);
  say(await page(`!document.querySelector("canvas") && !performance.getEntriesByType("resource").some((r) => r.name.endsWith(".wasm")) && ${first}.querySelector("button").offsetHeight > 0 && ${pictured}`), "has pictures, with a button");
  await page(`${first}.querySelector("button").click()`);
  await until("which runs one", `${first}.classList.contains("runs") && ${first}.contains(document.activeElement)`);
});
// The canvas of one of two GPUs stays black.
await lacking(`{
  window.asked = [];
  const device = { destroy() {} };
  Object.defineProperty(navigator, "gpu", { value: { async requestAdapter(how) {
    asked.push(how.powerPreference);
    return { info: {}, limits: {}, requestDevice: async () => device };
  } } });
  const get = OffscreenCanvas.prototype.getContext;
  OffscreenCanvas.prototype.getContext = function (kind, how) { return kind === "webgpu" ? null : get.call(this, kind, how); };
}`, "a GPU that shows nothing", async () => {
  for (let i = 0; i < await page(`${figures}.length`); i++) {
    await page(`${figures}[${i}].scrollIntoView({ block: "center" })`);
    await until(`example ${i + 1} runs without it`, `${figures}[${i}].classList.contains("runs")`);
  }
  const asked = await page("asked.join()");
  say(asked === "low-power", `and no GPU is asked for again: ${asked}`);
});
say(problems.length === 0, `no errors on the console${problems.map((p) => `\n     ${p}`).join("")}`);
problems.length = 0;
await lacking(`Object.defineProperty(navigator, "gpu", { value: undefined }); HTMLCanvasElement.prototype.getContext = () => null;`, "a browser without graphics", async () => {
  await page(`${first}.scrollIntoView({ block: "center" })`);
  await until("keeps the picture, and says why", `!${first}.querySelector("canvas") && ${pictured} && ${first}.querySelector("[role=status]").textContent.includes("WebGL 2") && ${first}.querySelector("button").offsetHeight === 0`);
});
await lacking(`{
  const get = window.fetch;
  window.fetch = (url, ...rest) => String(url).includes("examples.wasm") && !window.back ? Promise.reject(new TypeError("Failed to fetch")) : get(url, ...rest);
}`, "a download that fails", async () => {
  await page(`${first}.scrollIntoView({ block: "center" })`);
  await until("shows the picture, with a button", `${pictured} && ${first}.querySelector("button").offsetHeight > 0`);
  await page(`window.back = true; ${first}.querySelector("button").click()`);
  await until("which runs it once the download works", `${first}.classList.contains("runs") && !${pictured}`);
});
await close();
server.close();
