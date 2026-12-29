// Starts each example in `examples.zig`, and those of the components, as a page would, and has it take some steps:
// node start.mjs <examples.wasm>
import { readFile } from "node:fs/promises";
import { fileURLToPath } from "node:url";
import { WASI } from "node:wasi";
import { Held, page } from "./stub.mjs";

const module = await WebAssembly.compile(await readFile(process.argv[2]));

async function start(name) {
  const wasi = new WASI({ version: "preview1", args: ["examples", name], returnOnExit: true });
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

async function listed(file) {
  const text = await readFile(fileURLToPath(new URL(file, import.meta.url)), "utf8");
  const names = [...text.matchAll(/^ {4}\.(\w+) = @import/gm)].map(([, name]) => name);
  if (names.length === 0) throw new Error(`no examples in ${file}`);
  return names;
}
const names = (await listed("examples.zig")).filter((name) => name !== "components");
names.push(...(await listed("../../site/examples/components.zig")).map((name) => `kit-${name}`));
for (const name of names) {
  try {
    await start(name);
  } catch (e) {
    console.error(`${name}: ${e.stack}`);
    process.exitCode = 1;
  }
}
