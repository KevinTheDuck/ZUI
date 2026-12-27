//! ZUI's shaders, in the formats the backend takes. `zig build shaders` compiles them.

const Shader = @import("scene").Shader;
const web = @import("builtin").cpu.arch.isWasm();

pub const Program = struct { vert: Shader, frag: Shader };

pub const quad = program("quad");
pub const shadow = program("shadow");
pub const mono_sprite = program("mono_sprite");
pub const poly_sprite = program("poly_sprite");
pub const cover = program("cover");
pub const blur = program("blur");

fn program(comptime name: []const u8) Program {
    return .{ .vert = stage(name ++ ".vert"), .frag = stage(name ++ ".frag") };
}

fn stage(comptime name: []const u8) Shader {
    const base = "shaders/bin/" ++ name;
    if (web) return .{ .glsl = @embedFile(base ++ ".glsl"), .wgsl = @embedFile(base ++ ".wgsl") };
    return .{ .spv = @embedFile(base ++ ".spv"), .msl = @embedFile(base ++ ".msl"), .dxil = @embedFile(base ++ ".dxil") };
}
