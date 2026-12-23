//! Text that is edited, laid out a paragraph at a time: an edit lays out the paragraphs it
//! touches and moves the others, so typing in a long text costs what typing in a short one
//! does. Lines come out as a `Layout` of the whole text would have them, with its indices and
//! coordinates.
//!
//! A paragraph is what lies between two `\n`, and the text after the last one, empty or not:
//! there is a line for the caret after a final newline.

const std = @import("std");
const Color = @import("core").Color;
const scene_mod = @import("scene");
const Fonts = @import("Fonts.zig");
const Layout = @import("Layout.zig");
const Cache = @import("Cache.zig");

const Paragraphs = @This();

/// Its own, from the first `update` on.
gpa: ?std.mem.Allocator = null,
items: std.ArrayList(Paragraph) = .empty,
/// The text as last laid out, to tell what changed.
text: std.ArrayList(u8) = .empty,
style: Layout.Style = undefined,
wrap: ?f32 = null,
scale: f32 = 1,
/// The widest line, and all of them together.
width: f32 = 0,
height: f32 = 0,
/// How many paragraphs the last `update` laid out.
built: usize = 0,

const Paragraph = struct {
    lines: Layout = .{},
    /// Where it starts: its byte in the text, its first line among all, its top.
    start: u32 = 0,
    row: u32 = 0,
    top: f64 = 0,
};

pub fn deinit(self: *Paragraphs) void {
    self.clear();
    if (self.gpa) |gpa| {
        self.items.deinit(gpa);
        self.text.deinit(gpa);
    }
    self.* = .{};
}

fn clear(self: *Paragraphs) void {
    const gpa = self.gpa orelse return;
    for (self.items.items) |*p| p.lines.deinit(gpa);
    self.items.clearRetainingCapacity();
    self.text.clearRetainingCapacity();
    self.width = 0;
    self.height = 0;
}

/// Lays out `text` in `style`, which keeps newlines, wrapping at `wrap` if the style wraps.
/// Paragraphs that are as they were stay.
pub fn update(self: *Paragraphs, gpa_: std.mem.Allocator, fonts: *Fonts, text: []const u8, style: Layout.Style, wrap: ?f32, scale: f32) !void {
    const gpa = self.gpa orelse gpa_;
    self.gpa = gpa;
    self.built = 0;
    errdefer self.clear();
    const same = self.items.items.len > 0 and self.wrap == wrap and self.scale == scale and Cache.styleEql(self.style, style);
    const old = self.text.items;
    const all = self.items.items;
    var first: usize = 0;
    var last: usize = all.len -| 1;
    if (same) {
        const before = commonStart(old, text);
        if (before == old.len and before == text.len) return;
        const after = commonEnd(old[before..], text[before..]);
        first = self.paragraphAt(@intCast(before));
        last = self.paragraphAt(@intCast(old.len - after));
    }
    self.style = style;
    self.wrap = wrap;
    self.scale = scale;

    const from = if (all.len > 0) all[first].start else 0;
    const past = if (last + 1 < all.len) old.len - (all[last + 1].start - 1) else 0;
    const piece = text[from .. text.len - past];
    const had = if (all.len > 0) last + 1 - first else 0;
    const now = std.mem.count(u8, piece, "\n") + 1;
    if (now > had) {
        const fresh = try self.items.addManyAt(gpa, first + had, now - had);
        @memset(fresh, .{});
    } else if (now < had) {
        for (self.items.items[first + now ..][0 .. had - now]) |*p| p.lines.deinit(gpa);
        self.items.replaceRangeAssumeCapacity(first + now, had - now, &.{});
    }
    var start = from;
    var pieces = std.mem.splitScalar(u8, piece, '\n');
    for (self.items.items[first..][0..now]) |*p| {
        const s = pieces.next().?;
        try p.lines.build(gpa, fonts, s, style, .{ .width = wrap, .scale = scale });
        p.start = start;
        start += @intCast(s.len + 1);
        self.built += 1;
    }
    const grew = @as(i64, @intCast(text.len)) - @as(i64, @intCast(old.len));
    for (self.items.items[first + now ..]) |*p| p.start = @intCast(p.start + grew);
    self.place(first);

    try self.text.ensureTotalCapacity(gpa, text.len);
    self.text.items.len = text.len;
    @memcpy(self.text.items, text);
}

/// Puts the paragraphs from `first` on below those before them.
fn place(self: *Paragraphs, first: usize) void {
    const all = self.items.items;
    var row: u32 = 0;
    var top: f64 = 0;
    if (first > 0) {
        const p = &all[first - 1];
        row = p.row + @as(u32, @intCast(p.lines.lines.items.len));
        top = p.top + p.lines.height;
    }
    for (all[first..]) |*p| {
        p.row = row;
        p.top = top;
        row += @intCast(p.lines.lines.items.len);
        top += p.lines.height;
    }
    self.height = @floatCast(top);
    self.width = 0;
    for (all) |*p| self.width = @max(self.width, p.lines.width);
}

const Word = @Vector(32, u8);

fn commonStart(a: []const u8, b: []const u8) usize {
    const n = @min(a.len, b.len);
    var i: usize = 0;
    while (i + 32 <= n and @reduce(.And, @as(Word, a[i..][0..32].*) == @as(Word, b[i..][0..32].*))) i += 32;
    while (i < n and a[i] == b[i]) i += 1;
    return i;
}

fn commonEnd(a: []const u8, b: []const u8) usize {
    const n = @min(a.len, b.len);
    var i: usize = 0;
    while (i + 32 <= n and @reduce(.And, @as(Word, a[a.len - i - 32 ..][0..32].*) == @as(Word, b[b.len - i - 32 ..][0..32].*))) i += 32;
    while (i < n and a[a.len - 1 - i] == b[b.len - 1 - i]) i += 1;
    return i;
}

fn startsBy(index: u32, p: Paragraph) bool {
    return p.start <= index;
}

fn topsBy(y: f32, p: Paragraph) bool {
    return p.top <= y;
}

/// The paragraph byte `index` is in; its newline counts as its own.
fn paragraphAt(self: *const Paragraphs, index: u32) usize {
    return std.sort.partitionPoint(Paragraph, self.items.items, index, startsBy) -| 1;
}

fn paragraphUnder(self: *const Paragraphs, y: f32) usize {
    return std.sort.partitionPoint(Paragraph, self.items.items, y, topsBy) -| 1;
}

/// How many lines there are.
pub fn rows(self: *const Paragraphs) usize {
    const p = self.items.getLastOrNull() orelse return 0;
    return p.row + p.lines.lines.items.len;
}

/// Line `row` in the whole text's bytes and coordinates; `row` is below `rows()`. Its glyphs
/// are its paragraph's.
pub fn line(self: *const Paragraphs, row: usize) Layout.Line {
    const p = self.withRow(row);
    var l = p.lines.lines.items[row - p.row];
    l.text_start += p.start;
    l.text_end += p.start;
    l.baseline = @floatCast(p.top + l.baseline);
    l.top = @floatCast(p.top + l.top);
    return l;
}

fn withRow(self: *const Paragraphs, row: usize) *const Paragraph {
    const by = struct {
        fn f(r: usize, p: Paragraph) bool {
            return p.row <= r;
        }
    }.f;
    return &self.items.items[std.sort.partitionPoint(Paragraph, self.items.items, row, by) - 1];
}

/// The line the caret before byte `index` is on.
pub fn rowAt(self: *const Paragraphs, index: u32) usize {
    if (self.items.items.len == 0) return 0;
    const p = &self.items.items[self.paragraphAt(index)];
    const lines = p.lines.lines.items;
    var i: usize = 0;
    while (i + 1 < lines.len and lines[i + 1].text_start <= index - p.start) i += 1;
    return p.row + i;
}

/// Where line `row` ends for the caret: before the spaces a soft wrap hangs, so that it stays
/// on the line.
pub fn rowEnd(self: *const Paragraphs, row: usize) u32 {
    const p = self.withRow(row);
    const i = row - p.row;
    const l = p.lines.lines.items[i];
    var e = l.text_end;
    if (i + 1 < p.lines.lines.items.len) {
        while (e > l.text_start and p.lines.text.items[e - 1] == ' ') e -= 1;
    }
    return p.start + e;
}

/// The caret before byte `index`: x and its line's top.
pub fn caret(self: *const Paragraphs, index: u32) [2]f32 {
    if (self.items.items.len == 0) return .{ 0, 0 };
    const p = &self.items.items[self.paragraphAt(index)];
    const at = p.lines.caret(index - p.start);
    return .{ at[0], @floatCast(p.top + at[1]) };
}

/// The byte nearest the point.
pub fn indexAt(self: *const Paragraphs, x: f32, y: f32) u32 {
    if (self.items.items.len == 0) return 0;
    const p = &self.items.items[self.paragraphUnder(y)];
    return p.start + p.lines.indexAt(x, @floatCast(y - p.top));
}

/// The highlight of bytes `start` to `end`, as `Layout.selectionRects`, on the lines between
/// `band[0]` and `band[1]` down.
pub fn selectionRects(self: *const Paragraphs, start: u32, end: u32, band: [2]f32, out: *std.ArrayList(scene_mod.Bounds), gpa: std.mem.Allocator) !void {
    const all = self.items.items;
    if (all.len == 0) return;
    for (all[@max(self.paragraphAt(start), self.paragraphUnder(band[0]))..]) |*p| {
        if (p.start > end or p.top > band[1]) break;
        const len: u32 = @intCast(p.lines.text.items.len);
        const a = start -| p.start;
        if (a > len) continue;
        const from = out.items.len;
        try p.lines.selectionRects(a, @min(end - p.start, len), end - p.start > len, out, gpa);
        for (out.items[from..]) |*r| r.y = @floatCast(p.top + r.y);
    }
}

/// Draws the lines that show, the text's top-left at `origin`, in `color`.
pub fn draw(self: *const Paragraphs, fonts: *Fonts, scene: *scene_mod.Scene, gpa: std.mem.Allocator, atlas: scene_mod.Atlas, origin: [2]f32, color: Color) !void {
    const all = self.items.items;
    const seen = scene.visibleLocal() orelse return;
    if (all.len == 0) return;
    // Glyphs reach out of their lines a little.
    const from = self.paragraphUnder(seen.y - origin[1]) -| 2;
    const to = @min(all.len, self.paragraphUnder(seen.y + seen.h - origin[1]) + 3);
    for (all[from..to]) |*p| try p.lines.draw(fonts, scene, gpa, atlas, .{ origin[0], @floatCast(origin[1] + p.top) }, color);
}

const testing = std.testing;

test "paragraphs lay out as the whole text does, whatever is edited, and only those touched" {
    const gpa = testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const font = try fonts.font(try fonts.addFamily("Outfit", @import("bundled_fonts").outfit), 400);
    var prng: std.Random.DefaultPrng = .init(7);
    const r = prng.random();
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    var parts: Paragraphs = .{};
    defer parts.deinit();
    var whole: Layout = .{};
    defer whole.deinit(gpa);
    const pieces = [_][]const u8{ "\n", "\n\n", "a", "word ", "  ", "two words", "\u{e9}", "\r\n", "x\ny", "a long run of words that wraps " };
    for (0..600) |n| {
        const len = text.items.len;
        const at = if (len == 0) 0 else r.uintLessThan(usize, len + 1);
        const cut = @min(len - at, if (r.boolean()) 0 else r.uintLessThan(usize, 12));
        try text.replaceRange(gpa, at, cut, if (r.uintLessThan(u8, 3) == 0) "" else pieces[r.uintLessThan(usize, pieces.len)]);
        // Cutting may leave half a character, which a field never has.
        if (!std.unicode.utf8ValidateSlice(text.items)) for (text.items) |*c| {
            if (c.* >= 0x80) c.* = '.';
        };
        const style: Layout.Style = .{ .font = font, .size = 14, .line_height = .{ .factor = 1.3 }, .white_space = if (n % 200 < 150) .pre_wrap else .pre };
        const wrap: f32 = if (n % 100 < 70) 90 else 140;
        try parts.update(gpa, &fonts, text.items, style, wrap, 1.5);
        // The whole text's last newline has a line after it only with something on it.
        const ends = text.items.len > 0 and text.items[text.items.len - 1] == '\n';
        if (ends) try text.append(gpa, ' ');
        defer if (ends) {
            _ = text.pop();
        };
        try whole.build(gpa, &fonts, text.items, style, .{ .width = wrap, .scale = 1.5 });

        try testing.expectEqual(whole.lines.items.len, parts.rows());
        try testing.expectApproxEqAbs(whole.height, parts.height, 0.01);
        for (whole.lines.items, 0..) |want, i| {
            const got = parts.line(i);
            const last = ends and i + 1 == whole.lines.items.len;
            try testing.expectEqual(want.text_start, got.text_start);
            if (!last) try testing.expectEqual(want.text_end, got.text_end);
            if (!last) try testing.expectApproxEqAbs(want.width, got.width, 0.01);
            try testing.expectApproxEqAbs(want.top, got.top, 0.01);
            try testing.expectApproxEqAbs(want.baseline, got.baseline, 0.01);
        }
        const size = text.items.len - @intFromBool(ends);
        for (0..size + 1) |i| {
            const want = whole.caret(@intCast(i));
            const got = parts.caret(@intCast(i));
            try testing.expectApproxEqAbs(want[0], got[0], 0.01);
            try testing.expectApproxEqAbs(want[1], got[1], 0.01);
        }
        const p = [2]f32{ r.float(f32) * 150, r.float(f32) * (whole.height + 20) };
        try testing.expectEqual(@min(whole.indexAt(p[0], p[1]), size), parts.indexAt(p[0], p[1]));

        const a: u32 = @intCast(r.uintLessThan(usize, size + 1));
        const b: u32 = @intCast(r.uintLessThan(usize, size + 1));
        var want: std.ArrayList(scene_mod.Bounds) = .empty;
        defer want.deinit(gpa);
        var got: std.ArrayList(scene_mod.Bounds) = .empty;
        defer got.deinit(gpa);
        try whole.selectionRects(@min(a, b), @max(a, b), false, &want, gpa);
        try parts.selectionRects(@min(a, b), @max(a, b), .{ 0, std.math.floatMax(f32) }, &got, gpa);
        try testing.expectEqual(want.items.len, got.items.len);
        for (want.items, got.items) |w, g| {
            try testing.expectApproxEqAbs(w.x, g.x, 0.01);
            try testing.expectApproxEqAbs(w.y, g.y, 0.01);
            try testing.expectApproxEqAbs(w.w, g.w, 0.01);
        }
    }

    text.clearRetainingCapacity();
    for (0..500) |i| try text.print(gpa, "line {d}\n", .{i});
    const style: Layout.Style = .{ .font = font, .size = 14, .white_space = .pre_wrap };
    try parts.update(gpa, &fonts, text.items, style, 200, 1);
    try testing.expectEqual(@as(usize, 501), parts.rows());
    try text.insertSlice(gpa, 100, "x");
    try parts.update(gpa, &fonts, text.items, style, 200, 1);
    try testing.expectEqual(@as(usize, 1), parts.built);
    try parts.update(gpa, &fonts, text.items, style, 200, 1);
    try testing.expectEqual(@as(usize, 0), parts.built);
}
