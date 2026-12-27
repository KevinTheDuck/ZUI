const std = @import("std");

pub const Color = @import("Color.zig");
pub const png = @import("png.zig");
/// Characters of text that may not be valid.
pub const utf8 = @import("utf8.zig");
pub const event = @import("event.zig");
pub const environ = @import("environ.zig");
pub const stableSort = @import("stable.zig").stableSort;
pub const Date = @import("Date.zig");
pub const Time = @import("Time.zig");
pub const DateTime = struct {
    date: Date,
    time: Time,

    /// The one `seconds` after 1970 began in UTC, there: `App.timeOf` gives the user's.
    pub fn utc(seconds: i64) DateTime {
        const s: u32 = @intCast(@mod(seconds, 86400));
        return .{ .date = .fromDays(@divFloor(seconds, 86400)), .time = .{ .hour = @intCast(s / 3600), .minute = @intCast(s / 60 % 60), .second = @intCast(s % 60) } };
    }
};

test "a time since 1970, before it too" {
    const t: DateTime = .utc(-1);
    try std.testing.expectEqual(DateTime{ .date = .{ .year = 1969, .month = 12, .day = 31 }, .time = .{ .hour = 23, .minute = 59, .second = 59 } }, t);
}
pub const Locale = @import("Locale.zig");
const slot_map = @import("SlotMap.zig");
pub const SlotMap = slot_map.SlotMap;
pub const Id = slot_map.Id;

test {
    _ = Color;
    _ = png;
    _ = event;
    _ = utf8;
    _ = environ;
    _ = Date;
    _ = Time;
    _ = Locale;
    _ = slot_map;
}
