//! A system whose screen readers are not told of the app yet.

const std = @import("std");
const input = @import("input");
const Tree = @import("../Tree.zig");
const Place = @import("../Readers.zig").Place;
const Source = @import("../Readers.zig").Source;

const None = @This();

pub const Window = struct { tree: Tree, next: Tree, place: Place = .{}, active: bool = false, fresh: bool = true };
pub const Request = struct { window: u32, node: u64, what: input.Act };

pub fn open(_: std.mem.Allocator, _: []const u8, _: Source) error{OutOfMemory}!None {
    return .{};
}
pub fn deinit(_: *None) void {}
pub fn opened(_: *None, _: u32, _: ?*anyopaque) error{OutOfMemory}!void {}
pub fn on(_: *const None) bool {
    return false;
}
pub fn window(_: *None, _: u32) error{OutOfMemory}!*Window {
    unreachable;
}
pub fn changed(_: *None, _: *Window, _: Place, _: bool) error{OutOfMemory}!void {}
pub fn closed(_: *None, _: u32) void {}
pub fn take(_: *None) ?Request {
    return null;
}
pub fn done(_: *None, _: Request) void {}
pub fn serve(_: *None) void {}
