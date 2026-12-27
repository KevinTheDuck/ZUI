//! What a window's last presented frame was drawn with, to go on showing it instead of one that
//! would look the same.

const std = @import("std");
const core = @import("core");
const Color = core.Color;
const Event = core.event.Event;

const Presented = @This();

/// Null when the window may not show the last frame drawn.
with: ?With = null,
/// When it was presented.
at_ns: u64 = 0,

pub const With = struct { size: [2]u32, background: Color };

/// One this old is presented again though nothing changed: only then does the desktop tell that it
/// hid the window, or that the GPU is gone.
const longest_ns = std.time.ns_per_s;

pub fn forget(self: *Presented) void {
    self.with = null;
}

/// Forgets after an event with which the system may have let go of what the window showed.
pub fn saw(self: *Presented, e: Event) void {
    switch (e) {
        .exposed, .restored, .minimized, .occluded, .resized, .scale_changed => self.forget(),
        else => {},
    }
}

pub fn took(self: *Presented, with: With, now_ns: u64) void {
    self.* = .{ .with = with, .at_ns = now_ns };
}

/// Whether the window shows a frame drawn `with` this.
pub fn matches(self: *const Presented, with: With) bool {
    return std.meta.eql(self.with, with);
}

pub fn recent(self: *const Presented, now_ns: u64) bool {
    return now_ns -| self.at_ns < longest_ns;
}

test "a presented frame is the window's until something else shows, and recent for a second" {
    const with: With = .{ .size = .{ 40, 30 }, .background = .white };
    var p: Presented = .{};
    try std.testing.expect(!p.matches(with));
    p.took(with, 5);
    try std.testing.expect(p.matches(with));
    try std.testing.expect(p.recent(5 + longest_ns - 1) and !p.recent(5 + longest_ns));
    try std.testing.expect(!p.matches(.{ .size = .{ 41, 30 }, .background = .white }));
    try std.testing.expect(!p.matches(.{ .size = .{ 40, 30 }, .background = .black }));
    // Each frame drawn ends in a wake.
    p.saw(.wake);
    try std.testing.expect(p.matches(with));
    p.saw(.{ .exposed = 0 });
    try std.testing.expect(!p.matches(with));
}
