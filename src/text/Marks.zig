//! What an editor draws on ranges of its text: colors, highlights and underlines, as syntax,
//! search matches and problems give them, each a layer of its own. Edits move the marks with the
//! text they are on, so they stay right until whoever made them does so again.

const std = @import("std");
const Color = @import("core").Color;
const Layout = @import("Layout.zig");

const Marks = @This();

/// Drawn in this order, a later one over those before it.
layers: std.ArrayList(Layer) = .empty,

pub const Mark = struct {
    /// Bytes of the text, `end` left out.
    start: u32,
    end: u32,
    color: ?Tint = null,
    background: ?Tint = null,
    /// The background goes from edge to edge of the lines the range is on.
    whole_line: bool = false,
    underline: ?Underline = null,
};

pub const Underline = struct {
    shape: enum { line, dotted, dashed, wavy } = .line,
    /// The text's own when null.
    color: ?Tint = null,
};

/// A color, the look's by its name, or a theme's by its token: `.hex("#c678dd")`, `.danger`,
/// `.tok(tokens.keyword)`.
pub const Tint = union(enum) {
    color: Color,
    named: Color.Name,
    token: u16,

    pub const text: Tint = .{ .named = .text };
    pub const muted: Tint = .{ .named = .muted };
    pub const surface: Tint = .{ .named = .surface };
    pub const border: Tint = .{ .named = .border };
    pub const accent: Tint = .{ .named = .accent };
    pub const danger: Tint = .{ .named = .danger };
    pub const success: Tint = .{ .named = .success };
    pub const warning: Tint = .{ .named = .warning };

    pub fn hex(comptime s: []const u8) Tint {
        return .{ .color = .hex(s) };
    }

    pub fn of(c: Color) Tint {
        return .{ .color = c };
    }

    pub fn tok(token: anytype) Tint {
        return .{ .token = @backingInt(token) };
    }
};

const Layer = struct {
    name: []const u8,
    marks: std.ArrayList(Kept) = .empty,
};

const Kept = struct {
    mark: Mark,
    /// The furthest any up to this one ends, to find those over a place by halves.
    reach: u32,
};

pub fn deinit(self: *Marks, gpa: std.mem.Allocator) void {
    for (self.layers.items) |*l| {
        gpa.free(l.name);
        l.marks.deinit(gpa);
    }
    self.layers.deinit(gpa);
    self.* = .{};
}

/// Makes `marks`, in any order, all of layer `name`; `len` is the text's.
pub fn set(self: *Marks, gpa: std.mem.Allocator, name: []const u8, marks: []const Mark, len: u32) error{OutOfMemory}!void {
    const layer = for (self.layers.items) |*l| {
        if (std.mem.eql(u8, l.name, name)) break l;
    } else blk: {
        if (marks.len == 0) return;
        try self.layers.ensureUnusedCapacity(gpa, 1);
        self.layers.appendAssumeCapacity(.{ .name = try gpa.dupe(u8, name) });
        break :blk &self.layers.items[self.layers.items.len - 1];
    };
    try layer.marks.ensureTotalCapacity(gpa, marks.len);
    layer.marks.clearRetainingCapacity();
    var sorted = true;
    var last: u32 = 0;
    for (marks) |m| {
        var own = m;
        own.end = @min(m.end, len);
        if (own.start >= own.end) continue;
        if (own.start < last) sorted = false;
        last = own.start;
        layer.marks.appendAssumeCapacity(.{ .mark = own, .reach = 0 });
    }
    if (!sorted) std.mem.sort(Kept, layer.marks.items, {}, struct {
        fn lt(_: void, a: Kept, b: Kept) bool {
            return a.mark.start < b.mark.start;
        }
    }.lt);
    measure(layer.marks.items);
}

pub fn clear(self: *Marks) void {
    for (self.layers.items) |*l| l.marks.clearRetainingCapacity();
}

fn measure(kept: []Kept) void {
    var reach: u32 = 0;
    for (kept) |*k| {
        reach = @max(reach, k.mark.end);
        k.reach = reach;
    }
}

/// Follows an edit: at `at`, `added` bytes took the place of `removed`. What is typed at a
/// mark's edge is outside it.
pub fn edited(self: *Marks, at: u32, removed: u32, added: u32) void {
    for (self.layers.items) |*l| {
        var n: usize = 0;
        for (l.marks.items) |k| {
            var m = k.mark;
            m.start = if (m.start >= at + removed) m.start - removed + added else if (m.start > at) at + added else m.start;
            m.end = if (m.end <= at) m.end else if (m.end >= at + removed) m.end - removed + added else at;
            if (m.start >= m.end) continue;
            l.marks.items[n] = .{ .mark = m, .reach = 0 };
            n += 1;
        }
        l.marks.shrinkRetainingCapacity(n);
        measure(l.marks.items);
    }
}

/// The marks of layer `i` that may lie over bytes `[start, end)`; those that do not are to be
/// passed over.
pub fn over(self: *const Marks, i: usize, start: u32, end: u32) []const Kept {
    const all = self.layers.items[i].marks.items;
    const from = std.sort.partitionPoint(Kept, all, start, struct {
        fn f(at: u32, k: Kept) bool {
            return k.reach <= at;
        }
    }.f);
    const to = std.sort.partitionPoint(Kept, all, end, struct {
        fn f(at: u32, k: Kept) bool {
            return k.mark.start < at;
        }
    }.f);
    return all[from..@max(from, to)];
}

/// The color the marks give byte `at`, if any, and the byte that holds up to.
pub fn colorAt(self: *const Marks, at: u32) struct { tint: ?Tint, until: u32 } {
    var tint: ?Tint = null;
    var until: u32 = std.math.maxInt(u32);
    for (self.layers.items, 0..) |l, i| {
        const here = self.over(i, at, at + 1);
        for (here) |k| if (k.mark.end > at) {
            if (k.mark.color) |c| tint = c;
            until = @min(until, k.mark.end);
        };
        const next = @intFromPtr(here.ptr + here.len) - @intFromPtr(l.marks.items.ptr);
        const n = next / @sizeOf(Kept);
        if (n < l.marks.items.len) until = @min(until, l.marks.items[n].mark.start);
    }
    return .{ .tint = tint, .until = until };
}

const testing = std.testing;

test "marks follow edits, and the last one over a byte colors it" {
    const gpa = testing.allocator;
    var m: Marks = .{};
    defer m.deinit(gpa);
    const red: Tint = .hex("#ff0000");
    const blue: Tint = .hex("#0000ff");
    // "let name = other"
    try m.set(gpa, "syntax", &.{ .{ .start = 11, .end = 99, .color = blue }, .{ .start = 0, .end = 3, .color = red }, .{ .start = 5, .end = 5 } }, 16);
    try m.set(gpa, "search", &.{.{ .start = 2, .end = 12, .background = red }}, 16);
    try testing.expectEqual(red, m.colorAt(0).tint.?);
    try testing.expectEqual(@as(u32, 2), m.colorAt(0).until);
    try testing.expectEqual(@as(u32, 3), m.colorAt(2).until);
    try testing.expectEqual(@as(?Tint, null), m.colorAt(3).tint);
    try testing.expectEqual(@as(u32, 11), m.colorAt(3).until);
    try testing.expectEqual(blue, m.colorAt(15).tint.?);
    // Typed at an edge it stays outside; inside, it grows it.
    m.edited(3, 0, 2);
    try testing.expectEqual(@as(?Tint, null), m.colorAt(3).tint);
    m.edited(1, 0, 1);
    try testing.expectEqual(red, m.colorAt(3).tint.?);
    try testing.expectEqual(blue, m.colorAt(14).tint.?);
    // Deleting over its start cuts it, and over all of it takes it.
    m.edited(12, 4, 0);
    try testing.expectEqual(@as(?Tint, null), m.colorAt(11).tint);
    try testing.expectEqual(blue, m.colorAt(12).tint.?);
    m.edited(0, 5, 0);
    try testing.expectEqual(@as(?Tint, null), m.colorAt(0).tint);
    try m.set(gpa, "syntax", &.{}, 5);
    try testing.expectEqual(@as(?Tint, null), m.colorAt(8).tint);
}

test "finding by halves gives what looking at every mark does, through random edits" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(11);
    const r = prng.random();
    var m: Marks = .{};
    defer m.deinit(gpa);
    for (0..60) |_| {
        var list: [40]Mark = undefined;
        for (&list) |*k| {
            const a = r.uintLessThan(u32, 300);
            k.* = .{ .start = a, .end = a + r.uintLessThan(u32, if (r.boolean()) 6 else 80), .color = .{ .token = r.int(u16) } };
        }
        try m.set(gpa, if (r.boolean()) "a" else "b", &list, 300);
        for (0..5) |_| m.edited(r.uintLessThan(u32, 250), r.uintLessThan(u32, 20), r.uintLessThan(u32, 20));
        var at: u32 = 0;
        while (at < 420) {
            const got = m.colorAt(at);
            try testing.expect(got.until > at);
            const to = @min(got.until, 420);
            while (at < to) : (at += 1) {
                var want: ?Tint = null;
                for (m.layers.items) |l| for (l.marks.items) |k| {
                    if (k.mark.start <= at and at < k.mark.end) want = k.mark.color;
                };
                try testing.expectEqual(want, got.tint);
            }
        }
    }
}
