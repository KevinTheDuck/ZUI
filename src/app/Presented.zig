//! What a window's last presented frame was drawn with, to go on showing it instead of one that
//! would look the same.

const std = @import("std");
const Color = @import("core").Color;

const Presented = @This();

/// Null when the window may not show the last frame drawn.
with: ?With = null,
/// When it was presented.
at_ns: u64 = 0,

pub const With = struct { size: [2]u32, background: Color };

/// One this old is presented again all the same: only then does the desktop tell that it hid the
/// window, or that the GPU is gone.
const longest_ns = std.time.ns_per_s;

pub fn forget(self: *Presented) void {
    self.with = null;
}

pub fn took(self: *Presented, with: With, now_ns: u64) void {
    self.* = .{ .with = with, .at_ns = now_ns };
}

/// Whether a scene that draws the same would look the same drawn `with` this.
pub fn lasts(self: *const Presented, with: With, now_ns: u64) bool {
    return now_ns -| self.at_ns < longest_ns and std.meta.eql(self.with, with);
}

test "a presented frame lasts while its window stays as it was, for a second at most" {
    const with: With = .{ .size = .{ 40, 30 }, .background = .white };
    var p: Presented = .{};
    try std.testing.expect(!p.lasts(with, 5));
    p.took(with, 5);
    try std.testing.expect(p.lasts(with, 5 + longest_ns - 1));
    try std.testing.expect(!p.lasts(with, 5 + longest_ns));
    try std.testing.expect(!p.lasts(.{ .size = .{ 41, 30 }, .background = .white }, 6));
    try std.testing.expect(!p.lasts(.{ .size = .{ 40, 30 }, .background = .black }, 6));
    p.forget();
    try std.testing.expect(!p.lasts(with, 6));
}
