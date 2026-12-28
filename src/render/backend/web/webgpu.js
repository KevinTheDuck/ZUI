// Draws ZUI apps with WebGPU: the `gpu_` functions of `page.zig`, as `webgl.js` does with WebGL 2.

const kind = 2;
// `frame.Use`.
const surface_use = 1, depth_use = 2, mono_use = 3;
// `page.Program`: those below draw the scene, over a depth buffer.
const cover = 4, blur = 5;
const table_count = 8;
// What draws share lies in buffers of this many pieces, each as large as WebGPU can point into one.
const pieces = 256, piece = 256;

// Shows a texture stretched, from the part of it `box` says.
const stretching = `
@group(2) @binding(0) var picture: texture_2d<f32>;
@group(2) @binding(1) var blended: sampler;
@group(3) @binding(0) var<uniform> box: vec4f;
struct Out { @builtin(position) at: vec4f, @location(0) uv: vec2f }
@vertex fn vs_main(@builtin(vertex_index) i: u32) -> Out {
  let uv = vec2f(f32((i << 1) & 2), f32(i & 2));
  return Out(vec4f(uv.x * 2 - 1, 1 - uv.y * 2, 0, 1), box.xy + uv * box.zw);
}
@fragment fn ps_main(in: Out) -> @location(0) vec4f { return textureSample(picture, blended, in.uv); }`;

// What `canvas` shows, one number a pixel: the only way to read pixels without a wait.
function seen(canvas) {
  const flat = new OffscreenCanvas(canvas.width, canvas.height).getContext("2d", { willReadFrequently: true });
  flat.drawImage(canvas, 0, 0);
  return new Uint32Array(flat.getImageData(0, 0, canvas.width, canvas.height).data.buffer);
}

// Whether what `device` draws can be seen: a GPU the browser does not draw with itself can leave a
// canvas black. Then the other is not tried, as asking for it can take the browser's own graphics down.
function shows(device) {
  const canvas = new OffscreenCanvas(1, 1);
  const context = canvas.getContext("webgpu");
  if (!context) return false;
  context.configure({ device, format: navigator.gpu.getPreferredCanvasFormat() });
  const encoder = device.createCommandEncoder();
  encoder.beginRenderPass({ colorAttachments: [{ view: context.getCurrentTexture().createView(), loadOp: "clear", storeOp: "store", clearValue: [1, 1, 1, 1] }] }).end();
  device.queue.submit([encoder.finish()]);
  return (seen(canvas)[0] & 0xff) > 127;
}

// Once a device's picture was not seen, no other app of the page tries.
let unseen = false;

// Done with null where the browser has no WebGPU, or, unless `software` is fine, only a slow one.
// `gone` is called when the browser takes the graphics away, `restored` when they are back or what
// was drawn is no longer right. Ends with `signal`.
export async function webgpu(canvas, memory, { gone, restored, software = false, signal } = {}) {
  let adapter, device, lost;
  let worked = false;
  async function find() {
    if (unseen) return null;
    // Browsers draw with this one as a rule.
    adapter = await navigator.gpu?.requestAdapter({ powerPreference: "low-power" }).catch(() => null);
    if (!adapter || (adapter.info.isFallbackAdapter && !software)) return null;
    const { maxTextureDimension2D } = adapter.limits;
    const got = await adapter.requestDevice({ requiredLimits: { maxTextureDimension2D } }).catch(() => null);
    if (!got || shows(got)) return got;
    unseen ||= !worked;
    got.destroy();
    return null;
  }
  async function ask() {
    const got = await find();
    if (!got) return false;
    got.lost.then(async () => {
      lost = true;
      device = null;
      if (signal?.aborted) return;
      gone?.();
      while (!signal?.aborted && !(await ask())) await new Promise((done) => setTimeout(done, 1000));
      if (signal?.aborted) device?.destroy();
      else restored?.();
    });
    got.addEventListener("uncapturederror", ({ error }) => console.error("ZUI: WebGPU:", error.message));
    device = got;
    return (worked = true);
  }
  if (!(await ask())) return null;
  const context = canvas.getContext("webgpu");
  if (!context) return null;
  signal?.addEventListener("abort", () => device?.destroy());

  const format = navigator.gpu.getPreferredCanvasFormat();
  const text = (ptr, len) => new TextDecoder().decode(new Uint8Array(memory().buffer, ptr, len));
  let open = false;
  let textures, free, programs, samplers, tables, table_group, shared, layouts, empty;
  // The frame under way: what it is told so far, what it no longer needs once it is drawn, and how
  // many pieces it shares.
  let encoder, dropped, used;
  // The pass under way, and what is set in it.
  let pass, current;

  const group = (layout, ...resources) => device.createBindGroup({ layout, entries: resources.map((resource, binding) => ({ binding, resource })) });
  const encode = () => (encoder ??= device.createCommandEncoder());
  const view = (id) => (id === 0 ? context.getCurrentTexture().createView() : textures[id].view);

  // The part of `t` a shader reads from, and how.
  function source(t, how) {
    return (t.groups[how] ??= group(layouts.source, t.view, samplers[how]));
  }

  // Has the shaders of the next draw read `bytes`, at most 256.
  function share(at, bytes) {
    const i = Math.floor(used / pieces);
    if (i === shared.length) {
      const buffer = device.createBuffer({ size: pieces * piece, usage: GPUBufferUsage.UNIFORM | GPUBufferUsage.COPY_DST });
      shared.push({ buffer, data: new Uint8Array(pieces * piece), group: group(layouts.shared, { buffer, size: piece }) });
    }
    const offset = (used++ % pieces) * piece;
    shared[i].data.set(bytes, offset);
    pass.setBindGroup(at, shared[i].group, [offset]);
  }

  function reserve(sizes) {
    for (const [i, size] of sizes.entries()) {
      if (size <= (tables[i]?.size ?? 0)) continue;
      tables[i]?.destroy();
      // Never smaller than one entry, which a shader is to find room for.
      tables[i] = device.createBuffer({ size: Math.max(1024, 2 ** Math.ceil(Math.log2(size))), usage: GPUBufferUsage.STORAGE | GPUBufferUsage.COPY_DST });
      table_group = null;
    }
    table_group ??= group(layouts.tables, ...tables.map((buffer) => ({ buffer })));
  }

  function submit() {
    for (let i = 0; i * pieces < used; i++) device.queue.writeBuffer(shared[i].buffer, 0, shared[i].data, 0, Math.min(pieces, used - i * pieces) * piece);
    if (encoder) device.queue.submit([encoder.finish()]);
    end();
  }

  // The frame is drawn, or never will be.
  function end() {
    encoder = null;
    used = 0;
    for (const t of dropped.splice(0)) t.destroy();
  }

  // `blends` over what is there, or replaces it. `depth` says whether it writes to the depth buffer,
  // and is undefined for one without.
  function pipeline(modules, layout, to, { blends = false, depth } = {}) {
    const over = { srcFactor: "one", dstFactor: "one-minus-src-alpha" };
    return device.createRenderPipeline({
      layout,
      vertex: { module: modules[0], entryPoint: "vs_main" },
      fragment: { module: modules[1], entryPoint: "ps_main", targets: [{ format: to, blend: blends ? { color: over, alpha: over } : undefined }] },
      depthStencil: depth === undefined ? undefined : { format: "depth16unorm", depthCompare: "less", depthWriteEnabled: depth },
    });
  }

  function use(wanted) {
    if (current !== wanted) pass.setPipeline(wanted);
    current = wanted;
  }

  // Draws over all of texture `to` with `with_program`, or empties it when that does not work.
  function fill(to, with_program, from, bytes) {
    pass = encode().beginRenderPass({ colorAttachments: [{ view: view(to), loadOp: "clear", storeOp: "store" }] });
    if (with_program) {
      pass.setPipeline(with_program);
      pass.setBindGroup(0, empty);
      pass.setBindGroup(1, empty);
      pass.setBindGroup(2, from ?? empty);
      share(3, bytes);
      pass.draw(3);
    }
    pass.end();
  }

  // The pixels of `t`. A canvas that shows no alpha has the colors as they are, the other the alpha.
  function pixels(t, width, height, alphaMode) {
    const shown = new OffscreenCanvas(width, height);
    const on = shown.getContext("webgpu");
    on.configure({ device, format: t.texture.format, usage: GPUTextureUsage.COPY_DST, alphaMode });
    encode().copyTextureToTexture({ texture: t.texture }, { texture: on.getCurrentTexture() }, [width, height]);
    submit();
    return seen(shown);
  }

  return {
    // Whether the browser has the graphics back, to be asked before running the app.
    present: () => device !== null,
    missing: () => false,

    // The adapter was chosen before the app said which it prefers.
    gpu_open() {
      if (open) {
        console.error("ZUI: the page's graphics are in use by another device");
        return 0;
      }
      if (!device) return 0;
      open = true;
      lost = false;
      context.configure({ device, format, usage: GPUTextureUsage.RENDER_ATTACHMENT | GPUTextureUsage.COPY_DST, alphaMode: "opaque" });
      // Number 0 is the canvas.
      textures = [null];
      [free, programs, tables, shared, dropped] = [[], [], [], [], []];
      [encoder, table_group, used] = [null, null, 0];
      const sampler = (filter, wrap) => device.createSampler({ minFilter: filter, magFilter: filter, addressModeU: wrap, addressModeV: wrap });
      samplers = {
        smooth: sampler("linear", "clamp-to-edge"),
        sharp: sampler("nearest", "clamp-to-edge"),
        // As Chromium blurs what is behind an element.
        mirror: sampler("linear", "mirror-repeat"),
      };
      const layout = (...entries) => device.createBindGroupLayout({ entries: entries.map((e, binding) => ({ binding, visibility: GPUShaderStage.VERTEX | GPUShaderStage.FRAGMENT, ...e })) });
      layouts = {
        tables: layout(...Array(table_count).fill({ buffer: { type: "read-only-storage" } })),
        shared: layout({ buffer: { hasDynamicOffset: true } }),
        source: layout({ texture: {} }, { sampler: {} }),
        empty: layout(),
      };
      empty = group(layouts.empty);
      const joined = (...bindGroupLayouts) => device.createPipelineLayout({ bindGroupLayouts });
      layouts.draw = joined(layouts.tables, layouts.shared);
      layouts.sprites = joined(layouts.tables, layouts.shared, layouts.source);
      layouts.effect = joined(layouts.empty, layouts.empty, layouts.source, layouts.shared);
      layouts.shader = joined(layouts.empty, layouts.empty, layouts.empty, layouts.shared);
      reserve(Array(table_count).fill(1));
      const module = device.createShaderModule({ code: stretching });
      programs.stretch = pipeline([module, module], layouts.effect, format);
      return kind;
    },

    gpu_close() {
      open = false;
      if (lost) return;
      end();
      for (const t of textures) t?.texture.destroy();
      for (const b of [...tables, ...shared.map((s) => s.buffer)]) b.destroy();
    },

    gpu_lost: () => lost,

    gpu_software: () => adapter.info.isFallbackAdapter,

    gpu_program(id, vert, vert_len, frag, frag_len) {
      const theirs = id > blur;
      if (theirs) device.pushErrorScope("validation");
      const modules = [text(vert, vert_len), text(frag, frag_len)].map((code) => device.createShaderModule({ code }));
      if (id < cover) programs[id] = pipeline(modules, id < 2 ? layouts.draw : layouts.sprites, format, { blends: true, depth: false });
      else if (id === cover) programs[id] = [false, true].map((depth) => pipeline(modules, layouts.draw, format, { depth }));
      else if (id === blur) programs[id] = pipeline(modules, layouts.effect, format);
      else {
        const made = (programs[id] = pipeline(modules, layouts.shader, "rgba8unorm"));
        // One of an app's own that does not work leaves its surface empty: whether it does is known
        // later here.
        device.popErrorScope().then((error) => {
          if (!error || programs[id] !== made) return;
          console.error("ZUI: a shader does not work:", error.message);
          programs[id] = null;
          restored?.();
        }, () => {});
      }
    },

    gpu_programs_work: () => true,

    gpu_texture(use, width, height) {
      if (Math.max(width, height) > device.limits.maxTextureDimension2D) return 0;
      const drawn = GPUTextureUsage.RENDER_ATTACHMENT;
      const read = GPUTextureUsage.TEXTURE_BINDING | GPUTextureUsage.COPY_DST;
      const texture = device.createTexture({
        size: [width, height],
        format: use === depth_use ? "depth16unorm" : use === mono_use ? "r8unorm" : use === 0 ? format : "rgba8unorm",
        usage: use === depth_use ? drawn : use <= surface_use ? drawn | read | GPUTextureUsage.COPY_SRC : read,
      });
      const id = free.pop() ?? textures.length;
      textures[id] = { texture, view: texture.createView(), groups: {} };
      return id;
    },

    gpu_release(id) {
      const { texture } = textures[id];
      if (encoder) dropped.push(texture);
      else texture.destroy();
      textures[id] = null;
      free.push(id);
    },

    gpu_write(id, x, y, width, height, from) {
      const { texture } = textures[id];
      const bytesPerRow = width * (texture.format === "r8unorm" ? 1 : 4);
      device.queue.writeTexture({ texture, origin: [x, y] }, memory().buffer, { offset: from, bytesPerRow }, [width, height]);
    },

    gpu_tables(list) {
      const at = new Uint32Array(memory().buffer, list, table_count * 2);
      reserve(tables.map((_, i) => at[i * 2 + 1]));
      for (let i = 0; i < table_count; i++) if (at[i * 2 + 1] > 0) device.queue.writeBuffer(tables[i], 0, memory().buffer, at[i * 2], at[i * 2 + 1]);
    },

    gpu_screen(size) {
      new Uint32Array(memory().buffer, size, 2).set([canvas.width, canvas.height]);
    },

    gpu_pass(on, depth_id, clear, keeps_depth) {
      const loadOp = clear === 0 ? "load" : "clear";
      pass = encode().beginRenderPass({
        colorAttachments: [{ view: view(on), loadOp, storeOp: "store", clearValue: clear === 0 ? undefined : [...new Float32Array(memory().buffer, clear, 4)] }],
        depthStencilAttachment: depth_id === 0 ? undefined : { view: view(depth_id), depthLoadOp: loadOp, depthClearValue: 1, depthStoreOp: keeps_depth ? "store" : "discard" },
      });
      pass.setBindGroup(0, table_group);
      current = null;
    },

    gpu_end: () => pass.end(),

    gpu_draw(program, from, vertices, count, writes, sprites, sharp) {
      use(program === cover ? programs[cover][writes] : programs[program]);
      if (sprites !== 0) pass.setBindGroup(2, source(textures[sprites], sharp ? "sharp" : "smooth"));
      share(1, new Uint8Array(memory().buffer, from, 32));
      pass.draw(vertices, count);
    },

    gpu_blit(from, x, y, width, height, to, to_width, to_height) {
      const t = textures[from];
      if (width === to_width && height === to_height) {
        const texture = to === 0 ? context.getCurrentTexture() : textures[to].texture;
        return encode().copyTextureToTexture({ texture: t.texture, origin: [x, y] }, { texture }, [width, height]);
      }
      const [w, h] = [t.texture.width, t.texture.height];
      fill(to, programs.stretch, source(t, "smooth"), new Uint8Array(new Float32Array([x / w, y / h, width / w, height / h]).buffer));
    },

    gpu_fill(program, from, to, box, len) {
      fill(to, programs[program], from === 0 ? null : source(textures[from], "mirror"), new Uint8Array(memory().buffer, box, len));
    },

    gpu_submit: submit,

    // Drops what the frame was to draw.
    gpu_cancel: () => end(),

    gpu_read(from, width, height, to) {
      const [colors, alphas] = ["opaque", "premultiplied"].map((mode) => pixels(textures[from], width, height, mode));
      const out = new Uint32Array(memory().buffer, to, width * height);
      for (let i = 0; i < out.length; i++) out[i] = (colors[i] & 0xffffff) | (alphas[i] & 0xff000000);
      return !lost;
    },
  };
}
