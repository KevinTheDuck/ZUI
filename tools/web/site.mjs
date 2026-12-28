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

// Each size with the theme the page is switched to.
const readers = [{ width: 1280, height: 900, mobile: false, theme: "dark" }, { width: 390, height: 844, mobile: true, theme: "light" }];
let ran = 0;
for (const name of (await readdir(site)).filter((f) => f.endsWith(".html")).sort()) {
  if (!(await readFile(join(site, name), "utf8")).includes("data-example=")) continue;
  for (const { theme, ...size } of readers) {
    await send("Emulation.setDeviceMetricsOverride", { ...size, deviceScaleFactor: 1 });
    await send("Page.navigate", { url: `http://127.0.0.1:${server.address().port}/${name}` });
    const at = `${name}, ${size.width} wide`;
    await until(`${at}: has its examples`, `location.pathname === "/${name}" && document.querySelectorAll("figure[data-example] button").length > 0 && document.readyState === "complete" && document.querySelector("figcaption button").onclick !== null`);
    say(await page(`document.documentElement.scrollWidth <= innerWidth`), `${at}: is no wider than the window`);
    if ((await page("document.documentElement.dataset.theme")) !== theme) await page(`document.querySelector(".theme").click()`);
    for (let i = 0; i < await page(`document.querySelectorAll("figure[data-example]").length`); i++) {
      const figure = `document.querySelectorAll("figure[data-example]")[${i}]`;
      const example = await page(`${figure}.dataset.example`);
      await page(`(${figure}.scrollIntoView({ block: "center" }), ${figure}.querySelector("button").click())`);
      await until(`${at}: ${example} runs`, `${figure}.classList.contains("runs") && ${figure}.querySelector("canvas").offsetHeight > 100 && ${figure}.querySelector("canvas").parentElement.querySelectorAll("[role]").length > 1`);
      ran++;
      if (opts.out) {
        await sleep(400);
        await writeFile(join(opts.out, `${name}-${size.width}-${example}.png`), await shot(), "base64");
      }
      await page(`${figure}.querySelector("button").click()`);
      await until(`${at}: ${example} stops, and can run again`, `!${figure}.querySelector("canvas") && ${figure}.querySelector("button").textContent === "Run" && ${figure}.querySelector("img").offsetHeight > 0`);
    }
  }
}
say(ran > 0, `${ran} runs`);
say(problems.length === 0, `no errors on the console${problems.map((p) => `\n     ${p}`).join("")}`);
await close();
server.close();
