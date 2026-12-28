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
// How many colors a canvas has.
const read = `function read(canvas) {
    const flat = new OffscreenCanvas(canvas.width, canvas.height).getContext("2d");
    flat.drawImage(canvas, 0, 0);
    return new Set(new Uint32Array(flat.getImageData(0, 0, canvas.width, canvas.height).data.buffer).filter((v) => v !== 0)).size;
  }`;
const heard = `<script>
  window.problems = [];
  window.turns = 0;
  if (location.hash === "#webgl2") Object.defineProperty(Navigator.prototype, "gpu", { value: undefined });
  requestAnimationFrame(function turn() { turns++, requestAnimationFrame(turn); });
  ${read}
  // The most colors the app's canvas had, read as it was drawn: a moment later it may be empty.
  // Reading takes seconds on some machines, so not for long.
  window.drawn = 0;
  window.unread = "";
  let spent = 0;
  const next = requestAnimationFrame;
  window.requestAnimationFrame = (f) => next((now) => {
    f(now);
    const canvas = document.querySelector("canvas");
    if (drawn > 24 || spent > 2000 || !canvas?.width) return;
    const start = performance.now();
    try {
      drawn = Math.max(drawn, read(canvas));
    } catch (e) {
      unread = String(e);
    }
    spent += performance.now() - start;
  });
  addEventListener("error", (e) => problems.push(e.message));
  addEventListener("unhandledrejection", (e) => problems.push(String(e.reason)));
  const error = console.error;
  // Apps warn there too, of what a page cannot do.
  console.error = (...what) => (String(what[0]).startsWith("warning:") || problems.push(what.join(" ")), error(...what));
</script>`;
const server = createServer(async (request, response) => {
  const name = new URL(request.url, "http://localhost").pathname.slice(1) || "index.html";
  if (name === "plain") return response.writeHead(200, { "content-type": "text/html" }).end(plain_page);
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

const state = "JSON.stringify({ visible: document.visibilityState, focus: document.hasFocus(), turns, drawn, unread, webgpu: !!navigator.gpu, canvas: [...document.querySelectorAll('canvas')].map((c) => [c.width, c.height, c.clientWidth, c.clientHeight]), problems })";

// Safari's toolbar casts shadows on the page.
const plain = 24;

// A canvas of each kind without ZUI, from the left: 2D, WebGL 2 and WebGPU, each in one color.
const plain_page = `<!doctype html><style>body { margin: 0; background: #fff } canvas { display: block; position: absolute; top: 100px }</style>
<canvas width=100 height=100></canvas><canvas width=100 height=100 style="left: 100px"></canvas><canvas width=100 height=100 style="left: 200px"></canvas>
<script type=module>
  ${read}
  const [flat, gl, gpu] = document.querySelectorAll("canvas");
  const device = await (await navigator.gpu?.requestAdapter())?.requestDevice();
  const context = device && gpu.getContext("webgpu");
  context?.configure({ device, format: navigator.gpu.getPreferredCanvasFormat() });
  const cx = flat.getContext("2d");
  const on = gl.getContext("webgl2");
  window.losses = 0;
  gl.addEventListener("webglcontextlost", (e) => (losses++, e.preventDefault()));
  requestAnimationFrame(function turn() {
    cx.fillStyle = "#f00";
    cx.fillRect(0, 0, 100, 100);
    on?.clearColor(0, 1, 0, 1);
    on?.clear(on.COLOR_BUFFER_BIT);
    if (context) {
      const encoder = device.createCommandEncoder();
      encoder.beginRenderPass({ colorAttachments: [{ view: context.getCurrentTexture().createView(), loadOp: "clear", storeOp: "store", clearValue: [0, 0, 1, 1] }] }).end();
      device.queue.submit([encoder.finish()]);
    }
    window.reads ??= [flat, gl, gpu].map((canvas) => {
      try {
        return read(canvas) === 1;
      } catch (e) {
        return String(e);
      }
    });
    document.title = context ? "webgpu" : "webgl2";
    requestAnimationFrame(turn);
  });
</script>`;

let failed = false;
function say(ok, what) {
  console.log(`${ok ? "ok  " : "FAIL"} ${what}`);
  failed ||= !ok;
}
async function wait(code) {
  let got;
  for (const end = Date.now() + 15_000; (got = await page(code)) !== true && Date.now() < end; ) await sleep(100);
  return got;
}
async function until(what, code) {
  const got = await wait(code);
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
// The pixels of a PNG, a text for each, read here: a page that hangs could not.
function pixels(png) {
  const [width, height, depth, kind] = [png.readUInt32BE(16), png.readUInt32BE(20), png[24], png[25]];
  const parts = [];
  for (let at = 8; at < png.length; at += 12 + png.readUInt32BE(at)) {
    if (png.toString("latin1", at + 4, at + 8) === "IDAT") parts.push(png.subarray(at + 8, at + 8 + png.readUInt32BE(at)));
  }
  const rows = inflateSync(Buffer.concat(parts));
  const size = ({ 0: 1, 2: 3, 4: 2, 6: 4 }[kind] * depth) / 8;
  const stride = width * size;
  const got = [];
  let above = Buffer.alloc(stride);
  for (let y = 0; y < height; y++) {
    const filter = rows[y * (stride + 1)];
    const row = rows.subarray(y * (stride + 1) + 1, (y + 1) * (stride + 1));
    for (let x = 0; x < stride; x++) {
      const [a, b, c] = [x < size ? 0 : row[x - size], above[x], x < size ? 0 : above[x - size]];
      const [da, db, dc] = [Math.abs(b - c), Math.abs(a - c), Math.abs(a + b - 2 * c)];
      row[x] += [0, a, b, (a + b) >> 1, da <= db && da <= dc ? a : db <= dc ? b : c][filter];
    }
    for (let x = 0; x < stride; x += size) got.push(row.toString("latin1", x, x + size));
    above = row;
  }
  return { width, at: (x, y) => got[y * width + x], colors: new Set(got).size };
}
async function picture(name) {
  const png = Buffer.from(await ask("GET", "/screenshot"), "base64");
  if (opts.out) {
    await mkdir(opts.out, { recursive: true });
    await writeFile(join(opts.out, `${name}.png`), png);
  }
  return pixels(png);
}
// How many colors the browser shows, once there are more than a page without the app has.
async function colors(name) {
  let count;
  for (let i = 0; i < 20; i++) {
    await sleep(300);
    if ((count = (await picture(name)).colors) > plain) break;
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
  // Pictures may leave canvases out and reading them may fail, as on machines without a real GPU:
  // an app is held only to what works without ZUI.
  await ask("POST", "/url", { url: `http://127.0.0.1:${server.address().port}/plain` });
  await wait("document.title !== ''");
  await sleep(1000);
  const kind = await page("document.title");
  const shot = await picture("plain");
  const scale = shot.width / (await page("innerWidth"));
  const [white, ...canvases] = [[400, 250], [50, 150], [150, 150], [250, 150]].map((p) => shot.at(...p.map((v) => Math.round(v * scale))));
  const [flat, webgl2, webgpu] = canvases.map((color) => color !== white);
  const pictured = { webgl2, webgpu }[kind];
  const reads = await page("reads");
  const readable = reads[kind === "webgpu" ? 2 : 1] === true;
  console.log(`apps draw with ${kind}; pictures show canvases of 2D: ${flat}, WebGL 2: ${webgl2}, WebGPU: ${webgpu}; read: ${reads.join(", ")}; WebGL 2 was lost ${await page("losses")} times`);
  const draws = pictured || readable;
  if (!draws) console.log("no canvas is drawn here, even without ZUI: apps may lose their graphics too");

  const problems = async () => (await page("window.problems ?? []")).filter((p) => draws || p !== "error: rendering failed (GpuDevice); trying again");
  for (const name of ["tasks", "views", "styles", "actions", "lists", "motion", "drawing", "jobs", "windows", "board", "forms"]) {
    await open(name);
    if (readable) await until("and draws itself", `drawn > ${plain} || drawn + " " + unread`);
    const count = pictured ? await colors(name) : (await picture(name), plain + 1);
    if (pictured) say(count > plain, `and shows itself: ${count} colors`);
    if (count <= plain || (readable && !(await page(`drawn > ${plain}`)))) {
      console.log(await page(graphics).catch(String), await page(state).catch(String));
      // Whether it is WebGPU's doing.
      if (kind === "webgpu") {
        await ask("POST", "/url", { url: "about:blank" });
        await open(name, "#webgl2");
        console.log(`with WebGL 2: ${await colors(`${name} webgl2`)} colors, ${await page("drawn")} drawn`);
        await ask("POST", "/url", { url: "about:blank" });
      }
    }
    if (name !== "forms") say((await problems()).length === 0, `without a problem: ${(await problems()).join(", ")}`);
  }
  await ask("POST", "/url", { url: "about:blank" });
  await open("forms");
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
  say((await problems()).length === 0, `without a problem: ${(await problems()).join(", ")}`);
} catch (e) {
  say(false, e.stack);
} finally {
  if (session) await ask("DELETE", "").catch(() => {});
  driver.kill();
  server.close();
}
process.exitCode = failed ? 1 : 0;
