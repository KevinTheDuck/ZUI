// What a page draws with.

import { webgl } from "./webgl.js";
import { webgpu } from "./webgpu.js";

// Done with the `gpu_` functions of `page.zig`: by WebGPU where a GPU is behind it, else by WebGL 2.
// `only` is "webgpu" or "webgl" for that one alone, and done with null when the browser lacks WebGPU.
export async function graphics(canvas, memory, { only, ...how } = {}) {
  const gpu = only === "webgl" ? null : await webgpu(canvas, memory, { ...how, software: only === "webgpu" });
  return gpu ?? (only === "webgpu" ? null : webgl(canvas, memory, how));
}
