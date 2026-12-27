//! ZUI's shaders, in the formats the backend takes. `zig build shaders` compiles them.

const std = @import("std");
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

test "Metal has the uniforms before the tables, as SDL numbers them" {
    if (web) return error.SkipZigTest;
    for ([_]Program{ quad, shadow, mono_sprite, poly_sprite, cover, blur }) |p| for ([_][]const u8{ p.vert.msl, p.frag.msl }) |code| {
        // What `main` takes, each like `const device _84& _86 [[buffer(1)]]`.
        const at = std.mem.find(u8, code, "s_main(").?;
        var args = std.mem.splitScalar(u8, code[at..][0..std.mem.findScalar(u8, code[at..], '{').?], ',');
        var uniforms: usize = 0;
        var seen: usize = 0;
        var buffers: usize = 0;
        while (args.next()) |arg| {
            const n = std.mem.find(u8, arg, "[[buffer(") orelse continue;
            const slot = arg[n + "[[buffer(".len] - '0';
            if (std.mem.find(u8, arg, "constant ") != null) uniforms = @max(uniforms, slot + 1);
            seen |= @as(usize, 1) << @intCast(slot);
            buffers += 1;
        }
        try std.testing.expect(uniforms <= 1);
        try std.testing.expectEqual((@as(usize, 1) << @intCast(buffers)) - 1, seen);
    };
}
