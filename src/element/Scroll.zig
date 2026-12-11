//! A scroll container's position. The frame keeps one for each container across frames; a
//! view that wants to scroll from code passes its own with `.scroll = &self.list` and changes
//! `offset` (then asks for a frame). Layout fills in the rest.

const std = @import("std");
const scene = @import("scene");
const style = @import("style");

const Scroll = @This();

/// How far the content is scrolled, right and down, in logical pixels.
offset: [2]f32 = .{ 0, 0 },
/// The largest offset on each axis at the last layout; 0 where the box does not scroll.
max: [2]f32 = .{ 0, 0 },
/// The visible content area at the last layout: the padding box without the gutters.
client: [2]f32 = .{ 0, 0 },
/// Which bars showed at the last layout, horizontal and vertical. The next layout keeps
/// room for them, and lays out again if that turns out wrong.
bars: [2]bool = .{ false, false },

/// Chromium's steps: 40 px for an arrow key, seven eighths of the box for a page, 120 px for
/// a wheel notch.
pub const line_step = 40;
pub const page_fraction = 0.875;
pub const wheel_step = 120;

/// Scrolls to an offset within the content.
pub fn to(self: *Scroll, x: f32, y: f32) void {
    self.offset = .{ x, y };
    self.clamp();
}

/// Scrolls by a delta; whether the offset moved.
pub fn by(self: *Scroll, dx: f32, dy: f32) bool {
    const before = self.offset;
    self.to(self.offset[0] + dx, self.offset[1] + dy);
    return before[0] != self.offset[0] or before[1] != self.offset[1];
}

pub fn clamp(self: *Scroll) void {
    for (&self.offset, self.max) |*o, m| o.* = std.math.clamp(o.*, 0, @max(0, m));
}

/// One bar's gutter and thumb in window coordinates.
pub const Bar = struct {
    track: scene.Bounds,
    /// The thumb's whole part; the painted thumb is inset from it.
    thumb: scene.Bounds,
    /// How far the thumb can travel along the track.
    travel: f32,
};

/// The bar on `axis` (0 horizontal, 1 vertical) of a box at `b` with border widths
/// `border`, or null when it does not show.
pub fn bar(self: *const Scroll, axis: u1, b: scene.Bounds, border: scene.Edges, sb: style.Computed.Scrollbar) ?Bar {
    if (!self.bars[axis]) return null;
    const x0 = b.x + border.left;
    const y0 = b.y + border.top;
    const track: scene.Bounds = if (axis == 1)
        .{ .x = b.x + b.w - border.right - sb.size, .y = y0, .w = sb.size, .h = self.client[1] }
    else
        .{ .x = x0, .y = b.y + b.h - border.bottom - sb.size, .w = self.client[0], .h = sb.size };
    const len = if (axis == 1) track.h else track.w;
    const content = self.client[axis] + self.max[axis];
    const thumb_len = if (content > 0) @min(len, @max(@round(len * self.client[axis] / content), sb.size)) else len;
    const travel = len - thumb_len;
    const pos = if (self.max[axis] > 0) @round(travel * self.offset[axis] / self.max[axis]) else 0;
    const thumb: scene.Bounds = if (axis == 1)
        .{ .x = track.x, .y = track.y + pos, .w = track.w, .h = thumb_len }
    else
        .{ .x = track.x + pos, .y = track.y, .w = thumb_len, .h = track.h };
    return .{ .track = track, .thumb = thumb, .travel = travel };
}

test "offsets stay within the content" {
    var s: Scroll = .{ .max = .{ 0, 300 } };
    try std.testing.expect(s.by(50, 120));
    try std.testing.expectEqual([2]f32{ 0, 120 }, s.offset);
    s.to(0, 1000);
    try std.testing.expectEqual([2]f32{ 0, 300 }, s.offset);
    try std.testing.expect(!s.by(0, 10));
}

test "the thumb's length is the visible share and its place the offset's" {
    const s: Scroll = .{ .offset = .{ 0, 150 }, .max = .{ 0, 300 }, .client = .{ 190, 100 }, .bars = .{ false, true } };
    const sb: style.Computed.Scrollbar = .{};
    const got = s.bar(1, .{ .x = 0, .y = 0, .w = 200, .h = 100 }, .{}, sb).?;
    try std.testing.expectEqual(scene.Bounds{ .x = 190, .y = 0, .w = 10, .h = 100 }, got.track);
    // 100 of 400 visible: a 25 px thumb halfway along 75 px of travel.
    try std.testing.expectEqual(scene.Bounds{ .x = 190, .y = 38, .w = 10, .h = 25 }, got.thumb);
    try std.testing.expectEqual(@as(?Bar, null), s.bar(0, .{ .x = 0, .y = 0, .w = 200, .h = 100 }, .{}, sb));
}
