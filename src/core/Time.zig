//! A time of day without a date or time zone.

const std = @import("std");

const Time = @This();

/// 0 to 23.
hour: u8,
minute: u8 = 0,
second: u8 = 0,

/// Returns the time, or null if it is out of range.
pub fn of(hour: i32, minute: i32, second: i32) ?Time {
    if (hour < 0 or hour > 23 or minute < 0 or minute > 59 or second < 0 or second > 59) return null;
    return .{ .hour = @intCast(hour), .minute = @intCast(minute), .second = @intCast(second) };
}

/// Returns the number of minutes since midnight.
pub fn minutes(t: Time) i32 {
    return @as(i32, t.hour) * 60 + t.minute;
}

/// Returns the time `n` minutes later, wrapping at midnight.
pub fn plusMinutes(t: Time, n: i32) Time {
    const m: u32 = @intCast(@mod(t.minutes() + n, 24 * 60));
    return .{ .hour = @intCast(m / 60), .minute = @intCast(m % 60), .second = t.second };
}

pub fn order(a: Time, b: Time) std.math.Order {
    return std.math.order(a.minutes() * 60 + a.second, b.minutes() * 60 + b.second);
}

pub fn eql(a: Time, b: Time) bool {
    return a.order(b) == .eq;
}

test "minutes go around midnight" {
    const t: Time = .{ .hour = 23, .minute = 45 };
    try std.testing.expectEqual(Time{ .hour = 0, .minute = 15 }, t.plusMinutes(30));
    try std.testing.expectEqual(t, (Time{ .hour = 0, .minute = 15 }).plusMinutes(-30));
    try std.testing.expectEqual(null, of(24, 0, 0));
}
