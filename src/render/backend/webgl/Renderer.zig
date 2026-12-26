//! Draws scenes on a page's canvas. Nothing is drawn yet.

const std = @import("std");
const Color = @import("core").Color;
const scene_mod = @import("scene");
const Scene = scene_mod.Scene;
const Window = @import("platform").Window;
pub const Device = @import("Device.zig");

const Renderer = @This();
pub const Error = Device.Error;

device: *Device,
owns_device: bool = false,
/// How long the last frame waited for the display.
waited_ns: u64 = 0,

pub fn initHeadless(gpa: std.mem.Allocator, opts: Device.Options) Error!Renderer {
    return .{ .device = try .create(gpa, opts), .owns_device = true };
}

/// A renderer drawing with `device`, which other renderers may share.
pub fn initShared(device: *Device, _: ?Window) Error!Renderer {
    return .{ .device = device };
}

pub fn deinit(self: *Renderer) void {
    if (self.owns_device) self.device.destroy();
}

pub fn atlas(self: *Renderer) scene_mod.Atlas {
    return self.device.atlas();
}

/// Draws a finished scene to the canvas; false when nothing was drawn.
pub fn draw(_: *Renderer, _: *const Scene, _: Color) Error!bool {
    return false;
}

pub fn freeze(_: *Renderer, _: *const Scene, _: [2]u32, _: Color) Error!void {}

pub fn read(_: *Renderer, gpa: std.mem.Allocator, _: *const Scene, size: [2]u32, _: Color) Error![]u8 {
    const pixels = try gpa.alloc(u8, @as(usize, size[0]) * size[1] * 4);
    @memset(pixels, 0);
    return pixels;
}

pub const snapshot = read;
