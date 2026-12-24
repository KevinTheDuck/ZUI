//! Textures the app fills itself, drawn in a scene as images are.

/// Pixels the app writes: a video's frame, an emulator's screen, a picture being painted. After
/// changing them raise `version` and draw the window again.
pub const Pixels = struct {
    width: u32 = 0,
    height: u32 = 0,
    /// `width * height * 4` bytes, row by row: RGBA, colors multiplied by their alpha.
    rgba: []const u8 = &.{},
    version: u64 = 0,
};

/// What an app draws on with the GPU: SDL's own handles, to cast to `*SDL_GPUDevice`,
/// `*SDL_GPUCommandBuffer` and `*SDL_GPUTexture` (`zui.render.sdl` has them). The texture is a
/// color target in `SDL_GPU_TEXTUREFORMAT_R8G8B8A8_UNORM`, colors multiplied by their alpha, and
/// keeps what was last drawn on it. End every pass begun on `commands`, and do not submit it.
pub const Gpu = struct {
    device: *anyopaque,
    commands: *anyopaque,
    texture: *anyopaque,
    /// In device pixels.
    width: u32,
    height: u32,
    scale: f32,
    now_ms: i64,
};

/// A shader that colors a box, compiled for every GPU from one HLSL file, whose entry is
///
///   cbuffer Box : register(b0, space3) {
///       float2 size;     // in device pixels
///       float time;      // in seconds
///       float scale;     // device pixels in a logical one
///       float4 params[4]; // the app's own
///   };
///   float4 ps_main(float4 position : SV_Position, float2 uv : TEXCOORD0) : SV_Target0
///
/// `uv` is 0 to 1 from the top left; the color is multiplied by its alpha. Compile it with
///
///   glslc -x hlsl -O -fshader-stage=frag -fentry-point=ps_main waves.hlsl -o waves.spv
///   spirv-cross --msl --msl-version 20100 waves.spv --output waves.msl
///   dxc -T ps_6_0 -E ps_main waves.hlsl -Fo waves.dxil
pub const Shader = struct {
    /// For Vulkan, Metal and Direct3D, as `@embedFile("waves.spv")`; one may be left out where
    /// the app does not run.
    spv: []const u8 = "",
    msl: []const u8 = "",
    dxil: []const u8 = "",

    /// How many numbers an app may give one.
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
