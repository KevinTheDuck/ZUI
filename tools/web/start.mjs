// Starts apps built for the browser as a page would, and has each take some steps:
// node start.mjs <app.wasm>...
import { readFile } from "node:fs/promises";
import { basename } from "node:path";
import { WASI } from "node:wasi";
import { Held, page } from "./stub.mjs";

async function start(file) {
  const wasi = new WASI({ version: "preview1", args: [basename(file)], returnOnExit: true });
  const module = await WebAssembly.compile(await readFile(file));
  let instance;
  const zui = page(module, () => instance.exports.memory, { graphics: true });
  instance = await WebAssembly.instantiate(module, { ...wasi.getImportObject(), zui });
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
