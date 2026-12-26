// Stands in for the page where there is none, so that apps run under Node: graphics that draw
// nothing, and a canvas of 640 × 480.

export class Held extends Error {}

// `memory` returns the app's memory; without `graphics` the app is told there are none.
export function page(module, memory, { graphics }) {
  let textures = 0;
  const known = {
    hold() {
      throw new Held();
    },
    gpu_open: () => graphics,
    gpu_programs_work: () => true,
    gpu_texture: () => ++textures,
    gpu_read: () => true,
    gpu_screen: size,
    canvas_size(to) {
      size(to);
      return 1;
    },
  };
  function size(to) {
    new Uint32Array(memory().buffer, to, 2).set([640, 480]);
  }
  const asked = WebAssembly.Module.imports(module).filter((i) => i.module === "zui");
  return Object.fromEntries(asked.map(({ name }) => [name, known[name] ?? (() => 0)]));
}
