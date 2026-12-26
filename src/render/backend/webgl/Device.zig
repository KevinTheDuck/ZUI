//! The canvas's graphics, for a page. Nothing is drawn yet.

const std = @import("std");
const Atlas = @import("scene").Atlas;
const options = @import("../../options.zig");

const Device = @This();
pub const Gpu = options.Gpu;
pub const Options = options.Options;
pub const Error = options.Error;

gpa: std.mem.Allocator,
/// How many devices the app lost before this one.
restarts: u32 = 0,

pub fn create(gpa: std.mem.Allocator, _: Options) Error!*Device {
    const self = try gpa.create(Device);
    self.* = .{ .gpa = gpa };
    return self;
}

pub fn destroy(self: *Device) void {
    self.gpa.destroy(self);
}

pub fn isSoftware(_: *const Device) bool {
    return false;
}

/// Keeps no pixels: every tile is empty.
pub fn atlas(self: *Device) Atlas {
    return .{ .ptr = self, .vtable = &.{ .get = get, .insert = insert } };
}

fn get(_: *anyopaque, key: Atlas.Key) ?Atlas.Tile {
    return .{ .kind = key.kind, .texture = 0, .uv = @splat(0), .size = .{ 0, 0 }, .origin = .{ 0, 0 } };
}

fn insert(ctx: *anyopaque, key: Atlas.Key, _: Atlas.Bitmap) Atlas.Error!Atlas.Tile {
    return get(ctx, key).?;
}
