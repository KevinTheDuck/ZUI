const c = @import("sdl3");

pub const formats = c.SDL_GPU_SHADERFORMAT_SPIRV | c.SDL_GPU_SHADERFORMAT_MSL | c.SDL_GPU_SHADERFORMAT_DXIL;

pub const Stage = struct {
    spv: []const u8,
    msl: []const u8,
    dxil: []const u8,
    entry: [:0]const u8,
};

pub const Program = struct {
    vert: Stage,
    frag: Stage,
};

pub const quad = program("quad");
pub const shadow = program("shadow");
pub const mono_sprite = program("mono_sprite");
pub const poly_sprite = program("poly_sprite");
pub const cover = program("cover");
pub const blur = program("blur");

fn program(comptime name: []const u8) Program {
    return .{ .vert = stage(name, "vert", "vs_main"), .frag = stage(name, "frag", "ps_main") };
}

fn stage(comptime name: []const u8, comptime ext: []const u8, comptime entry: [:0]const u8) Stage {
    const base = "shaders/bin/" ++ name ++ "." ++ ext;
    return .{
        .spv = @embedFile(base ++ ".spv"),
        .msl = @embedFile(base ++ ".msl"),
        .dxil = @embedFile(base ++ ".dxil"),
        .entry = entry,
    };
}
