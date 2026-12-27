//! What a press of the primary button becomes on a box that asks: held in place, a long press;
//! moved, a pan, which that box hears of until the button comes up. Either way no click follows.

const std = @import("std");
const element = @import("element");
const Frame = element.Frame;
const PanEvent = element.PanEvent;

const Gestures = @This();

press: ?Press = null,

const Press = struct {
    at: [2]f32,
    since_ms: i64,
    /// The boxes that hear of either, by gid; 0 for none.
    long: u64,
    pan: u64,
    state: enum { waiting, panning, held } = .waiting,
    last: [2]f32,
    trail: Trail = .{},

    fn eventOf(p: *Press, phase: element.GesturePhase, at: [2]f32, now_ms: i64) PanEvent {
        // It starts from the press: what it moved to become one is part of it.
        const from = if (phase == .start) p.at else p.last;
        p.last = at;
        return .{
            .phase = phase,
            .x = at[0],
            .y = at[1],
            .delta = .{ at[0] - from[0], at[1] - from[1] },
            .total = .{ at[0] - p.at[0], at[1] - p.at[1] },
            .velocity = p.trail.velocity(now_ms),
        };
    }
};

/// How far the pointer moves before a press is a pan, and no longer a long press.
const slop = 4;
const long_press_ms = 500;

/// Where the pointer lately was, for how fast it goes.
pub const Trail = struct {
    points: [16]Point = undefined,
    len: usize = 0,

    const Point = struct { at: [2]f32, ms: i64 };
    const apart_ms = 8;
    const window_ms = 50;
    /// Longer than this in place, it has come to rest.
    const rest_ms = 40;

    pub fn add(t: *Trail, at: [2]f32, ms: i64) void {
        if (t.len > 1 and ms - t.points[t.len - 2].ms < apart_ms) t.len -= 1;
        if (t.len == t.points.len) {
            std.mem.copyForwards(Point, t.points[0 .. t.len - 1], t.points[1..]);
            t.len -= 1;
        }
        t.points[t.len] = .{ .at = at, .ms = ms };
        t.len += 1;
    }

    /// In pixels a second, over the end of the way: what is flicked is fastest there. A button or a
    /// finger comes up a little after it last moved, and that is no part of it.
    pub fn velocity(t: *const Trail, ms: i64) [2]f32 {
        if (t.len < 2) return .{ 0, 0 };
        const last = t.points[t.len - 1];
        if (ms - last.ms > rest_ms) return .{ 0, 0 };
        const from = for (t.points[0 .. t.len - 1]) |p| {
            if (last.ms - p.ms <= window_ms) break p;
        } else t.points[t.len - 2];
        const s = @as(f32, @floatFromInt(last.ms - from.ms)) / 1000;
        return if (s <= 0) .{ 0, 0 } else .{ (last.at[0] - from.at[0]) / s, (last.at[1] - from.at[1]) / s };
    }
};

/// The box a press on `hit` would pan, by gid: the innermost that asks, unless one inside it
/// can be dragged.
pub fn panned(frame: *const Frame, hit: u32) ?u64 {
    var i = hit;
    while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        const el = frame.hits.items[i].el;
        if (el.disabled) continue;
        if (el.eventsOf().drag != null) return null;
        if (el.eventsOf().on_pan != null) return el.gid;
    }
    return null;
}

pub fn pressed(self: *Gestures, frame: *const Frame, hit: u32, pan: ?u64, at: [2]f32, now_ms: i64) void {
    self.press = null;
    var i = hit;
    const long = while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        const el = frame.hits.items[i].el;
        if (!el.disabled and el.eventsOf().on_long_press != null) break el.gid;
    } else 0;
    if (long == 0 and pan == null) return;
    self.press = .{ .at = at, .since_ms = now_ms, .long = long, .pan = pan orelse 0, .last = at };
    self.press.?.trail.add(at, now_ms);
}

/// The pointer moved with the button down: what the box panned hears.
pub fn moved(self: *Gestures, at: [2]f32, now_ms: i64) ?PanEvent {
    const p = if (self.press) |*p| p else return null;
    const first = p.state == .waiting;
    if (first) {
        if (std.math.hypot(at[0] - p.at[0], at[1] - p.at[1]) < slop) return null;
        p.long = 0;
        if (p.pan == 0) return null;
        p.state = .panning;
    }
    if (p.state != .panning) return null;
    p.trail.add(at, now_ms);
    return p.eventOf(if (first) .start else .move, at, now_ms);
}

pub const Release = struct {
    /// What the box panned hears.
    pan: ?PanEvent = null,
    /// It was a gesture, so it is no click.
    gesture: bool = false,
};

/// The button came up.
pub fn released(self: *Gestures, at: [2]f32, now_ms: i64) Release {
    const p = if (self.press) |*p| p else return .{};
    defer self.press = null;
    return switch (p.state) {
        .waiting => .{},
        .held => .{ .gesture = true },
        .panning => .{ .gesture = true, .pan = p.eventOf(.end, at, now_ms) },
    };
}

/// The press is something else's now, or lost.
pub fn cancel(self: *Gestures, now_ms: i64) ?PanEvent {
    const p = if (self.press) |*p| p else return null;
    defer self.press = null;
    return if (p.state == .panning) p.eventOf(.cancel, p.last, now_ms) else null;
}

/// Once the press has been held long enough: the box that hears of it, and where it was.
pub fn held(self: *Gestures, now_ms: i64) ?struct { gid: u64, at: [2]f32 } {
    const at = self.deadline() orelse return null;
    if (now_ms < at) return null;
    const p = &self.press.?;
    p.state = .held;
    return .{ .gid = p.long, .at = p.last };
}

pub fn deadline(self: *const Gestures) ?i64 {
    const p = self.press orelse return null;
    return if (p.state == .waiting and p.long != 0) p.since_ms + long_press_ms else null;
}

/// The box panned, by gid.
pub fn panning(self: *const Gestures) u64 {
    return if (self.press) |p| p.pan else 0;
}

const testing = std.testing;

test "a pan starts past the slop from where it was pressed, and ends with its speed" {
    var g: Gestures = .{ .press = .{ .at = .{ 10, 10 }, .since_ms = 0, .long = 0, .pan = 1, .last = .{ 10, 10 } } };
    try testing.expectEqual(null, g.moved(.{ 12, 10 }, 10));
    const start = g.moved(.{ 20, 10 }, 20).?;
    try testing.expectEqual(element.GesturePhase.start, start.phase);
    try testing.expectEqual([2]f32{ 10, 0 }, start.delta);
    var ms: i64 = 20;
    for (0..40) |i| {
        ms += 5;
        const e = g.moved(.{ 25 + @as(f32, @floatFromInt(i)) * 5, 10 }, ms).?;
        try testing.expectEqual([2]f32{ 5, 0 }, e.delta);
    }
    const up = g.released(.{ 220, 10 }, ms);
    try testing.expect(up.gesture);
    try testing.expectEqual([2]f32{ 210, 0 }, up.pan.?.total);
    try testing.expectApproxEqAbs(1000, up.pan.?.velocity[0], 60);
}

test "a pan held still before the release ends at no speed" {
    var g: Gestures = .{ .press = .{ .at = .{ 0, 0 }, .since_ms = 0, .long = 0, .pan = 1, .last = .{ 0, 0 } } };
    _ = g.moved(.{ 50, 0 }, 10);
    try testing.expectEqual([2]f32{ 0, 0 }, g.released(.{ 50, 0 }, 400).pan.?.velocity);
}

test "how fast a pointer goes is how fast it last went" {
    var t: Trail = .{};
    // It speeds up, and lifts a frame after it last moved.
    for ([_]f32{ 0, 5, 20, 45, 80, 120 }, 0..) |y, i| t.add(.{ 0, y }, @intCast(i * 16));
    try std.testing.expectApproxEqAbs(2083, t.velocity(96)[1], 1);
    // It rested before it lifted.
    try std.testing.expectEqual(0, t.velocity(140)[1]);
    var once: Trail = .{};
    once.add(.{ 0, 0 }, 0);
    try std.testing.expectEqual(0, once.velocity(10)[1]);
    once.add(.{ 0, 60 }, 60);
    try std.testing.expectApproxEqAbs(1000, once.velocity(70)[1], 1);
}
