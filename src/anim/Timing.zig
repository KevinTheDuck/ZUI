//! When a transition or animation runs and how far along it is: a start time, a delay, a
//! duration and an easing, as CSS times them.

const std = @import("std");
const Easing = @import("easing.zig").Easing;

const Timing = @This();

start_ms: i64,
delay_ms: f32 = 0,
ms: f32,
ease: Easing = .ease,

/// How far the time is through the active phase, 0 to 1, before easing.
pub fn linear(t: Timing, now_ms: i64) f32 {
    const active = t.elapsed(now_ms) - t.delay_ms;
    if (active <= 0) return 0;
    if (!(active < t.ms)) return 1;
    return active / t.ms;
}

/// The eased progress: 0 until the delay ends, 1 from the end on. Overshooting curves go
/// past 0 and 1 in between, as CSS's do.
pub fn at(t: Timing, now_ms: i64) f32 {
    const p = t.linear(now_ms);
    if (p >= 1) return 1;
    if (p <= 0 and !t.started(now_ms)) return 0;
    return t.ease.apply(p);
}

pub fn started(t: Timing, now_ms: i64) bool {
    return !(t.elapsed(now_ms) < t.delay_ms);
}

pub fn done(t: Timing, now_ms: i64) bool {
    return !(t.elapsed(now_ms) < t.delay_ms + @max(t.ms, 0));
}

fn elapsed(t: Timing, now_ms: i64) f32 {
    return @floatFromInt(now_ms -| t.start_ms);
}

test "progress waits out the delay, eases, and ends at 1" {
    const t: Timing = .{ .start_ms = 1000, .delay_ms = 100, .ms = 200, .ease = .linear };
    try std.testing.expectEqual(@as(f32, 0), t.at(1050));
    try std.testing.expect(!t.started(1050));
    try std.testing.expectEqual(@as(f32, 0.5), t.at(1200));
    try std.testing.expectEqual(@as(f32, 1), t.at(1300));
    try std.testing.expect(t.done(1300));
    try std.testing.expect(!t.done(1299));

    // Times that are no number are over, not forever.
    const odd: Timing = .{ .start_ms = 0, .ms = std.math.nan(f32) };
    try std.testing.expect(odd.done(1));
    try std.testing.expectEqual(@as(f32, 1), odd.at(1));

    const spring: Timing = .{ .start_ms = 0, .ms = 100, .ease = .cubic(0.34, 1.56, 0.64, 1) };
    try std.testing.expect(spring.at(60) > 1);
}
