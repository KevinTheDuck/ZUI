// Runs programs built for the browser in one, without a window: tests, and others that end.
//
//   node browser.mjs [--software] [--out <folder>] <program.wasm>...
//
// What they write goes to `--out`. Uses the browser in $BROWSER, or the Chromium it finds.
import { mkdir, readFile, writeFile } from "node:fs/promises";
import { createServer } from "node:http";
import { basename, dirname, join } from "node:path";
import { fileURLToPath } from "node:url";
import { open } from "./chromium.mjs";

const here = dirname(fileURLToPath(import.meta.url));
const src = join(here, "../../src");
const args = process.argv.slice(2);
const software = take("--software") !== -1;
const out_at = take("--out");
const out = out_at === -1 ? null : args.splice(out_at, 1)[0];
const programs = args;

function take(flag) {
  const i = args.indexOf(flag);
  if (i !== -1) args.splice(i, 1);
  return i;
}

const files = {
  "/": [join(here, "run.html"), "text/html"],
  "/zui.js": [join(src, "platform/backend/web/zui.js"), "text/javascript"],
  "/input.js": [join(src, "platform/backend/web/input.js"), "text/javascript"],
  "/webgl.js": [join(src, "render/backend/web/webgl.js"), "text/javascript"],
  ...Object.fromEntries(programs.map((p, i) => [`/${i}.wasm`, [p, "application/wasm"]])),
};

let finish;
const finished = new Promise((resolve) => (finish = resolve));

const server = createServer(async (request, response) => {
  const { pathname } = new URL(request.url, "http://localhost");
  if (request.method === "GET") {
    const found = files[pathname];
    if (!found) return response.writeHead(404).end();
    return response.writeHead(200, { "content-type": found[1] }).end(await readFile(found[0]));
  }
  const parts = [];
  for await (const part of request) parts.push(part);
  const body = Buffer.concat(parts);
  if (pathname === "/log") process.stderr.write(body);
  if (pathname.startsWith("/out/") && out) {
    await mkdir(out, { recursive: true });
    await writeFile(join(out, basename(decodeURIComponent(pathname))), body);
  }
  response.writeHead(204).end();
  if (pathname === "/end") finish(Number(body.toString()));
});
await new Promise((resolve) => server.listen(0, "127.0.0.1", resolve));

const url = `http://127.0.0.1:${server.address().port}/?${programs.map((p) => encodeURIComponent(basename(p, ".wasm"))).join("&")}${out ? "#out" : ""}`;
const browser = await open(url, { software, gone: () => finish(1) });
const late = setTimeout(() => {
  console.error("the browser did not finish in time");
  finish(1);
}, 300_000);

process.exitCode = await finished;
clearTimeout(late);
await browser.close();
server.close();
