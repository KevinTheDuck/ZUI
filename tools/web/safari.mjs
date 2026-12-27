// Uses the examples in Safari, or another browser that has a WebDriver:
//
//   node safari.mjs [--driver chromedriver] [--out <folder>] <zig-out/web>
//
// Safari lets itself be driven after `sudo safaridriver --enable`. Pictures of what it shows go to `--out`.
import { spawn } from "node:child_process";
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import { join } from "node:path";
import { setTimeout as sleep } from "node:timers/promises";
import { parseArgs } from "node:util";
import { inflateSync } from "node:zlib";

const { values: opts, positionals: [folder] } = parseArgs({
  allowPositionals: true,
  options: { driver: { type: "string", default: "safaridriver" }, out: { type: "string" } },
});
const types = { html: "text/html", js: "text/javascript", wasm: "application/wasm" };
const heard = `<script>
  window.problems = [];
  window.turns = 0;
  if (location.hash === "#webgl2") Object.defineProperty(Navigator.prototype, "gpu", { value: undefined });
  requestAnimationFrame(function turn() { turns++, requestAnimationFrame(turn); });
  addEventListener("error", (e) => problems.push(e.message));
  addEventListener("unhandledrejection", (e) => problems.push(String(e.reason)));
  const error = console.error;
  // Apps warn there too, of what a page cannot do.
  console.error = (...what) => (String(what[0]).startsWith("warning:") || problems.push(what.join(" ")), error(...what));
</script>`;
const server = createServer(async (request, response) => {
  const name = new URL(request.url, "http://localhost").pathname.slice(1) || "index.html";
  const type = types[name.split(".").pop()];
  const data = type && (await readFile(join(folder, name)).catch(() => null));
  if (!data) return response.writeHead(404).end();
  response.writeHead(200, { "content-type": type }).end(type === "text/html" ? data.toString().replace("<style>", heard + "<style>") : data);
});
await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));

const port = 9515;
const driver = spawn(opts.driver, opts.driver.includes("chrome") ? [`--port=${port}`] : ["-p", String(port)], { stdio: ["ignore", "ignore", "inherit"] });
let session = "";
async function ask(method, path, body) {
  const got = await fetch(`http://127.0.0.1:${port}${session}${path}`, { method, body: body && JSON.stringify(body), headers: { "content-type": "application/json" } });
  const { value } = await got.json();
  if (value?.error) throw new Error(`${method} ${path}: ${value.error}: ${value.message}`);
  return value;
}
const page = (code) => ask("POST", "/execute/sync", { script: `return (${code})`, args: [] });

// What WebGL runs on.
const graphics = `(() => {
  const gl = document.createElement("canvas").getContext("webgl2");
  return gl && gl.getParameter(gl.getExtension("WEBGL_debug_renderer_info")?.UNMASKED_RENDERER_WEBGL ?? gl.RENDERER);
})()`;

const state = "JSON.stringify({ visible: document.visibilityState, focus: document.hasFocus(), turns, webgpu: !!navigator.gpu, canvas: [...document.querySelectorAll('canvas')].map((c) => [c.width, c.height, c.clientWidth, c.clientHeight]), problems })";

// Safari's toolbar casts shadows on the page.
const plain = 24;

let failed = false;
function say(ok, what) {
  console.log(`${ok ? "ok  " : "FAIL"} ${what}`);
  failed ||= !ok;
}
async function until(what, code) {
  let got;
  for (let i = 0; i < 100 && (got = await page(code)) !== true; i++) await sleep(100);
  say(got === true, got === true ? what : `${what}: ${JSON.stringify(got)}`);
}
const element = (role, name) => `[...document.querySelectorAll('[role=${role}]')].find((el) => (el.ariaLabel ?? el.textContent) === ${JSON.stringify(name)})`;
async function click(code) {
  const [x, y] = await page(`(() => { const r = (${code}).getBoundingClientRect(); return [r.x + Math.min(r.width / 2, 20), r.y + r.height / 2].map(Math.round); })()`);
  await ask("POST", "/actions", { actions: [{ type: "pointer", id: "mouse", parameters: { pointerType: "mouse" }, actions: [
    { type: "pointerMove", duration: 0, x, y }, { type: "pointerDown", button: 0 }, { type: "pause", duration: 50 }, { type: "pointerUp", button: 0 },
  ] }] });
}
async function type(text) {
  await ask("POST", "/actions", { actions: [{ type: "key", id: "keys", actions: [...text].flatMap((value) => [{ type: "keyDown", value }, { type: "keyUp", value }]) }] });
}
// How many colors a PNG has, counted here: a page that hangs could not.
function count_colors(png) {
  const [width, height, depth, kind] = [png.readUInt32BE(16), png.readUInt32BE(20), png[24], png[25]];
  const parts = [];
  for (let at = 8; at < png.length; at += 12 + png.readUInt32BE(at)) {
    if (png.toString("latin1", at + 4, at + 8) === "IDAT") parts.push(png.subarray(at + 8, at + 8 + png.readUInt32BE(at)));
  }
  const rows = inflateSync(Buffer.concat(parts));
  const size = ({ 0: 1, 2: 3, 4: 2, 6: 4 }[kind] * depth) / 8;
  const stride = width * size;
  const seen = new Set();
  let above = Buffer.alloc(stride);
  for (let y = 0; y < height; y++) {
    const filter = rows[y * (stride + 1)];
    const row = rows.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1));
    for (let x = 0; x < stride; x++) {
      const [a, b, c] = [x < size ? 0 : row[x - size], above[x], x < size ? 0 : above[x - size]];
      const [da, db, dc] = [Math.abs(b - c), Math.abs(a - c), Math.abs(a + b - 2 * c)];
      row[x] += [0, a, b, (a + b) >> 1, da <= db && da <= dc ? a : db <= dc ? b : c][filter];
    }
    for (let x = 0; x < stride; x += size) seen.add(row.toString("latin1", x, x + size));
    above = row;
  }
  return seen.size;
}
// How many the browser shows, once there are more than a page without the app has.
async function colors(name) {
  let png, count;
  for (let i = 0; i < 20; i++) {
    await sleep(300);
    png = Buffer.from(await ask("GET", "/screenshot"), "base64");
    if ((count = count_colors(png)) > plain) break;
  }
  if (opts.out) {
    await mkdir(opts.out, { recursive: true });
    await writeFile(join(opts.out, `${name}.png`), png);
  }
  return count;
}

try {
  for (let i = 0; ; i++) {
    try {
      await ask("GET", "/status");
      break;
    } catch (e) {
      if (i === 50) throw e;
      await sleep(200);
    }
  }
  const chrome = opts.driver.includes("chrome");
  const wanted = chrome
    ? { browserName: "chrome", "goog:chromeOptions": { args: ["--headless=new", "--use-angle=swiftshader", "--enable-unsafe-swiftshader"], ...(process.env.BROWSER && { binary: process.env.BROWSER }) } }
    : { browserName: "safari" };
  const { sessionId, capabilities } = await ask("POST", "/session", { capabilities: { alwaysMatch: wanted } });
  session = `/session/${sessionId}`;
  console.log(`${capabilities.browserName} ${capabilities.browserVersion}`);
  const open = async (name, how = "") => {
    await ask("POST", "/url", { url: `http://127.0.0.1:${server.address().port}/?${name}${how}` });
    await until(`${name} starts`, "document.title !== '' && document.querySelector('[id^=zui-]') !== null || problems.join(', ')");
  };
  for (const name of ["tasks", "views", "styles", "actions", "lists", "motion", "drawing", "jobs", "windows", "board", "forms"]) {
    await open(name);
    const count = await colors(name);
    say(count > plain, `and shows itself: ${count} colors`);
    if (count <= plain) {
      console.log(await page(graphics).catch(String), await page(state).catch(String));
      // Whether it is WebGPU's doing.
      if (await page("navigator.gpu !== undefined").catch(() => false)) {
        await ask("POST", "/url", { url: "about:blank" });
        await open(name, "#webgl2");
        console.log(`with WebGL 2: ${await colors(`${name} webgl2`)} colors`);
        await ask("POST", "/url", { url: "about:blank" });
      }
      continue;
    }
    if (name !== "forms") say((await page("problems")).length === 0, `without a problem: ${await page("problems.join(', ')")}`);
  }
  const focused = "document.activeElement";
  await click(element("textbox", "Name"));
  await until("a click puts the caret in a field", `${focused}.ariaLabel === "Name" && ${focused}.nodeName === "INPUT" || ${focused}.outerHTML`);
  await type("Ada");
  await until("keys type in it", `${focused}.value === "Ada" || ${focused}.value`);
  await type("\uE004");
  await until("Tab goes to the next", `${focused}.ariaLabel === "Email" || ${focused}.outerHTML`);
  const on = `${element("switch", "Email me about updates")}.ariaChecked`;
  const was = await page(on);
  await click(element("switch", "Email me about updates"));
  await until("a click turns a switch", `${on} !== "${was}"`);
  say((await page("problems")).length === 0, `without a problem: ${await page("problems.join(', ')")}`);
} catch (e) {
  say(false, e.stack);
} finally {
  if (session) await ask("DELETE", "").catch(() => {});
  driver.kill();
  server.close();
}
process.exitCode = failed ? 1 : 0;
