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

const { values: opts, positionals: [folder] } = parseArgs({
  allowPositionals: true,
  options: { driver: { type: "string", default: "safaridriver" }, out: { type: "string" } },
});
const types = { html: "text/html", js: "text/javascript", wasm: "application/wasm" };
const heard = `<script>
  window.problems = [];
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
  if (value?.error) throw new Error(`${method} ${path}: ${value.message}`);
  return value;
}
const page = (code) => ask("POST", "/execute/sync", { script: `return (${code})`, args: [] });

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
// How many colors the browser shows, which is one when nothing is drawn.
async function colors(name) {
  const png = await ask("GET", "/screenshot");
  if (opts.out) {
    await mkdir(opts.out, { recursive: true });
    await writeFile(join(opts.out, `${name}.png`), Buffer.from(png, "base64"));
  }
  return ask("POST", "/execute/async", { args: [png], script: `
    const [png, done] = arguments, shot = new Image();
    shot.onload = () => {
      const canvas = Object.assign(document.createElement("canvas"), { width: shot.width, height: shot.height }), cx = canvas.getContext("2d");
      cx.drawImage(shot, 0, 0);
      done(new Set(new Uint32Array(cx.getImageData(0, 0, shot.width, shot.height).data.buffer)).size);
    };
    shot.src = "data:image/png;base64," + png;` });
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
  const open = async (name) => {
    await ask("POST", "/url", { url: `http://127.0.0.1:${server.address().port}/?${name}` });
    await until(`${name} starts`, "document.title !== '' && document.querySelector('[id^=zui-]') !== null || problems.join(', ')");
  };
  for (const name of ["tasks", "views", "styles", "actions", "lists", "motion", "drawing", "jobs", "windows", "board", "forms"]) {
    await open(name);
    await sleep(300);
    const count = await colors(name);
    say(count > 8, `and shows itself: ${count} colors`);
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
