//! Where a list's rows are: in lines of one or several, and in groups that each start with a
//! line for their header. Lines are what the list builds, measures and scrolls by.

const std = @import("std");

const Lines = @This();

/// Where each group starts, and after the last where they end.
starts: std.ArrayList(Start) = .empty,
headers: bool = false,
/// How many rows a line has.
across: u32 = 1,

const Start = struct { row: u32, line: u32 };

pub const Line = struct {
    group: u32,
    header: bool,
    /// The rows in it, or for a header the group's.
    first: u32,
    len: u32,
};

pub fn deinit(self: *Lines, gpa: std.mem.Allocator) void {
    self.starts.deinit(gpa);
}

/// Puts `n_rows` rows, or `in_groups` as many as each says under a header, `across` to a line;
/// whether that moved any.
pub fn set(self: *Lines, gpa: std.mem.Allocator, n_rows: usize, in_groups: ?[]const usize, across: u32) error{OutOfMemory}!bool {
    const lens = in_groups orelse &[_]usize{n_rows};
    const headers = in_groups != null;
    try self.starts.ensureTotalCapacity(gpa, lens.len + 1);
    var changed = self.starts.items.len != lens.len + 1 or self.headers != headers or self.across != across;
    var at: Start = .{ .row = 0, .line = 0 };
    self.starts.items.len = lens.len + 1;
    for (self.starts.items, 0..) |*s, i| {
        if (s.row != at.row or s.line != at.line) changed = true;
        s.* = at;
        if (i == lens.len) break;
        const n = std.math.cast(u32, lens[i]) orelse return error.OutOfMemory;
        at.row = std.math.add(u32, at.row, n) catch return error.OutOfMemory;
        at.line = std.math.add(u32, at.line, n / across + @intFromBool(n % across != 0) + @intFromBool(headers)) catch return error.OutOfMemory;
    }
    self.headers = headers;
    self.across = across;
    return changed;
}

/// One row to a line, in order.
pub fn plain(self: *const Lines) bool {
    return !self.headers and self.across == 1;
}

pub fn groups(self: *const Lines) u32 {
    return @intCast(self.starts.items.len -| 1);
}

pub fn rows(self: *const Lines) u32 {
    return if (self.starts.items.len == 0) 0 else self.starts.items[self.starts.items.len - 1].row;
}

pub fn count(self: *const Lines) u32 {
    return if (self.starts.items.len == 0) 0 else self.starts.items[self.starts.items.len - 1].line;
}

/// The first line of group `g`, its header's if it has one.
pub fn startOf(self: *const Lines, g: u32) u32 {
    return self.starts.items[g].line;
}

pub fn firstOf(self: *const Lines, g: u32) u32 {
    return self.starts.items[g].row;
}

/// The last group that starts at or before `pos`: a row, or a line.
fn groupAt(self: *const Lines, comptime field: []const u8, pos: u32) u32 {
    var lo: u32 = 0;
    var hi = self.groups() - 1;
    while (lo < hi) {
        const mid = lo + (hi - lo + 1) / 2;
        if (@field(self.starts.items[mid], field) <= pos) lo = mid else hi = mid - 1;
    }
    return lo;
}

pub fn groupOf(self: *const Lines, row: u32) u32 {
    return self.groupAt("row", row);
}

pub fn lineOf(self: *const Lines, row: u32) u32 {
    const s = self.starts.items[self.groupOf(row)];
    return s.line + @intFromBool(self.headers) + (row - s.row) / self.across;
}

pub fn lineAt(self: *const Lines, line: u32) Line {
    const g = self.groupAt("line", line);
    const s = self.starts.items[g];
    const end = self.starts.items[g + 1].row;
    if (self.headers and line == s.line) return .{ .group = g, .header = true, .first = s.row, .len = end - s.row };
    const first = s.row + (line - s.line - @intFromBool(self.headers)) * self.across;
    return .{ .group = g, .header = false, .first = first, .len = @min(self.across, end - first) };
}

/// The row `n` lines after `row`, or before it, as near across as there is one; the first or
/// last row past either end.
pub fn beside(self: *const Lines, row: u32, n: i64) u32 {
    const from = self.lineAt(self.lineOf(row));
    const col = row - from.first;
    var line: i64 = self.lineOf(row);
    var left = @abs(n);
    const step: i64 = if (n < 0) -1 else 1;
    var to = from;
    while (left > 0) {
        line += step;
        if (line < 0 or line >= self.count()) return if (n < 0) 0 else self.rows() - 1;
        const l = self.lineAt(@intCast(line));
        if (l.header) continue;
        to = l;
        left -= 1;
    }
    return to.first + @min(col, to.len - 1);
}

const testing = std.testing;

test "rows and lines find each other, in groups and several across" {
    var l: Lines = .{};
    defer l.deinit(testing.allocator);
    try testing.expect(try l.set(testing.allocator, 5, null, 1));
    try testing.expect(l.plain());
    try testing.expect(!try l.set(testing.allocator, 5, null, 1));
    try testing.expectEqual(@as(u32, 5), l.count());

    // A header, 0 1 2, 3 4; a header alone; a header, 5.
    try testing.expect(try l.set(testing.allocator, 0, &.{ 5, 0, 1 }, 3));
    try testing.expectEqual(@as(u32, 6), l.count());
    try testing.expectEqual(@as(u32, 6), l.rows());
    try testing.expectEqual(Line{ .group = 0, .header = true, .first = 0, .len = 5 }, l.lineAt(0));
    try testing.expectEqual(Line{ .group = 0, .header = false, .first = 3, .len = 2 }, l.lineAt(2));
    try testing.expectEqual(Line{ .group = 1, .header = true, .first = 5, .len = 0 }, l.lineAt(3));
    try testing.expectEqual(Line{ .group = 2, .header = false, .first = 5, .len = 1 }, l.lineAt(5));
    for ([_]u32{ 1, 1, 1, 2, 2, 5 }, 0..) |line, row| try testing.expectEqual(line, l.lineOf(@intCast(row)));

    try testing.expectEqual(@as(u32, 4), l.beside(2, 1));
    try testing.expectEqual(@as(u32, 5), l.beside(4, 1));
    try testing.expectEqual(@as(u32, 3), l.beside(5, -1));
    try testing.expectEqual(@as(u32, 5), l.beside(0, 9));
    try testing.expectEqual(@as(u32, 0), l.beside(4, -9));
}
