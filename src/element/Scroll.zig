//! A scroll container's position. The frame keeps one for each container across frames; a
//! view that wants to scroll from code passes its own with `.scroll = &self.list` and calls
//! `to` or `animateTo` (then asks for a frame). Layout fills in the rest.

const std = @import("std");
const anim = @import("anim");
const scene = @import("scene");
const style = @import("style");
const Virtual = @import("Virtual.zig");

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
/// A smooth scroll under way; layout moves `offset` along it.
motion: ?Motion = null,
/// A held arrow or track scrolling at a steady speed; layout moves `offset` along it.
glide: ?Glide = null,
/// Let go of while moving; layout moves `offset` along it.
fling: ?Fling = null,
/// The part of a bar held down, which paints pressed.
pressed: ?Pressed = null,
/// The offset `on_scroll` last heard of; null until the first layout, which it is not told.
told: ?[2]f32 = null,
/// Stay at the end while the content grows, as a log or a chat does, once scrolled there.
stick_end: bool = false,
/// When the content last scrolled or the pointer last moved over the box: bars that hide
/// when idle show from then, for `hold_ms`, then fade over `fade_ms`.
awake_ms: i64 = -hold_ms - fade_ms,
/// The offset at the last layout, to see it move.
seen: [2]f32 = .{ 0, 0 },
/// For a list that builds only the rows in view: the box's children are a spacer, the rows
/// from `first` to `end`, and a spacer (see `Virtual`).
virtual: ?*Virtual = null,

pub const hold_ms = 800;
pub const fade_ms = 200;

pub const Part = enum { back, forward, back_track, forward_track, thumb };
pub const Pressed = struct { axis: u1, part: Part };

/// From `from` at `start_ms`, toward `to` along `axis` at `speed` pixels a second.
pub const Glide = struct {
    axis: u1,
    from: f32,
    to: f32,
    speed: f32,
    start_ms: i64,

    fn at(g: Glide, now_ms: i64) f32 {
        const gone = g.speed * @as(f32, @floatFromInt(@max(0, now_ms - g.start_ms))) / 1000;
        return if (g.to >= g.from) @min(g.to, g.from + gone) else @max(g.to, g.from - gone);
    }
};

/// What is let go of, going on from `from` at `velocity`, in pixels a second, and slowing down.
pub const Fling = struct {
    from: [2]f32,
    velocity: [2]f32,
    how: How,
    /// How far it goes, and how long that takes, in seconds.
    far: f32,
    seconds: f32,
    start_ms: i64,

    pub const How = enum {
        /// As Chromium has it: it slows down evenly, and however fast it was let go of, it goes no
        /// further than three times what shows.
        even,
        /// As iOS has it: it loses the same share of its speed each moment, so it goes further and
        /// takes longer to come to rest.
        apple,
    };

    const slowing = 2646;
    const longest = 1.7;
    const most_boxes = 3;
    /// The share of its speed that is lost, by e, in a second: 0.998 of it is left after each ms.
    const loss = 2.002;
    /// Slower than this, what is let go of stays.
    const slowest = 50;

    fn init(from: [2]f32, velocity: [2]f32, client: [2]f32, how: How, now_ms: i64) ?Fling {
        const v = std.math.hypot(velocity[0], velocity[1]);
        if (!(v >= slowest)) return null;
        const box = if (@abs(velocity[0]) > @abs(velocity[1])) client[0] else client[1];
        return .{
            .from = from,
            .velocity = velocity,
            .how = how,
            .far = switch (how) {
                .even => @min(v * v / (2 * slowing), most_boxes * box),
                .apple => v / loss,
            },
            .seconds = switch (how) {
                .even => @min(v / slowing, longest),
                // Until less than half a pixel is left.
                .apple => @log(v / loss * 2) / loss,
            },
            .start_ms = now_ms,
        };
    }

    fn since(f: Fling, now_ms: i64) f32 {
        return @as(f32, @floatFromInt(@max(0, now_ms - f.start_ms))) / 1000;
    }

    /// It starts as fast as it was let go of, unless it would be there at once.
    fn bend(f: Fling) f32 {
        const v = std.math.hypot(f.velocity[0], f.velocity[1]);
        return std.math.clamp(v * f.seconds / @max(1, f.far), 2, 4);
    }

    fn at(f: Fling, now_ms: i64) [2]f32 {
        const v = std.math.hypot(f.velocity[0], f.velocity[1]);
        const gone = f.far * switch (f.how) {
            .even => 1 - std.math.pow(f32, 1 - @min(1, f.since(now_ms) / f.seconds), f.bend()),
            .apple => 1 - @exp(-loss * f.since(now_ms)),
        };
        return .{ f.from[0] + f.velocity[0] / v * gone, f.from[1] + f.velocity[1] / v * gone };
    }

    /// How fast it still goes.
    pub fn speed(f: Fling, now_ms: i64) [2]f32 {
        if (f.over(now_ms)) return .{ 0, 0 };
        const left = switch (f.how) {
            .even => std.math.pow(f32, 1 - f.since(now_ms) / f.seconds, f.bend() - 1),
            .apple => @exp(-loss * f.since(now_ms)),
        };
        return .{ f.velocity[0] * left, f.velocity[1] * left };
    }

    fn over(f: Fling, now_ms: i64) bool {
        return f.since(now_ms) >= f.seconds;
    }
};

/// How a smooth scroll is timed, as Chromium times it: a wheel scroll takes 200 ms for a
/// notch, down to 100 ms for 480 px or more, and a key or scrollbar page 150 ms.
pub const Kind = enum { wheel, keyboard };

/// One segment of a smooth scroll: from where it was when it started or last changed course
/// to the target, along an ease-in-out whose start keeps the speed it had.
pub const Motion = struct {
    kind: Kind,
    from: [2]f32,
    to: [2]f32,
    start_ms: i64,
    duration_ms: f64,
    curve: anim.CubicBezier,

    pub fn at(m: Motion, now_ms: i64) [2]f32 {
        const p = m.progress(now_ms);
        const y = m.curve.solve(p);
        return .{ m.from[0] + (m.to[0] - m.from[0]) * y, m.from[1] + (m.to[1] - m.from[1]) * y };
    }

    fn progress(m: Motion, now_ms: i64) f32 {
        if (m.duration_ms <= 0) return 1;
        return @floatCast(std.math.clamp(@as(f64, @floatFromInt(now_ms - m.start_ms)) / m.duration_ms, 0, 1));
    }

    /// Pixels per millisecond along the larger axis.
    fn velocity(m: Motion, now_ms: i64) f64 {
        if (m.duration_ms <= 0) return 0;
        return m.curve.slope(m.progress(now_ms)) * major(.{ m.to[0] - m.from[0], m.to[1] - m.from[1] }) / m.duration_ms;
    }
};

const ease_in_out = [4]f32{ 0.42, 0, 0.58, 1 };
/// Chromium's `kEpsilon`: pixels, and seconds for durations.
const epsilon = 0.01;

/// Chromium's steps: 40 px for an arrow key, seven eighths of the box for a page, 120 px for
/// a wheel notch.
pub const line_step = 40;
pub const page_fraction = 0.875;
pub const wheel_step = 120;

/// Scrolls to an offset within the content at once, ending a smooth scroll.
pub fn to(self: *Scroll, x: f32, y: f32) void {
    self.motion = null;
    self.glide = null;
    self.fling = null;
    self.offset = .{ x, y };
    self.clamp();
}

/// Moves the content and any scroll under way by `dy`, as content above what shows grew or
/// shrank, so what shows stays still.
pub fn shift(self: *Scroll, axis: u1, d: f32) void {
    self.offset[axis] += d;
    self.seen[axis] += d;
    if (self.told) |*t| t[axis] += d;
    if (self.motion) |*m| {
        m.from[axis] += d;
        m.to[axis] += d;
    }
    if (self.glide) |*g| if (g.axis == axis) {
        g.from += d;
        g.to += d;
    };
    if (self.fling) |*f| f.from[axis] += d;
}

/// Goes on from where it is at `velocity`, in pixels a second, slowing down; whether it moves.
pub fn flingAt(self: *Scroll, velocity: [2]f32, how: Fling.How, now_ms: i64) bool {
    var v = velocity;
    for (&v, self.offset, self.max) |*d, o, m| {
        if (m <= 0 or (d.* < 0 and o <= 0) or (d.* > 0 and o >= m)) d.* = 0;
    }
    const f = Fling.init(self.offset, v, self.client, how, now_ms) orelse return false;
    self.motion = null;
    self.glide = null;
    self.fling = f;
    return true;
}

/// Whether it moves on its own: smoothly, steadily, or let go of.
pub fn moving(self: *const Scroll) bool {
    return self.motion != null or self.glide != null or self.fling != null;
}

/// Where the content is headed: the end of a smooth scroll, or where it is.
pub fn target(self: *const Scroll) [2]f32 {
    return if (self.motion) |m| m.to else self.offset;
}

/// Scrolls smoothly by a delta from where it is headed, so deltas that come during a scroll
/// add up; whether the target moved.
pub fn animateBy(self: *Scroll, d: [2]f32, kind: Kind, now_ms: i64) bool {
    const from = self.target();
    var dest: [2]f32 = undefined;
    for (&dest, from, d, self.max) |*o, f, dd, m| o.* = std.math.clamp(f + dd, 0, @max(0, m));
    if (dest[0] == from[0] and dest[1] == from[1]) return false;
    self.animateTo(dest, kind, now_ms);
    return true;
}

/// Scrolls smoothly to an offset, keeping the speed of a smooth scroll under way, as
/// Chromium's `ScrollOffsetAnimationCurve::UpdateTarget` does.
pub fn animateTo(self: *Scroll, to_: [2]f32, kind: Kind, now_ms: i64) void {
    self.glide = null;
    self.fling = null;
    // Within the content; an axis given no number stays where it is headed.
    var dest = self.target();
    for (&dest, to_, self.max) |*o, x, m| {
        if (std.math.isFinite(x)) o.* = std.math.clamp(x, 0, @max(0, m));
    }
    const m = self.motion orelse {
        const d = sub(dest, self.offset);
        if (@abs(major(d)) < epsilon) return self.to(dest[0], dest[1]);
        self.motion = .{ .kind = kind, .from = self.offset, .to = dest, .start_ms = now_ms, .duration_ms = duration(kind, d), .curve = .init(ease_in_out[0], ease_in_out[1], ease_in_out[2], ease_in_out[3]) };
        return;
    };
    if (@abs(major(sub(m.to, dest))) < epsilon) {
        self.motion.?.to = dest;
        return;
    }
    const here = m.at(now_ms);
    const d = sub(dest, here);
    if (@abs(major(d)) < epsilon) return self.to(dest[0], dest[1]);
    const v = m.velocity(now_ms);
    // About how long the present speed takes to get there, allowing for the ease out.
    const bound = if (@abs(v) * 1000 < epsilon) std.math.inf(f64) else major(d) / v * 2.5;
    const ms = @min(duration(kind, d), if (bound < 0) std.math.inf(f64) else bound);
    if (ms / 1000 < epsilon) return self.to(dest[0], dest[1]);
    const slope = std.math.clamp(v * ms / major(d), -1000, 1000);
    self.offset = here;
    self.motion = .{
        .kind = kind,
        .from = here,
        .to = dest,
        .start_ms = now_ms,
        .duration_ms = ms,
        .curve = .init(ease_in_out[0], @floatCast(ease_in_out[0] * slope), ease_in_out[2], ease_in_out[3]),
    };
}

/// Moves `offset` along a smooth scroll to `now_ms`; whether it is still under way.
pub fn step(self: *Scroll, now_ms: i64) bool {
    if (self.fling) |f| {
        const free = f.at(now_ms);
        self.offset = free;
        self.clamp();
        // Up against the end of every axis it moves along, it has nowhere to go.
        const stuck = for (f.velocity, free, self.offset) |v, x, o| {
            if (v != 0 and x == o) break false;
        } else true;
        if (!stuck and !f.over(now_ms)) return true;
        self.fling = null;
        return false;
    }
    if (self.glide) |g| {
        self.offset[g.axis] = g.at(now_ms);
        if (self.offset[g.axis] != g.to) return true;
        self.glide = null;
        return false;
    }
    const m = self.motion orelse return false;
    if (now_ms >= m.start_ms + @as(i64, @intFromFloat(@ceil(m.duration_ms)))) {
        self.offset = m.to;
        self.motion = null;
        return false;
    }
    self.offset = m.at(now_ms);
    return true;
}

/// Chromium's segment durations, in sixtieths of a second.
fn duration(kind: Kind, d: [2]f32) f64 {
    const frames: f64 = switch (kind) {
        .keyboard => 9,
        .wheel => std.math.clamp(14 - @abs(major(d)) / 60, 6, 12),
    };
    return frames / 60 * 1000;
}

/// The larger component, with its sign.
fn major(d: [2]f32) f32 {
    return if (@abs(d[0]) > @abs(d[1])) d[0] else d[1];
}

fn sub(a: [2]f32, b: [2]f32) [2]f32 {
    return .{ a[0] - b[0], a[1] - b[1] };
}

/// Scrolls by a delta; whether the offset moved.
pub fn by(self: *Scroll, dx: f32, dy: f32) bool {
    const before = self.offset;
    self.to(self.offset[0] + dx, self.offset[1] + dy);
    return before[0] != self.offset[0] or before[1] != self.offset[1];
}

pub fn clamp(self: *Scroll) void {
    for (&self.offset, self.max) |*o, m| o.* = std.math.clamp(o.*, 0, @max(0, m));
    if (self.motion) |*mo| for (&mo.to, self.max) |*o, m| {
        o.* = std.math.clamp(o.*, 0, @max(0, m));
    };
    if (self.glide) |*g| g.to = std.math.clamp(g.to, 0, @max(0, self.max[g.axis]));
}

/// Moves toward `to` along `axis` at `speed` pixels a second from now, ending a smooth
/// scroll; one already headed there keeps going.
pub fn glideTo(self: *Scroll, axis: u1, to_: f32, speed: f32, now_ms: i64) void {
    // At no speed it would never arrive.
    if (!(speed > 0) or std.math.isNan(to_)) return;
    const end = std.math.clamp(to_, 0, @max(0, self.max[axis]));
    const from = if (self.glide) |g| blk: {
        if (g.axis == axis and g.to == end) return;
        break :blk if (g.axis == axis) g.at(now_ms) else self.offset[axis];
    } else self.offset[axis];
    self.motion = null;
    self.fling = null;
    self.glide = .{ .axis = axis, .from = from, .to = end, .speed = speed, .start_ms = now_ms };
}

/// How much bars show at `now_ms`, from 0 to 1: always 1 unless they hide when idle.
pub fn shown(self: *const Scroll, sb: style.Computed.Scrollbar, now_ms: i64) f32 {
    if (!sb.auto_hide or self.pressed != null) return 1;
    const t = now_ms - self.awake_ms;
    if (t < hold_ms) return 1;
    if (t >= hold_ms + fade_ms) return 0;
    return 1 - @as(f32, @floatFromInt(t - hold_ms)) / fade_ms;
}

/// Shows bars that hide when idle again from `now_ms`; whether they were fading or hidden.
pub fn wake(self: *Scroll, now_ms: i64) bool {
    const was = now_ms - self.awake_ms >= hold_ms;
    self.awake_ms = now_ms;
    return was;
}

/// One bar's gutter and thumb in window coordinates.
pub const Bar = struct {
    track: scene.Bounds,
    /// The arrow buttons at the start and end; empty without them.
    buttons: [2]scene.Bounds,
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
    // Its thickness, as much as the box has room for inside its border.
    const size = @min(sb.size, @max(0, if (axis == 1) b.w - border.left - border.right else b.h - border.top - border.bottom));
    // Overlay bars leave the corner where they would meet.
    const corner: f32 = if (sb.overlay and self.bars[1 - axis]) sb.size else 0;
    // A box smaller than its bars shows none of them.
    const track: scene.Bounds = if (axis == 1)
        .{ .x = b.x + b.w - border.right - size, .y = y0, .w = size, .h = @max(0, self.client[1] - corner) }
    else
        .{ .x = x0, .y = b.y + b.h - border.bottom - size, .w = @max(0, self.client[0] - corner), .h = size };
    const whole = if (axis == 1) track.h else track.w;
    const button = @min(sb.buttons, whole / 2);
    const len = whole - 2 * button;
    const content = self.client[axis] + self.max[axis];
    const thumb_len = if (content > 0) @min(len, @max(@round(len * self.client[axis] / content), sb.size)) else len;
    const travel = len - thumb_len;
    const pos = button + if (self.max[axis] > 0) @round(travel * self.offset[axis] / self.max[axis]) else 0;
    return .{
        .track = track,
        .buttons = .{ along(track, axis, 0, button), along(track, axis, whole - button, button) },
        .thumb = along(track, axis, pos, thumb_len),
        .travel = travel,
    };
}

/// The part of a track from `at` along it, `len` long.
fn along(track: scene.Bounds, axis: u1, at: f32, len: f32) scene.Bounds {
    return if (axis == 1)
        .{ .x = track.x, .y = track.y + at, .w = track.w, .h = len }
    else
        .{ .x = track.x + at, .y = track.y, .w = len, .h = track.h };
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

test "a glide moves at its speed and stops where it is headed" {
    var s: Scroll = .{ .max = .{ 0, 1000 }, .offset = .{ 0, 40 } };
    s.glideTo(1, 2000, 800, 250);
    try std.testing.expect(s.step(500));
    try std.testing.expectEqual(@as(f32, 240), s.offset[1]);
    try std.testing.expect(!s.step(2000));
    try std.testing.expectEqual(@as(f32, 1000), s.offset[1]);
    try std.testing.expect(s.glide == null);
}

test "a wheel notch eases over 200 ms; more notches add to the target and keep the speed" {
    var s: Scroll = .{ .max = .{ 0, 1000 } };
    try std.testing.expect(s.animateBy(.{ 0, 120 }, .wheel, 0));
    try std.testing.expectEqual(@as(f64, 200), s.motion.?.duration_ms);
    try std.testing.expect(s.step(100));
    try std.testing.expectApproxEqAbs(@as(f32, 60), s.offset[1], 0.01);
    // A second notch halfway: the target is 240, and the curve starts at the speed it had.
    const v = s.motion.?.velocity(100);
    try std.testing.expect(s.animateBy(.{ 0, 120 }, .wheel, 100));
    try std.testing.expectEqual([2]f32{ 0, 240 }, s.target());
    try std.testing.expectApproxEqAbs(v, s.motion.?.velocity(100), 1e-4);
    try std.testing.expect(!s.step(100 + @as(i64, @intFromFloat(@ceil(s.motion.?.duration_ms)))));
    try std.testing.expectEqual([2]f32{ 0, 240 }, s.offset);
    // Past the end there is nothing to animate; a key scroll takes 150 ms.
    s.offset[1] = 1000;
    try std.testing.expect(!s.animateBy(.{ 0, 120 }, .wheel, 400));
    try std.testing.expect(s.animateBy(.{ 0, -40 }, .keyboard, 400));
    try std.testing.expectEqual(@as(f64, 150), s.motion.?.duration_ms);
    s.to(0, 0);
    try std.testing.expect(s.motion == null);
    // Long wheel deltas are quicker: 100 ms from 480 px.
    _ = s.animateBy(.{ 0, 600 }, .wheel, 0);
    try std.testing.expectEqual(@as(f64, 100), s.motion.?.duration_ms);
}

test "a smooth scroll ends a glide, stays in the content, and ignores what is no number" {
    var s: Scroll = .{ .max = .{ 0, 1000 } };
    s.glideTo(1, 1000, 100, 0);
    s.animateTo(.{ 0, 10 }, .wheel, 0);
    while (s.step(1000)) {}
    try std.testing.expectEqual(@as(f32, 10), s.offset[1]);
    s.animateTo(.{ std.math.nan(f32), 5000 }, .wheel, 1000);
    _ = s.step(9000);
    try std.testing.expectEqual([2]f32{ 0, 1000 }, s.offset);
    s.glideTo(1, 0, 0, 0);
    try std.testing.expect(!s.step(1));
    // Bars wider than the box they are in.
    s.client = .{ 4, 4 };
    s.bars = .{ true, true };
    const got = s.bar(1, .{ .x = 0, .y = 0, .w = 4, .h = 4 }, .{}, .{ .overlay = true, .size = 10 }).?;
    try std.testing.expect(got.track.h == 0 and got.thumb.h >= 0 and got.travel >= 0);
}

test "a bar in a box narrower than it is as narrow as the box" {
    var s: Scroll = .{};
    s.bars = .{ false, true };
    s.client = .{ 0, 40 };
    s.max = .{ 0, 100 };
    const got = s.bar(1, .{ .x = 0, .y = 0, .w = 6, .h = 44 }, .all(2), .{ .size = 10 }).?;
    try std.testing.expectEqual(@as(f32, 2), got.track.w);
    try std.testing.expectEqual(@as(f32, 2), got.track.x);
}

test "what is let go of goes on as far and as long as on its system" {
    const from: [2]f32 = .{ 0, 100 };
    const client: [2]f32 = .{ 300, 200 };
    const even = Fling.init(from, .{ 0, 1500 }, client, .even, 0).?;
    try std.testing.expectApproxEqAbs(525, even.at(5000)[1], 1);
    try std.testing.expectApproxEqAbs(700, Fling.init(from, .{ 0, 6000 }, client, .even, 0).?.at(5000)[1], 1);
    const apple = Fling.init(from, .{ 0, 1500 }, client, .apple, 0).?;
    // 1500 px/s at 0.998 a millisecond.
    try std.testing.expectApproxEqAbs(849, apple.at(10_000)[1], 1);
    try std.testing.expect(apple.over(3700) and !apple.over(3500));
    for ([_]Fling{ even, apple }) |f| {
        const moved = (f.at(104)[1] - f.at(96)[1]) / 0.008;
        try std.testing.expectApproxEqRel(moved, f.speed(100)[1], 0.02);
        try std.testing.expectEqual(0, f.speed(5000)[1]);
    }
    try std.testing.expectEqual(null, Fling.init(from, .{ 0, 20 }, client, .apple, 0));
}
