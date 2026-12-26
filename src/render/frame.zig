//! What the backends are told of a frame.

const std = @import("std");
const Scene = @import("scene").Scene;

/// What a pass's shaders share.
pub const Globals = extern struct {
    viewport: [2]f32,
    scale: f32,
    first_instance: u32 = 0,
    origin: [2]f32 = .{ 0, 0 },
    hidden: f32,
    _pad: f32 = 0,
};

/// The scene's arrays, which the shaders read.
pub const Table = enum { shadows, quads, mono_sprites, poly_sprites, transforms, clips, stops, covers };
pub const table_count = @typeInfo(Table).@"enum".field_names.len;

pub fn tables(scene: *const Scene) [table_count][]const u8 {
    var data: [table_count][]const u8 = undefined;
    inline for (@typeInfo(Table).@"enum".field_names, &data) |name, *bytes| {
        const from = if (comptime std.mem.eql(u8, name, "covers")) "cover_parts" else name;
        bytes.* = std.mem.sliceAsBytes(@field(scene, from).items);
    }
    return data;
}

/// The `cbuffer` of an app's shader.
pub const ShaderBox = extern struct { size: [2]f32, time: f32, scale: f32, params: [@import("scene").Shader.max_params]f32 };

pub const Use = enum {
    /// Drawn into and sampled.
    target,
    /// As `target`, always RGBA: what an app's own drawing goes to.
    surface,
    depth,
    /// Atlas pages, one byte a pixel and four.
    mono,
    poly,
};

/// How a texture is read: blended between pixels up to its edges, or each a sharp square.
pub const Sampling = enum { smooth, sharp };
