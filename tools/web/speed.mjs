// How long the examples take to draw a frame under Node, without what the GPU and the browser add:
// node speed.mjs [--free] <examples.wasm>
//
// Fails past limits several times what a laptop takes, so that only a real loss of speed does. With
// `--free` it only measures.
import { readFile } from "node:fs/promises";
import { WASI } from "node:wasi";
import { Held, page } from "./stub.mjs";

const free = process.argv.includes("--free");
const module = await WebAssembly.compile(await readFile(process.argv.at(-1)));
const frames = 400, warm = 100;
// The most a frame may take, in milliseconds, and what is done before each.
const examples = {
  // Scrolls through ten thousand rows.
  lists: [3, (app, i) => app.zui_wheel(200, 200, 0, i % 200 < 100 ? -40 : 40, true, 0)],
  // Lays all out anew.
  styles: [3, (app, i, size) => ((size[0] = 640 - (i % 50) * 4), app.zui_event(1))],
  // Moves the focus.
  forms: [3, (app) => app.zui_key(true, 0x09, 0, false, false)],
};

for (const [name, [most, act]] of Object.entries(examples)) {
  let app;
  const zui = page(module, () => app.memory, { graphics: true });
  let draws = 0;
  const size = [640, 480];
  const put = (to) => new Uint32Array(app.memory.buffer, to, 2).set(size);
  zui.canvas_size = (to) => (put(to), 1);
  zui.gpu_screen = put;
  zui.gpu_pass = () => void draws++;
  zui.is_seen = zui.has_focus = () => 1;
  const wasi = new WASI({ version: "preview1", args: ["examples", name], returnOnExit: true });
  const instance = await WebAssembly.instantiate(module, { ...wasi.getImportObject(), zui });
  app = instance.exports;
  try {
    throw new Error(`main returned ${wasi.start(instance)}`);
  } catch (e) {
    if (!(e instanceof Held)) throw e;
  }
  const took = [];
  for (let i = 0; i < frames; i++) {
    act(app, i, size);
    const before = draws;
    const start = performance.now();
    app.zui_turn();
    if (i >= warm && draws > before) took.push(performance.now() - start);
  }
  took.sort((a, b) => a - b);
  const middle = took[took.length >> 1];
  const fits = took.length > 0 && (free || middle <= most);
  console.log(`${fits ? "ok  " : "FAIL"} ${name}: ${middle?.toFixed(2)} ms a frame, of at most ${most}; one in a hundred of ${took.length} took ${took[Math.floor(took.length * 0.99)]?.toFixed(2)}`);
  if (!fits) process.exitCode = 1;
}
