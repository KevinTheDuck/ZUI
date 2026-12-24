//! A list that builds only the rows in view: the heights of its rows, the ones it built, and
//! the row its view is anchored to. The view builds rows `first` to `end` between two spacers
//! standing for the rest; layout measures those rows, keeps the anchor row where it was when
//! rows above it turn out taller or shorter than guessed, and asks the view for other rows
//! once the box scrolls past the ones it has.
//!
//! Heights sit in a Fenwick tree, so the row at an offset and the offset of a row take
//! O(log n) for any number of rows.

const std = @import("std");

const Virtual = @This();

gpa: std.mem.Allocator,
/// How many rows the list has.
count: u32 = 0,
/// How tall a row not yet measured is taken to be.
estimate: f32 = 32,
/// Every row is `estimate` tall: none are measured and nothing is kept per row.
uniform: bool = false,
/// How far past the box rows are built, as a share of its height on each side.
overscan: f32 = 0.5,
/// Each row's height once measured; null until then.
measured: std.ArrayList(?f32) = .empty,
/// The Fenwick tree over each row's height, measured or estimated.
sums: std.ArrayList(f64) = .empty,
/// The rows the view built at its last render.
first: u32 = 0,
end: u32 = 0,
/// The view that builds the rows, to render again for others.
view: u64 = 0,
/// The row at the top of the box at the last layout, and its offset then.
anchor: ?Anchor = null,
/// Which way it scrolls: 1 down, 0 across. Heights are widths across.
axis: u1 = 1,
/// The width of the content now, and the one the rows were built and measured at; 0 before the
/// first layout.
room: f32 = 0,
width: f32 = 0,
/// How many rows go side by side, when that is as many as fit.
fit: ?Fit = null,
/// With groups, the parts of the ones the rows built are in; empty without.
sections: std.ArrayList(Section) = .empty,
/// How far the rows start into the scrolled content, past the box's padding.
lead: f32 = 0,
/// The box's first child is no row but stays over them, and covers this much of the box.
head: ?f32 = null,

pub const Anchor = struct { index: u32, top: f64 };

/// A group's box: row `header`, a spacer, rows `first` to `end`, and a spacer.
pub const Section = struct { header: u32, first: u32, end: u32 };

pub const Fit = struct {
    least: f32,
    gap: f32,
    built: u32 = 1,

    pub fn in(f: Fit, width: f32) u32 {
        const n = @floor((width + f.gap) / @max(1, f.least + f.gap));
        return @intFromFloat(std.math.clamp(n, 1, 10_000));
    }
};

pub fn init(gpa: std.mem.Allocator) Virtual {
    return .{ .gpa = gpa };
}

pub fn deinit(self: *Virtual) void {
    self.measured.deinit(self.gpa);
    self.sums.deinit(self.gpa);
    self.sections.deinit(self.gpa);
}

/// Sets how many rows there are, as rows added or taken away at the end.
pub fn setCount(self: *Virtual, n: u32) error{OutOfMemory}!void {
    if (n == self.count) return;
    if (n > self.count) return self.splice(self.count, 0, n - self.count);
    return self.splice(n, self.count - n, 0);
}

/// Replaces `removed` rows from `at` with `added` new ones, which are not measured yet. The
/// anchor row keeps its place on screen, as a chat keeps its messages still when older ones
/// load above them.
pub fn splice(self: *Virtual, at: u32, removed: u32, added: u32) error{OutOfMemory}!void {
    std.debug.assert(at <= self.count and removed <= self.count - at);
    const n = std.math.cast(u32, @as(u64, self.count - removed) + added) orelse return error.OutOfMemory;
    // What can fail first: the count and the anchor change only once the heights have room.
    if (!self.uniform) {
        try self.sums.ensureTotalCapacity(self.gpa, n);
        const fresh = try self.gpa.alloc(?f32, added);
        defer self.gpa.free(fresh);
        @memset(fresh, null);
        try self.measured.replaceRange(self.gpa, at, removed, fresh);
    }
    self.count = n;
    if (self.anchor) |*a| {
        if (a.index >= at and a.index - at >= removed) {
            a.index = a.index - removed + added;
        } else if (a.index >= at) {
            self.anchor = null;
        }
    }
    if (!self.uniform) self.rebuild();
}

/// Forgets every measured height, as after the rows' width or font changed.
pub fn forget(self: *Virtual) void {
    if (self.uniform) return;
    @memset(self.measured.items, null);
    self.rebuild();
}

/// Sums the heights again, after `measured` was written to.
pub fn rebuild(self: *Virtual) void {
    self.sums.items.len = self.count;
    for (self.sums.items, self.measured.items) |*s, m| s.* = m orelse self.estimate;
    // Each node adds itself to its parent: O(n).
    for (0..self.count) |i| {
        const p = i | (i + 1);
        if (p < self.count) self.sums.items[p] += self.sums.items[i];
    }
}

/// The height of row `i`.
pub fn height(self: *const Virtual, i: u32) f32 {
    if (self.uniform) return self.estimate;
    return self.measured.items[i] orelse self.estimate;
}

/// The offset of row `i`'s top: the sum of the heights of the rows above it.
pub fn top(self: *const Virtual, i: u32) f64 {
    if (self.uniform) return @as(f64, @floatFromInt(i)) * self.estimate;
    var sum: f64 = 0;
    var k = i;
    while (k > 0) {
        sum += self.sums.items[k - 1];
        k &= k - 1;
    }
    return sum;
}

pub fn total(self: *const Virtual) f64 {
    return self.top(self.count);
}

/// The row at offset `y`: the last whose top is at or above it.
pub fn indexAt(self: *const Virtual, y: f64) u32 {
    if (self.count == 0) return 0;
    if (self.uniform) {
        if (self.estimate <= 0) return 0;
        const i: u32 = @intFromFloat(std.math.clamp(@floor(y / self.estimate), 0, @as(f64, @floatFromInt(self.count - 1))));
        return i;
    }
    // Walks down the tree from its highest power of two, as Fenwick search does.
    var pos: u32 = 0;
    var left = y;
    var step: u32 = std.math.floorPowerOfTwo(u32, self.count);
    while (step > 0) : (step >>= 1) {
        const next = pos + step;
        if (next <= self.count and self.sums.items[next - 1] <= left) {
            pos = next;
            left -= self.sums.items[next - 1];
        }
    }
    return @min(pos, self.count - 1);
}

/// Records row `i`'s height as laid out; whether it differs from what was taken.
pub fn measure(self: *Virtual, i: u32, h: f32) bool {
    if (self.uniform or i >= self.count) return false;
    const was = self.height(i);
    if (self.measured.items[i] != null and @abs(was - h) < 0.01) return false;
    self.measured.items[i] = h;
    var k = i;
    const d: f64 = h - was;
    while (k < self.count) : (k |= k + 1) self.sums.items[k] += d;
    return @abs(d) >= 0.01;
}

/// The rows to build for a box `client` tall scrolled to `offset`: those in it and
/// `overscan` of its height past each side.
pub fn rangeFor(self: *const Virtual, offset: f32, client: f32) [2]u32 {
    if (self.count == 0) return .{ 0, 0 };
    const pad = client * self.overscan;
    var a = self.indexAt(@max(0, offset - pad));
    const b = self.indexAt(offset + client + pad);
    // Rows of no height just above the first may yet grow: keep some, so they are measured.
    if (!self.uniform) for (0..32) |_| {
        if (a == 0 or self.height(a - 1) > 0) break;
        a -= 1;
    };
    return .{ a, b + 1 };
}

/// Whether the rows were built for another width than there is now, which they may wrap
/// otherwise at, or fit more or fewer in.
pub fn rewraps(self: *const Virtual) bool {
    if (self.room <= 0) return false;
    if (self.fit) |f| if (f.in(self.room) != f.built) return true;
    return !self.uniform and self.width > 0 and @abs(self.room - self.width) > 0.5;
}

/// Whether the rows built cover the box at `offset`.
pub fn covers(self: *const Virtual, offset: f32, client: f32) bool {
    if (self.count == 0) return self.first == 0 and self.end == 0;
    const a = self.indexAt(@max(0, offset));
    const b = self.indexAt(offset + @max(client, 1) - 0.01);
    return a >= self.first and b < self.end;
}

/// How far the anchor row moved since the last layout, as the heights above it changed; then
/// anchors to the row at `offset` less that.
pub fn reanchor(self: *Virtual, offset: f32) f32 {
    var moved: f32 = 0;
    if (self.anchor) |a| if (a.index < self.count) {
        moved = @floatCast(self.top(a.index) - a.top);
    };
    const at = @max(0, offset + moved);
    const i = self.indexAt(at);
    self.anchor = if (self.count > 0) .{ .index = i, .top = self.top(i) } else null;
    return moved;
}

const testing = std.testing;

test "heights sum to offsets, and an offset finds its row" {
    var v: Virtual = .init(testing.allocator);
    defer v.deinit();
    v.estimate = 10;
    try v.setCount(5);
    try testing.expectEqual(@as(f64, 50), v.total());
    try testing.expect(v.measure(1, 30));
    try testing.expect(!v.measure(1, 30));
    try testing.expectEqual(@as(f64, 10), v.top(1));
    try testing.expectEqual(@as(f64, 40), v.top(2));
    try testing.expectEqual(@as(u32, 0), v.indexAt(9.9));
    try testing.expectEqual(@as(u32, 1), v.indexAt(10));
    try testing.expectEqual(@as(u32, 1), v.indexAt(39));
    try testing.expectEqual(@as(u32, 2), v.indexAt(40));
    try testing.expectEqual(@as(u32, 4), v.indexAt(1000));
    try testing.expectEqual(@as(f64, 70), v.total());
}

test "a million rows find their place quickly, uniform or measured" {
    var v: Virtual = .init(testing.allocator);
    defer v.deinit();
    v.estimate = 20;
    try v.setCount(1_000_000);
    try testing.expectEqual(@as(u32, 500_000), v.indexAt(10_000_000));
    _ = v.measure(0, 120);
    try testing.expectEqual(@as(u32, 499_995), v.indexAt(10_000_000));
    var u: Virtual = .{ .gpa = testing.allocator, .uniform = true, .estimate = 20 };
    defer u.deinit();
    try u.setCount(1_000_000);
    try testing.expectEqual(@as(u32, 500_000), u.indexAt(10_000_000));
    try testing.expectEqual(@as(f64, 20_000_000), u.total());
}

test "rows built cover the box with some to spare" {
    var v: Virtual = .{ .gpa = testing.allocator, .uniform = true, .estimate = 10 };
    defer v.deinit();
    try v.setCount(100);
    const r = v.rangeFor(200, 100);
    try testing.expectEqual([2]u32{ 15, 36 }, r);
    v.first = r[0];
    v.end = r[1];
    try testing.expect(v.covers(200, 100));
    try testing.expect(v.covers(250, 100));
    try testing.expect(!v.covers(300, 100));
    try testing.expect(!v.covers(140, 100));
}

test "the anchor row stays put as rows above it are measured, or added above it" {
    var v: Virtual = .init(testing.allocator);
    defer v.deinit();
    v.estimate = 10;
    try v.setCount(10);
    try testing.expectEqual(@as(f32, 0), v.reanchor(55));
    try testing.expectEqual(@as(u32, 5), v.anchor.?.index);
    // Row 3 is 30 tall, not 10: row 5 is 20 further down.
    _ = v.measure(3, 30);
    try testing.expectEqual(@as(f32, 20), v.reanchor(55));
    try testing.expectEqual(@as(u32, 5), v.anchor.?.index);
    // Four rows come in above: it moves down by their 40.
    try v.splice(0, 0, 4);
    try testing.expectEqual(@as(u32, 9), v.anchor.?.index);
    try testing.expectEqual(@as(f32, 40), v.reanchor(75));
    try testing.expectEqual(@as(u32, 9), v.anchor.?.index);
}

test "a splice that runs out of memory or past what counts changes nothing" {
    var failing: std.testing.FailingAllocator = .init(std.testing.allocator, .{});
    var v: Virtual = .init(failing.allocator());
    defer v.deinit();
    try v.setCount(4);
    v.anchor = .{ .index = 3, .top = 96 };
    for (0..3) |n| {
        failing.fail_index = failing.alloc_index + n;
        if (v.splice(0, 0, 4000)) |_| {
            try v.splice(0, 4000, 0);
        } else |_| {}
        failing.fail_index = std.math.maxInt(usize);
        try std.testing.expectEqual(@as(u32, 4), v.count);
        try std.testing.expectEqual(@as(usize, 4), v.measured.items.len);
        try std.testing.expectEqual(@as(u32, 3), v.anchor.?.index);
        try std.testing.expectEqual(@as(f64, 128), v.total());
    }
    var u: Virtual = .{ .gpa = std.testing.allocator, .uniform = true };
    try u.setCount(std.math.maxInt(u32));
    try std.testing.expectError(error.OutOfMemory, u.splice(0, 0, 1));
    u.forget();
    try std.testing.expectEqual(std.math.maxInt(u32), u.count);
}

test "rows of no height at the start stay in the rows built, and small changes do not add up" {
    var v: Virtual = .init(std.testing.allocator);
    defer v.deinit();
    try v.setCount(10);
    for (0..3) |i| _ = v.measure(@intCast(i), 0);
    try std.testing.expectEqual(@as(u32, 0), v.rangeFor(0, 100)[0]);
    _ = v.measure(5, 20);
    for (0..1000) |i| _ = v.measure(5, 20 + 0.005 * @as(f32, @floatFromInt(i % 2)));
    try std.testing.expectApproxEqAbs(v.height(5), v.top(6) - v.top(5), 0.001);
}
