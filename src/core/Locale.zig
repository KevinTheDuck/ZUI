//! The format of dates, times and numbers. `App.run` sets the date order, clock and first day of
//! the week from the system. Month and day names are in English unless changed (`app.locale.months
//! = ...`).

const std = @import("std");
const Date = @import("Date.zig");
const Time = @import("Time.zig");

const Locale = @This();

months: [12][]const u8 = .{ "January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December" },
/// From Sunday.
weekdays: [7][]const u8 = .{ "Sunday", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday" },
/// Over a calendar's columns, from Sunday.
weekdays_short: [7][]const u8 = .{ "Su", "Mo", "Tu", "We", "Th", "Fr", "Sa" },
first_weekday: Date.Weekday = .monday,
order: Order = .ymd,
/// Between a date's parts.
separator: u8 = '-',
/// 14:30 rather than 2:30 PM.
hour24: bool = true,
am: []const u8 = "AM",
pm: []const u8 = "PM",
decimal: u8 = '.',
/// Whether the country writes 24.12.2026 rather than 24/12/2026.
dotted: bool = false,

pub const Order = enum { ymd, dmy, mdy };

/// Sets the first day of the week, the date separator and the decimal separator for a two-letter
/// country code.
pub fn setCountry(l: *Locale, country: []const u8) void {
    l.first_weekday = firstWeekday(country);
    l.dotted = has("AT AZ BG BY CH CZ DE DK EE FI HR HU IS KZ LV MK NO PL RO RS RU SI SK TR UA ", country);
    l.decimal = if (has("AL AR AT AZ BA BE BG BO BR BY CL CO CZ DE DK DZ EC EE ES FI FR GE GR HR HU ID IS IT KZ LT LU LV MA MD ME MK NL NO PL PT PY RO RS RU SE SI SK TN TR UA UY VE VN ZA ", country)) ',' else '.';
    l.setOrder(l.order);
}

/// Sets the order of date components and the corresponding separator.
pub fn setOrder(l: *Locale, order: Order) void {
    l.order = order;
    l.separator = if (order == .ymd) '-' else if (l.dotted) '.' else '/';
}

/// Returns the first day of the week for a two-letter country code.
pub fn firstWeekday(country: []const u8) Date.Weekday {
    if (country.len != 2) return .monday;
    const sunday = "AG AS BD BR BS BT BW BZ CA CO DM DO ET GT GU HK HN ID IL IN JM JP KE KH KR LA MH MM MO MT MX MZ NI NP PA PE PH PK PR PT PY SA SG SV TH TT TW UM US VE VI WS YE ZA ZW ";
    const saturday = "AE AF BH DJ DZ EG IQ IR JO KW LY OM QA SD SY ";
    if (has(sunday, country)) return .sunday;
    if (has(saturday, country)) return .saturday;
    return .monday;
}

fn has(list: []const u8, country: []const u8) bool {
    var i: usize = 0;
    while (i + 2 < list.len) : (i += 3) if (std.ascii.eqlIgnoreCase(list[i..][0..2], country)) return true;
    return false;
}

/// Returns a formatter for a date, for use with `{f}`: `ui.fmt(cx, "Due {f}",
/// .{cx.app.locale.date(d)})`.
pub fn date(l: *const Locale, d: Date) std.fmt.Alt(DateText, DateText.format) {
    return .{ .data = .{ .l = l, .d = d } };
}

/// Returns a formatter for a time without seconds, for use with `{f}`.
pub fn time(l: *const Locale, t: Time) std.fmt.Alt(TimeText, TimeText.format) {
    return .{ .data = .{ .l = l, .t = t } };
}

const DateText = struct {
    l: *const Locale,
    d: Date,

    fn format(x: DateText, w: *std.Io.Writer) std.Io.Writer.Error!void {
        return x.l.writeDate(w, x.d);
    }
};

const TimeText = struct {
    l: *const Locale,
    t: Time,

    fn format(x: TimeText, w: *std.Io.Writer) std.Io.Writer.Error!void {
        return x.l.writeTime(w, x.t, false);
    }
};

pub fn writeDate(l: *const Locale, w: *std.Io.Writer, d: Date) std.Io.Writer.Error!void {
    const s = l.separator;
    const y = @abs(d.year);
    switch (l.order) {
        .ymd => try w.print("{d:0>4}{c}{d:0>2}{c}{d:0>2}", .{ y, s, d.month, s, d.day }),
        .dmy => try w.print("{d:0>2}{c}{d:0>2}{c}{d:0>4}", .{ d.day, s, d.month, s, y }),
        .mdy => try w.print("{d:0>2}{c}{d:0>2}{c}{d:0>4}", .{ d.month, s, d.day, s, y }),
    }
}

/// Parses a date in the order of this locale with any separator, such as "24/12/2026" or
/// "24.12.26". ISO 8601 dates are always accepted. Two-digit years are resolved to within 50 years
/// of `today`. Returns null if the text is not a date.
pub fn parseDate(l: *const Locale, text: []const u8, today: Date) ?Date {
    var parts: [3]i32 = undefined;
    var wide: [3]bool = undefined;
    var n: usize = 0;
    var it = std.mem.tokenizeAny(u8, text, "/-. ,\t");
    while (it.next()) |p| : (n += 1) {
        if (n == 3) return null;
        parts[n] = number(p) orelse return null;
        wide[n] = p.len > 2;
    }
    if (n != 3) return null;
    const order: Order = if (wide[0]) .ymd else l.order;
    const y: usize, const m: usize, const d: usize = switch (order) {
        .ymd => .{ 0, 1, 2 },
        .dmy => .{ 2, 1, 0 },
        .mdy => .{ 2, 0, 1 },
    };
    if (wide[m] or wide[d]) return null;
    var year = parts[y];
    if (!wide[y]) {
        year += @divFloor(today.year, 100) * 100;
        if (year > today.year + 50) year -= 100;
        if (year <= today.year - 50) year += 100;
    }
    return .of(year, parts[m], parts[d]);
}

pub fn writeTime(l: *const Locale, w: *std.Io.Writer, t: Time, seconds: bool) std.Io.Writer.Error!void {
    if (l.hour24) try w.print("{d:0>2}:{d:0>2}", .{ t.hour, t.minute }) else {
        const h = t.hour % 12;
        try w.print("{d}:{d:0>2}", .{ if (h == 0) 12 else h, t.minute });
    }
    if (seconds) try w.print(":{d:0>2}", .{t.second});
    if (!l.hour24) try w.print(" {s}", .{if (t.hour < 12) l.am else l.pm});
}

/// Parses a time, such as "14:30", "2:30 pm", "9" or "0930". Returns null if the text is not a
/// time.
pub fn parseTime(l: *const Locale, text: []const u8) ?Time {
    var s = std.mem.trim(u8, text, " \t");
    var half: enum { none, am, pm } = .none;
    for ([_][]const u8{ l.am, l.pm, "am", "pm", "a", "p" }, 0..) |name, i| {
        if (name.len == 0 or !std.ascii.endsWithIgnoreCase(s, name)) continue;
        half = if (i % 2 == 0) .am else .pm;
        s = std.mem.trimEnd(u8, s[0 .. s.len - name.len], " \t");
        break;
    }
    var parts: [3]i32 = @splat(0);
    var n: usize = 0;
    var it = std.mem.splitAny(u8, s, ":.");
    while (it.next()) |p| : (n += 1) {
        if (n == 3) return null;
        parts[n] = number(p) orelse return null;
        if (n > 0 and p.len != 2) return null;
    }
    // Digits run together: the last two are the minutes.
    if (n == 1 and s.len > 2) {
        parts[1] = @mod(parts[0], 100);
        parts[0] = @divFloor(parts[0], 100);
    }
    if (half != .none) {
        if (parts[0] < 1 or parts[0] > 12) return null;
        parts[0] = @mod(parts[0], 12) + @as(i32, if (half == .pm) 12 else 0);
    }
    return .of(parts[0], parts[1], parts[2]);
}

fn number(s: []const u8) ?i32 {
    if (s.len == 0 or s.len > 4) return null;
    for (s) |c| if (!std.ascii.isDigit(c)) return null;
    return std.fmt.parseInt(i32, s, 10) catch null;
}

const testing = std.testing;

fn expectDate(l: Locale, text: []const u8, want: ?Date) !void {
    try testing.expectEqual(want, l.parseDate(text, .{ .year = 2026, .month = 12, .day = 24 }));
}

test "dates in each order, short years, and ISO's anywhere" {
    const day: Date = .{ .year = 2026, .month = 12, .day = 24 };
    const dmy: Locale = .{ .order = .dmy, .separator = '/' };
    try expectDate(dmy, "24/12/2026", day);
    try expectDate(dmy, " 24.12.26 ", day);
    try expectDate(dmy, "2026-12-24", day);
    try expectDate(dmy, "1-1-77", .{ .year = 1977, .month = 1, .day = 1 });
    try expectDate(dmy, "1-1-76", .{ .year = 2076, .month = 1, .day = 1 });
    for ([_][]const u8{ "", "24", "24/12", "24/13/2026", "30/2/2026", "24/12/2026/1", "a/b/c", "24/012/2026", "24/12/20266" }) |bad| try expectDate(dmy, bad, null);
    try expectDate(.{ .order = .mdy }, "12/24/2026", day);
    for ([_]Order{ .ymd, .dmy, .mdy }) |o| {
        const l: Locale = .{ .order = o, .separator = '.' };
        var buf: [32]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        try l.writeDate(&w, day);
        try expectDate(l, w.buffered(), day);
    }
}

test "times by either clock, and every minute reads back" {
    const l: Locale = .{ .hour24 = false };
    try testing.expectEqual(Time{ .hour = 14, .minute = 30 }, l.parseTime("2:30 PM").?);
    try testing.expectEqual(Time{ .hour = 0, .minute = 5 }, l.parseTime("12:05am").?);
    try testing.expectEqual(Time{ .hour = 9 }, l.parseTime("9").?);
    try testing.expectEqual(Time{ .hour = 9, .minute = 30 }, l.parseTime("0930").?);
    try testing.expectEqual(Time{ .hour = 21, .minute = 5, .second = 7 }, l.parseTime("21:05:07").?);
    for ([_][]const u8{ "", "25", "9:5", "13 pm", "9:60", ":", "9:30:", "x", "1:2:3:4" }) |bad| try testing.expectEqual(null, l.parseTime(bad));
    for ([_]bool{ true, false }) |h| for (0..24 * 60) |m| {
        const t = (Time{ .hour = 0 }).plusMinutes(@intCast(m));
        const at: Locale = .{ .hour24 = h };
        var buf: [32]u8 = undefined;
        var w: std.Io.Writer = .fixed(&buf);
        try at.writeTime(&w, t, false);
        try testing.expectEqual(t, at.parseTime(w.buffered()).?);
    };
}

test "a country's marks" {
    var l: Locale = .{};
    l.setCountry("DE");
    l.setOrder(.dmy);
    try testing.expect(l.separator == '.' and l.decimal == ',' and l.first_weekday == .monday);
    l.setCountry("US");
    l.setOrder(.mdy);
    try testing.expect(l.separator == '/' and l.decimal == '.' and l.first_weekday == .sunday);
}

test "weeks start where countries have them" {
    try testing.expectEqual(Date.Weekday.sunday, firstWeekday("us"));
    try testing.expectEqual(Date.Weekday.saturday, firstWeekday("EG"));
    try testing.expectEqual(Date.Weekday.monday, firstWeekday("DE"));
    try testing.expectEqual(Date.Weekday.monday, firstWeekday(""));
    // Not a country's end and the next one's start.
    try testing.expectEqual(Date.Weekday.monday, firstWeekday("S "));
}
