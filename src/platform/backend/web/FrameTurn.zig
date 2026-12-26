//! When a window may draw again: the page calls when it is time, so always.

const Window = @import("Window.zig");

const FrameTurn = @This();

pub fn init(_: Window) FrameTurn {
    return .{};
}
pub fn deinit(_: *FrameTurn) void {}
pub fn ready(_: *FrameTurn) bool {
    return true;
}
pub fn take(_: *FrameTurn) void {}
pub fn forget(_: *FrameTurn) void {}
