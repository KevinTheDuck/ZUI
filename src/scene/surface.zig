//! Textures provided by the app.

/// A pixel buffer written by the app. After changing it, increment `version` and render the view
/// again.
pub const Pixels = struct {
    width: u32 = 0,
    height: u32 = 0,
    /// Pixels in row order, `width * height * 4` bytes, in RGBA with premultiplied alpha.
    rgba: []const u8 = &.{},
    version: u64 = 0,
};

/// The GPU resources passed to a draw function. In a browser, draw functions are not called.
/// They are SDL handles to cast to `*SDL_GPUDevice`,
/// `*SDL_GPUCommandBuffer` and `*SDL_GPUTexture`, which are declared in `zui.render.sdl`. The
/// texture is a color target with the format `SDL_GPU_TEXTUREFORMAT_R8G8B8A8_UNORM` and
/// premultiplied alpha. Its content is preserved between draws. End every render pass started on
/// `commands`. Do not submit the command buffer.
pub const Gpu = struct {
    device: *anyopaque,
    commands: *anyopaque,
    texture: *anyopaque,
    /// In device pixels.
    width: u32,
    height: u32,
    scale: f32,
    now_ms: i64,
    /// The number of times the GPU was lost and started again. When it changes, objects created on
    /// the previous device no longer exist: create them again without releasing the old ones.
    restarts: u32 = 0,
};

/// A fragment shader. All formats are compiled from one HLSL file with this interface:
///
///   cbuffer Box : register(b0, space3) {
///       float2 size;     // in device pixels
///       float time;      // in seconds
///       float scale;     // device pixels in a logical one
///       float4 params[4]; // the app's own
///   };
///   float4 ps_main(float4 position : SV_Position, float2 uv : TEXCOORD0) : SV_Target0
///
/// `uv` ranges from 0 to 1, starting at the top left. The returned color must have premultiplied
/// alpha. Compile the shader with:
///
///   glslc -x hlsl -O -fshader-stage=frag -fentry-point=ps_main waves.hlsl -o waves.spv
///   spirv-cross --msl --msl-version 20100 waves.spv --output waves.msl
///   dxc -T ps_6_0 -E ps_main waves.hlsl -Fo waves.dxil
///   spirv-cross --version 300 --es --rename-interface-variable in 0 v0 waves.spv --output waves.glsl
///   naga --keep-coordinate-space waves.spv waves.wgsl
pub const Shader = struct {
    /// The SPIR-V, MSL and DXIL code, for Vulkan, Metal and Direct3D, and the GLSL and WGSL code, for
    /// WebGL 2 and WebGPU in the browser, which has one of them, such as
    /// `@embedFile("waves.spv")`. A format can be omitted if the app does not run on that platform.
    spv: []const u8 = "",
    msl: []const u8 = "",
    dxil: []const u8 = "",
    glsl: []const u8 = "",
    wgsl: []const u8 = "",

    /// The maximum number of parameters.
    pub const max_params = 16;
};

pub const Surface = struct {
    /// What its texture is kept under between frames.
    id: u64,
    size: [2]u32,
    source: union(enum) {
        pixels: Pixels,
        draw: struct { ctx: *anyopaque, f: *const fn (ctx: *anyopaque, gpu: *Gpu) void, now_ms: i64 },
        shader: struct { shader: *const Shader, params: [Shader.max_params]f32, now_ms: i64 },
    },
    /// Blended between pixels when stretched, or each one a sharp square.
    smooth: bool = true,
};

/// The largest a surface is on a side, which every GPU SDL supports takes.
pub const max_size = 4096;
