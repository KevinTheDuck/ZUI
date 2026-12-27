// Fails when the files a page loads have grown too large to download: node size.mjs <zui.js> <examples.wasm>
import { readFile } from "node:fs/promises";
import { basename } from "node:path";
import { gzipSync } from "node:zlib";

// Compressed, in thousands of bytes.
const most = { "zui.js": 20.5, "examples.wasm": 1200 };

for (const file of process.argv.slice(2)) {
  const size = gzipSync(await readFile(file), { level: 9 }).length / 1000;
  const name = basename(file);
  const fits = size <= most[name];
  console.log(`${fits ? "ok  " : "FAIL"} ${name}: ${size.toFixed(1)} kB compressed, of at most ${most[name]}`);
  if (!fits) process.exitCode = 1;
}
