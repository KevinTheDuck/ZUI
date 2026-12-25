//! A calendar date without a time or time zone: `Date{ .year = 2026, .month = 12, .day = 24 }`.

const std = @import("std");

const Date = @This();

year: i32,
/// 1 to 12.
month: u8,
/// 1 to 31.
day: u8,

pub const Weekday = enum(u3) { sunday, monday, tuesday, wednesday, thursday, friday, saturday };

/// Returns the date, or null if it does not exist.
pub fn of(year: i32, month: i32, day: i32) ?Date {
    if (month < 1 or month > 12 or day < 1) return null;
    const m: u8 = @intCast(month);
    if (day > daysIn(year, m)) return null;
    return .{ .year = year, .month = m, .day = @intCast(day) };
}

pub fn isLeap(year: i32) bool {
    return @mod(year, 4) == 0 and (@mod(year, 100) != 0 or @mod(year, 400) == 0);
}

pub fn daysIn(year: i32, month: u8) u8 {
    return switch (month) {
        2 => if (isLeap(year)) 29 else 28,
        4, 6, 9, 11 => 30,
        else => 31,
    };
}

/// Returns the number of days since 1 January 1970. Negative for earlier dates.
pub fn days(d: Date) i64 {
    // Years from March, so that the leap day is a year's last.
    const m: i64 = @mod(@as(i64, d.month) - 3, 12);
    const y: i64 = @as(i64, d.year) - @intFromBool(d.month <= 2);
    const era = @divFloor(y, 400);
    const yoe = y - era * 400;
    const doy = @divFloor(153 * m + 2, 5) + d.day - 1;
    return era * 146097 + yoe * 365 + @divFloor(yoe, 4) - @divFloor(yoe, 100) + doy - 719468;
}

pub fn fromDays(n: i64) Date {
    const z = n + 719468;
    const era = @divFloor(z, 146097);
    const doe = z - era * 146097;
    const yoe = @divFloor(doe - @divFloor(doe, 1460) + @divFloor(doe, 36524) - @divFloor(doe, 146096), 365);
    const doy = doe - (365 * yoe + @divFloor(yoe, 4) - @divFloor(yoe, 100));
    const mp = @divFloor(5 * doy + 2, 153);
    const month: i64 = if (mp < 10) mp + 3 else mp - 9;
    return .{
        .year = @intCast(yoe + era * 400 + @intFromBool(month <= 2)),
        .month = @intCast(month),
        .day = @intCast(doy - @divFloor(153 * mp + 2, 5) + 1),
    };
}

pub fn plusDays(d: Date, n: i64) Date {
    return fromDays(d.days() + n);
}

/// Returns the date `n` months later. If that month is shorter, returns its last day.
pub fn plusMonths(d: Date, n: i32) Date {
    const all = @as(i64, d.year) * 12 + d.month - 1 + n;
    const year: i32 = @intCast(@divFloor(all, 12));
    const month: u8 = @intCast(@mod(all, 12) + 1);
    return .{ .year = year, .month = month, .day = @min(d.day, daysIn(year, month)) };
}

pub fn weekday(d: Date) Weekday {
    return @fromBackingInt(@as(u3, @intCast(@mod(d.days() + 4, 7))));
}

pub fn order(a: Date, b: Date) std.math.Order {
    return std.math.order(a.days(), b.days());
}

pub fn eql(a: Date, b: Date) bool {
    return a.year == b.year and a.month == b.month and a.day == b.day;
}

/// Returns the date limited to the range from `min` to `max`.
pub fn within(d: Date, min: ?Date, max: ?Date) Date {
    if (min) |m| if (d.order(m) == .lt) return m;
    if (max) |m| if (d.order(m) == .gt) return m;
    return d;
}

/// Formats the date as ISO 8601, such as "2026-12-24".
pub fn format(d: Date, w: *std.Io.Writer) std.Io.Writer.Error!void {
    if (d.year < 0) try w.writeByte('-');
    try w.print("{d:0>4}-{d:0>2}-{d:0>2}", .{ @abs(d.year), d.month, d.day });
}

test "days count both ways, over leap years and before 1970" {
    try std.testing.expectEqual(@as(i64, 0), (Date{ .year = 1970, .month = 1, .day = 1 }).days());
    try std.testing.expectEqual(@as(i64, 20811), (Date{ .year = 2026, .month = 12, .day = 24 }).days());
    var n: i64 = -800_000;
    var last = fromDays(n - 1);
    while (n < 800_000) : (n += 1) {
        const d = fromDays(n);
        try std.testing.expectEqual(n, d.days());
        // Each day follows the one before.
        const next = of(last.year, last.month, last.day + 1) orelse of(last.year, last.month + 1, 1) orelse of(last.year + 1, 1, 1).?;
        try std.testing.expectEqual(next, d);
        last = d;
    }
}

test "weekdays, months on, and days that are not" {
    const d: Date = .{ .year = 2026, .month = 12, .day = 24 };
    try std.testing.expectEqual(Weekday.thursday, d.weekday());
    try std.testing.expectEqual(Weekday.wednesday, (Date{ .year = 1969, .month = 12, .day = 31 }).weekday());
    try std.testing.expectEqual(of(2024, 2, 29).?, of(2023, 12, 31).?.plusMonths(2));
    try std.testing.expectEqual(of(2023, 11, 30).?, of(2024, 1, 31).?.plusMonths(-2));
    try std.testing.expectEqual(null, of(2026, 2, 29));
    try std.testing.expectEqual(null, of(2026, 13, 1));
    try std.testing.expectEqual(null, of(2026, 4, 31));
    try std.testing.expectFmt("2026-12-24", "{f}", .{d});
}
