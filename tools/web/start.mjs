// Starts apps built for the browser as a page would, and has each take some steps:
// node start.mjs <app.wasm>...
import { readFile } from "node:fs/promises";
import { basename } from "node:path";
import { WASI } from "node:wasi";

class Held extends Error {}

async function start(file) {
  const wasi = new WASI({ version: "preview1", args: [basename(file)], returnOnExit: true });
  const { instance } = await WebAssembly.instantiate(await readFile(file), {
    ...wasi.getImportObject(),
    zui: { hold() { throw new Held(); } },
  });
  try {
    throw new Error(`main returned ${wasi.start(instance)}`);
  } catch (e) {
    if (!(e instanceof Held)) throw e;
  }
  for (let i = 0; i < 20; i++) {
    const rest = instance.exports.zui_turn();
    if (rest < -1) throw new Error(`the app ended at step ${i}`);
  }
}

for (const file of process.argv.slice(2)) {
  try {
    await start(file);
  } catch (e) {
    console.error(`${basename(file)}: ${e.stack}`);
    process.exitCode = 1;
  }
}
