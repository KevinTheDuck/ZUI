// Draws ZUI apps with WebGL 2: the `gpu_` functions of `page.zig`. Rows of textures run from the
// top, as everywhere in ZUI; only the canvas counts from the bottom.

const kind = 1;
const table_width = 2048;
const tests = 0;
// `frame.Use`.
const depth_use = 2, mono_use = 3;
const cover = 4;

// `memory` returns the app's memory; `gone` is called when the browser takes the graphics away, and
// `restored` when they are back.
export function webgl(canvas, memory, { gone, restored } = {}) {
  let gl;
  let open = false;
  let lost = false;
  let textures, free, programs, unchecked, samplers, buffers, tables, table_rows;
  // The pass under way, and what is set on the GPU.
  let flip, has_depth, keeps_depth, current, blends, depth_tests, depth_writes;
  const globals = new Float32Array(8);

  canvas.addEventListener("webglcontextlost", (e) => {
    // Else it never comes back.
    e.preventDefault();
    lost = true;
    gone?.();
  });
  canvas.addEventListener("webglcontextrestored", () => restored?.());

  const text = (ptr, len) => new TextDecoder().decode(new Uint8Array(memory().buffer, ptr, len));

  // What was made before the graphics were lost is gone with them.
  function drop(t) {
    if (lost) return;
    gl.deleteTexture(t.texture ?? null);
    gl.deleteRenderbuffer(t.renderbuffer ?? null);
    gl.deleteFramebuffer(t.framebuffer ?? null);
  }

  function sampler(filter, wrap) {
    const s = gl.createSampler();
    gl.samplerParameteri(s, gl.TEXTURE_MIN_FILTER, filter);
    gl.samplerParameteri(s, gl.TEXTURE_MAG_FILTER, filter);
    gl.samplerParameteri(s, gl.TEXTURE_WRAP_S, wrap);
    gl.samplerParameteri(s, gl.TEXTURE_WRAP_T, wrap);
    return s;
  }

  function blend(on) {
    if (blends === on) return;
    blends = on;
    on ? gl.enable(gl.BLEND) : gl.disable(gl.BLEND);
  }

  function depth(on, writes) {
    if (depth_tests !== on) on ? gl.enable(gl.DEPTH_TEST) : gl.disable(gl.DEPTH_TEST);
    if (depth_writes !== writes) gl.depthMask(writes);
    depth_tests = on;
    depth_writes = writes;
  }

  function use(program) {
    if (current === program) return;
    current = program;
    gl.useProgram(program);
  }

  function framebuffer(id) {
    if (id === 0) return null;
    const t = textures[id];
    if (!t.framebuffer) {
      t.framebuffer = gl.createFramebuffer();
      gl.bindFramebuffer(gl.FRAMEBUFFER, t.framebuffer);
      gl.framebufferTexture2D(gl.FRAMEBUFFER, gl.COLOR_ATTACHMENT0, gl.TEXTURE_2D, t.texture, 0);
    }
    return t.framebuffer;
  }

  // Draws on texture `id` from here on, or on the canvas for 0.
  function target(id, depth_id) {
    gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer(id));
    const t = id === 0 ? canvas : textures[id];
    if (id !== 0 && t.depth !== depth_id) {
      t.depth = depth_id;
      gl.framebufferRenderbuffer(gl.FRAMEBUFFER, gl.DEPTH_ATTACHMENT, gl.RENDERBUFFER, depth_id === 0 ? null : textures[depth_id].renderbuffer);
    }
    gl.viewport(0, 0, t.width, t.height);
  }

  function bind(unit, texture, s) {
    gl.activeTexture(gl.TEXTURE0 + unit);
    gl.bindTexture(gl.TEXTURE_2D, texture);
    if (s) gl.bindSampler(unit, s);
  }

  function reserve(rows) {
    if (rows <= table_rows) return;
    table_rows = Math.max(16, 2 ** Math.ceil(Math.log2(rows)));
    gl.deleteTexture(tables);
    tables = gl.createTexture();
    bind(0, tables);
    gl.texStorage2D(gl.TEXTURE_2D, 1, gl.RGBA32UI, table_width, table_rows);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MIN_FILTER, gl.NEAREST);
    gl.texParameteri(gl.TEXTURE_2D, gl.TEXTURE_MAG_FILTER, gl.NEAREST);
  }

  return {
    // Whether the browser has the graphics back, to be asked before running the app.
    present: () => !gl?.isContextLost(),
    // Whether the browser has none, once the app asked.
    missing: () => gl === null,

    gpu_open(power) {
      if (open) {
        console.error("ZUI: the page's graphics are in use by another device");
        return 0;
      }
      gl ??= canvas.getContext("webgl2", {
        alpha: false,
        antialias: false,
        powerPreference: ["default", "low-power", "high-performance"][power],
      });
      if (!gl || gl.isContextLost()) return 0;
      open = true;
      lost = false;
      // Number 0 is the canvas.
      textures = [null];
      free = [];
      programs = [];
      unchecked = [];
      table_rows = 0;
      tables = null;
      current = blends = depth_tests = depth_writes = undefined;
      samplers = {
        smooth: sampler(gl.LINEAR, gl.CLAMP_TO_EDGE),
        sharp: sampler(gl.NEAREST, gl.CLAMP_TO_EDGE),
        // As Chromium blurs what is behind an element.
        mirror: sampler(gl.LINEAR, gl.MIRRORED_REPEAT),
      };
      // What a pass's shaders share, where the tables start, and an effect's own.
      buffers = [32, 32, 256].map((size, i) => {
        const b = gl.createBuffer();
        gl.bindBufferBase(gl.UNIFORM_BUFFER, i, b);
        gl.bufferData(gl.UNIFORM_BUFFER, size, gl.DYNAMIC_DRAW);
        return b;
      });
      gl.pixelStorei(gl.UNPACK_ALIGNMENT, 1);
      gl.blendFunc(gl.ONE, gl.ONE_MINUS_SRC_ALPHA);
      gl.depthFunc(gl.LESS);
      reserve(1);
      return kind;
    },

    gpu_close() {
      open = false;
      if (lost) return;
      for (const t of textures) if (t) drop(t);
      gl.deleteTexture(tables);
      for (const p of programs) gl.deleteProgram(p);
      for (const s of Object.values(samplers)) gl.deleteSampler(s);
      for (const b of buffers) gl.deleteBuffer(b);
    },

    gpu_lost: () => lost || gl.isContextLost(),

    gpu_software() {
      const info = gl.getExtension("WEBGL_debug_renderer_info");
      return /swiftshader|llvmpipe|basic render|software/i.test(gl.getParameter(info ? info.UNMASKED_RENDERER_WEBGL : gl.RENDERER));
    },

    gpu_program(id, vert, vert_len, frag, frag_len) {
      const p = gl.createProgram();
      const shaders = [[gl.VERTEX_SHADER, text(vert, vert_len)], [gl.FRAGMENT_SHADER, text(frag, frag_len)]].map(([kind, source]) => {
        const s = gl.createShader(kind);
        gl.shaderSource(s, source);
        gl.compileShader(s);
        gl.attachShader(p, s);
        return s;
      });
      gl.linkProgram(p);
      programs[id] = p;
      unchecked.push([p, shaders]);
    },

    gpu_programs_work() {
      let work = true;
      for (const [p, shaders] of unchecked.splice(0)) {
        const linked = gl.getProgramParameter(p, gl.LINK_STATUS);
        if (!linked) {
          console.error("ZUI: a shader does not work:", gl.getProgramInfoLog(p), ...shaders.map((s) => gl.getShaderInfoLog(s)));
          work = false;
        }
        for (const s of shaders) gl.deleteShader(s);
        if (!linked) continue;
        use(p);
        for (let i = 0; i < gl.getProgramParameter(p, gl.ACTIVE_UNIFORM_BLOCKS); i++) {
          const at = ["Globals", "Tables"].indexOf(gl.getActiveUniformBlockName(p, i));
          gl.uniformBlockBinding(p, i, at < 0 ? 2 : at);
        }
        for (let i = 0; i < gl.getProgramParameter(p, gl.ACTIVE_UNIFORMS); i++) {
          const u = gl.getActiveUniform(p, i);
          if (u.type === gl.UNSIGNED_INT_SAMPLER_2D) gl.uniform1i(gl.getUniformLocation(p, u.name), 0);
          if (u.type === gl.SAMPLER_2D) gl.uniform1i(gl.getUniformLocation(p, u.name), 1);
        }
      }
      return work;
    },

    gpu_texture(kind, width, height) {
      if (Math.max(width, height) > gl.getParameter(gl.MAX_TEXTURE_SIZE)) return 0;
      const t = { width, height, mono: kind === mono_use, depth: 0 };
      if (kind === depth_use) {
        t.renderbuffer = gl.createRenderbuffer();
        gl.bindRenderbuffer(gl.RENDERBUFFER, t.renderbuffer);
        gl.renderbufferStorage(gl.RENDERBUFFER, gl.DEPTH_COMPONENT16, width, height);
      } else {
        t.texture = gl.createTexture();
        bind(1, t.texture);
        gl.texStorage2D(gl.TEXTURE_2D, 1, t.mono ? gl.R8 : gl.RGBA8, width, height);
      }
      const id = free.pop() ?? textures.length;
      textures[id] = t;
      return id;
    },

    gpu_release(id) {
      const t = textures[id];
      drop(t);
      // Its number may be given again, to a depth buffer some texture still has.
      if (t.renderbuffer) for (const o of textures) if (o?.depth === id) o.depth = -1;
      textures[id] = null;
      free.push(id);
    },

    gpu_write(id, x, y, width, height, pixels) {
      const t = textures[id];
      bind(1, t.texture);
      const from = new Uint8Array(memory().buffer, pixels, width * height * (t.mono ? 1 : 4));
      gl.texSubImage2D(gl.TEXTURE_2D, 0, x, y, width, height, t.mono ? gl.RED : gl.RGBA, gl.UNSIGNED_BYTE, from);
    },

    // Each table starts on a row of its own, so that none is copied together first.
    gpu_tables(list) {
      const count = 8;
      const at = new Uint32Array(memory().buffer, list, count * 2);
      const starts = new Uint32Array(count);
      let rows = 0;
      for (let i = 0; i < count; i++) {
        starts[i] = rows * table_width;
        rows += Math.ceil(at[i * 2 + 1] / 16 / table_width);
      }
      reserve(rows);
      bind(0, tables);
      const put = (row, width, height, ptr) =>
        gl.texSubImage2D(gl.TEXTURE_2D, 0, 0, row, width, height, gl.RGBA_INTEGER, gl.UNSIGNED_INT, new Uint32Array(memory().buffer, ptr, width * height * 4));
      for (let i = 0; i < count; i++) {
        const texels = at[i * 2 + 1] / 16;
        const whole = Math.floor(texels / table_width);
        const row = starts[i] / table_width;
        if (whole > 0) put(row, table_width, whole, at[i * 2]);
        const rest = texels % table_width;
        if (rest > 0) put(row + whole, rest, 1, at[i * 2] + whole * table_width * 16);
      }
      gl.bindBuffer(gl.UNIFORM_BUFFER, buffers[1]);
      gl.bufferSubData(gl.UNIFORM_BUFFER, 0, starts);
    },

    gpu_screen(size) {
      new Uint32Array(memory().buffer, size, 2).set([canvas.width, canvas.height]);
    },

    gpu_pass(on, depth_id, clear, keeps) {
      target(on, depth_id);
      flip = on === 0 ? -1 : 1;
      has_depth = depth_id !== 0;
      keeps_depth = keeps;
      if (clear === 0) return;
      depth(has_depth, true);
      gl.clearColor(...new Float32Array(memory().buffer, clear, 4));
      gl.clear(gl.COLOR_BUFFER_BIT | (has_depth ? gl.DEPTH_BUFFER_BIT : 0));
    },

    gpu_end() {
      if (!has_depth || keeps_depth) return;
      gl.invalidateFramebuffer(gl.FRAMEBUFFER, [flip < 0 ? gl.DEPTH : gl.DEPTH_ATTACHMENT]);
    },

    gpu_draw(program, from, vertices, count, treats, sprites, sharp) {
      use(programs[program]);
      blend(program !== cover);
      depth(has_depth, treats !== tests);
      if (sprites !== 0) bind(1, textures[sprites].texture, sharp ? samplers.sharp : samplers.smooth);
      globals.set(new Float32Array(memory().buffer, from, 8));
      globals[7] = flip;
      gl.bindBuffer(gl.UNIFORM_BUFFER, buffers[0]);
      gl.bufferSubData(gl.UNIFORM_BUFFER, 0, globals);
      gl.drawArraysInstanced(gl.TRIANGLES, 0, vertices, count);
    },

    gpu_blit(from, x, y, width, height, to, to_width, to_height) {
      const source = framebuffer(from);
      const into = framebuffer(to);
      gl.bindFramebuffer(gl.READ_FRAMEBUFFER, source);
      gl.bindFramebuffer(gl.DRAW_FRAMEBUFFER, into);
      const same = width === to_width && height === to_height;
      const [top, bottom] = to === 0 ? [to_height, 0] : [0, to_height];
      gl.blitFramebuffer(x, y, x + width, y + height, 0, top, to_width, bottom, gl.COLOR_BUFFER_BIT, same ? gl.NEAREST : gl.LINEAR);
    },

    gpu_fill(program, from, to, box, len) {
      target(to, 0);
      use(programs[program]);
      blend(false);
      depth(false, false);
      if (from !== 0) bind(1, textures[from].texture, samplers.mirror);
      gl.bindBuffer(gl.UNIFORM_BUFFER, buffers[2]);
      gl.bufferSubData(gl.UNIFORM_BUFFER, 0, new Uint8Array(memory().buffer, box, len));
      gl.drawArrays(gl.TRIANGLES, 0, 3);
    },

    // What was drawn is with the browser already.
    gpu_submit() {},
    gpu_cancel() {},

    gpu_read(from, width, height, pixels) {
      gl.bindFramebuffer(gl.FRAMEBUFFER, framebuffer(from));
      gl.readPixels(0, 0, width, height, gl.RGBA, gl.UNSIGNED_BYTE, new Uint8Array(memory().buffer, pixels, width * height * 4));
      const error = gl.getError();
      if (error !== gl.NO_ERROR) console.error(`ZUI: WebGL error 0x${error.toString(16)}`);
      return error === gl.NO_ERROR;
    },
  };
}
