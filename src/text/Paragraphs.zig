//! Text that is edited, laid out a paragraph at a time: an edit lays out the paragraphs it
//! touches and moves the others, so typing in a long text costs what typing in a short one
//! does. Lines come out as a `Layout` of the whole text would have them, with its indices and
//! coordinates. A long text is laid out where it shows; the rest is measured bit by bit and
//! taken to be about as tall as it is long until then.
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
fonts: *Fonts = undefined,
items: std.ArrayList(Paragraph) = .empty,
/// The text as last laid out, to tell what changed.
text: std.ArrayList(u8) = .empty,
style: Layout.Style = undefined,
wrap: ?f32 = null,
scale: f32 = 1,
/// Where its lines go: as `align` puts them in `room`.
room: f32 = 0,
alignment: Layout.Align = .left,
/// The widest line known, and all of them together.
width: f32 = 0,
height: f32 = 0,
/// How many paragraphs the last `update` laid out.
built: usize = 0,
/// How many are taken to be as tall as `guess` says, and where to go on measuring them from.
guessed: usize = 0,
next: usize = 0,
/// How many hold their lines.
laid: usize = 0,
guess: Guess = .{},
/// What measuring one lays out in.
scratch: Layout = .{},

const Paragraph = struct {
    /// Apart, as every edit goes through the paragraphs and few have lines.
    lines: ?*Layout = null,
    /// Guessed at, measured, or measured with its lines kept.
    known: enum { guessed, measured, laid } = .guessed,
    /// Where it starts: its byte in the text, its first line among all, its top.
    start: u32 = 0,
    row: u32 = 0,
    top: f64 = 0,
    rows: u32 = 1,
    width: f32 = 0,
    height: f32 = 0,
};

/// A line's height and a byte's advance, about.
const Guess = struct { line: f32 = 0, advance: f32 = 0 };

/// What `update` lays out at once of a text it may leave for later, in bytes.
const at_once = 32 << 10;
/// Past this many, those out of sight let go of their lines, which are laid out again when asked
/// for.
const kept = 2048;

const none: Layout = .{};

pub fn deinit(self: *Paragraphs) void {
    self.clear();
    if (self.gpa) |gpa| {
        self.items.deinit(gpa);
        self.text.deinit(gpa);
        self.scratch.deinit(gpa);
    }
    self.* = .{};
}

fn clear(self: *Paragraphs) void {
    const gpa = self.gpa orelse return;
    for (self.items.items) |*p| dropLines(gpa, p);
    self.items.clearRetainingCapacity();
    self.text.clearRetainingCapacity();
    self.width = 0;
    self.height = 0;
    self.guessed = 0;
    self.laid = 0;
}

/// Whether all of the text is laid out or measured, or `later` leaves a long one to be as it
/// comes into view and by `show`, its height a guess until then.
pub const When = enum { now, later };

/// Lays out `text` in `style`, which keeps newlines, wrapping at `wrap` if the style wraps.
/// Paragraphs that are as they were stay.
pub fn update(self: *Paragraphs, gpa_: std.mem.Allocator, fonts: *Fonts, text: []const u8, style: Layout.Style, wrap: ?f32, scale: f32, when: When) !void {
    const gpa = self.gpa orelse gpa_;
    self.gpa = gpa;
    self.fonts = fonts;
    self.built = 0;
    errdefer self.clear();
    const same = self.items.items.len > 0 and self.wrap == wrap and self.scale == scale and Cache.styleEql(self.style, style);
    const old_len = self.text.items.len;
    const all = self.items.items;
    var first: usize = 0;
    var last: usize = all.len -| 1;
    if (same) {
        const old = self.text.items;
        const before = commonStart(old, text);
        if (before == old.len and before == text.len) {
            if (when == .now) while (try self.measure(std.math.maxInt(usize))) {};
            return;
        }
        const after = commonEnd(old[before..], text[before..]);
        first = self.paragraphAt(@intCast(before));
        last = self.paragraphAt(@intCast(old.len - after));
    }
    self.style = style;
    self.wrap = wrap;
    self.scale = scale;
    if (!same) {
        const sample = "the quick brown fox jumps over";
        try self.scratch.build(gpa, fonts, sample, style, .{ .scale = scale });
        self.guess = .{ .line = self.scratch.height, .advance = self.scratch.width / sample.len };
    }

    const from = if (all.len > 0) all[first].start else 0;
    const past = if (last + 1 < all.len) old_len - (all[last + 1].start - 1) else 0;
    const piece = text[from .. text.len - past];
    const had = if (all.len > 0) last + 1 - first else 0;
    const now = std.mem.count(u8, piece, "\n") + 1;
    const was: ?Span = if (now == had) spanOf(all[first..][0..now]) else null;
    try self.text.ensureTotalCapacity(gpa, text.len);
    if (now > had) {
        const fresh = try self.items.addManyAt(gpa, first + had, now - had);
        @memset(fresh, .{});
        self.guessed += now - had;
    } else if (now < had) {
        for (self.items.items[first + now ..][0 .. had - now]) |*p| {
            self.uncount(p);
            dropLines(gpa, p);
        }
        self.items.replaceRangeAssumeCapacity(first + now, had - now, &.{});
    }
    self.text.items.len = text.len;
    @memcpy(self.text.items, text);

    var start = from;
    var spent: usize = 0;
    var pieces = std.mem.splitScalar(u8, piece, '\n');
    for (self.items.items[first..][0..now], first..) |*p, i| {
        const len = pieces.next().?.len;
        p.start = start;
        start += @intCast(len + 1);
        self.uncount(p);
        p.known = .guessed;
        self.guessed += 1;
        if (when == .now or spent < at_once) {
            // Where the next one starts tells `textOf` where this one ends.
            if (i + 1 < self.items.items.len) self.items.items[i + 1].start = start;
            if (self.laid < kept) try self.lay(p, len) else try self.gauge(p, len);
        } else {
            p.width = 0;
            p.rows = if (wrap) |w| (if (style.white_space.wraps() and w > 0) @intFromFloat(std.math.clamp(@ceil(@as(f32, @floatFromInt(len)) * self.guess.advance / w), 1, 1 << 24)) else 1) else 1;
            p.height = self.guess.line * @as(f32, @floatFromInt(p.rows));
        }
        spent += len + 1;
    }
    const grew = @as(i64, @intCast(text.len)) - @as(i64, @intCast(old_len));
    if (first + now < self.items.items.len) {
        self.items.items[first + now].start = start;
        for (self.items.items[first + now + 1 ..]) |*p| p.start = @intCast(p.start + grew);
    }
    // An edit within its lines moves none of the others.
    const is = spanOf(self.items.items[first..][0..now]);
    if (was != null and was.?.rows == is.rows and was.?.height == is.height and (is.width >= self.width or was.?.width < self.width)) {
        self.width = @max(self.width, is.width);
        _ = self.stack(first, first + now);
    } else self.place(first);
    self.next = @min(self.next, first);
}

const Span = struct { rows: u32 = 0, height: f64 = 0, width: f32 = 0 };

fn spanOf(all: []const Paragraph) Span {
    var s: Span = .{};
    for (all) |p| s = .{ .rows = s.rows + p.rows, .height = s.height + p.height, .width = @max(s.width, p.width) };
    return s;
}

fn uncount(self: *Paragraphs, p: *const Paragraph) void {
    switch (p.known) {
        .guessed => self.guessed -= 1,
        .measured => {},
        .laid => self.laid -= 1,
    }
}

/// Lays `p`, `len` bytes long, out and keeps its lines.
fn lay(self: *Paragraphs, p: *Paragraph, len: usize) !void {
    const gpa = self.gpa.?;
    const lines = p.lines orelse blk: {
        const new = try gpa.create(Layout);
        new.* = .{};
        p.lines = new;
        break :blk new;
    };
    try lines.build(gpa, self.fonts, self.text.items[p.start..][0..len], self.style, .{ .width = self.wrap, .scale = self.scale });
    self.uncount(p);
    p.known = .laid;
    self.laid += 1;
    self.built += 1;
    p.rows = @intCast(lines.lines.items.len);
    p.width = lines.width;
    p.height = lines.height;
}

fn dropLines(gpa: std.mem.Allocator, p: *Paragraph) void {
    const lines = p.lines orelse return;
    lines.deinit(gpa);
    gpa.destroy(lines);
    p.lines = null;
}

/// Measures `p`, keeping no lines.
fn gauge(self: *Paragraphs, p: *Paragraph, len: usize) !void {
    try self.scratch.build(self.gpa.?, self.fonts, self.text.items[p.start..][0..len], self.style, .{ .width = self.wrap, .scale = self.scale });
    self.uncount(p);
    p.known = .measured;
    self.built += 1;
    p.rows = @intCast(self.scratch.lines.items.len);
    p.width = self.scratch.width;
    p.height = self.scratch.height;
}

fn lenOf(self: *const Paragraphs, i: usize) usize {
    const all = self.items.items;
    const end = if (i + 1 < all.len) all[i + 1].start - 1 else self.text.items.len;
    return end - all[i].start;
}

/// Measures about `bytes` more of the paragraphs guessed at; whether any are left.
fn measure(self: *Paragraphs, bytes: usize) !bool {
    if (self.guessed == 0) return false;
    const all = self.items.items;
    var spent: usize = 0;
    var changed = all.len;
    while (self.guessed > 0 and spent < bytes) {
        if (self.next >= all.len) self.next = 0;
        const p = &all[self.next];
        if (p.known == .guessed) {
            const len = self.lenOf(self.next);
            try self.gauge(p, len);
            changed = @min(changed, self.next);
            spent += len + 1;
        }
        self.next += 1;
    }
    if (changed < all.len) self.place(changed);
    return self.guessed > 0;
}

/// Readies what is `y` to `y + h` down for drawing, and measures about `bytes` more elsewhere:
/// where `y` is now that heights are known, so that what is there stays put, and whether there
/// is more to measure.
pub fn show(self: *Paragraphs, y: f32, h: f32, bytes: usize) !struct { y: f32, more: bool } {
    if (self.items.items.len == 0) return .{ .y = y, .more = false };
    const all = self.items.items;
    const top = self.paragraphUnder(y);
    const was = all[top].top;
    const into = y - @as(f32, @floatCast(all[top].top));
    const more = try self.measure(bytes);
    // Glyphs reach out of their lines a little.
    const from = top -| 2;
    var i = from;
    var room = h + self.guess.line * 3;
    var changed = false;
    while (i < all.len and room > 0) : (i += 1) {
        const p = &all[i];
        const before = .{ p.rows, p.height };
        if (p.known != .laid) try self.lay(p, self.lenOf(i));
        if (before[0] != p.rows or before[1] != p.height) changed = true;
        if (i == top) room -= p.height - @min(into, p.height) else if (i > top) room -= p.height;
    }
    if (changed) self.place(from);
    if (self.laid > kept) for (all, 0..) |*p, n| {
        if (p.known != .laid or (n >= from and n < i)) continue;
        dropLines(self.gpa.?, p);
        p.known = .measured;
        self.laid -= 1;
    };
    return .{ .y = if (all[top].top == was and into <= all[top].height) y else @floatCast(all[top].top + @min(into, all[top].height)), .more = more };
}

/// Paragraph `i`'s lines, laid out if they are not; none when that fails.
fn linesOf(self: *Paragraphs, i: usize) *const Layout {
    const p = &self.items.items[i];
    if (p.known != .laid) {
        const before = .{ p.rows, p.height };
        self.lay(p, self.lenOf(i)) catch return &none;
        if (before[0] != p.rows or before[1] != p.height) self.place(i);
    }
    return p.lines.?;
}

/// Puts the paragraphs from `first` on below those before them.
fn place(self: *Paragraphs, first: usize) void {
    const all = self.items.items;
    self.height = @floatCast(self.stack(first, all.len));
    self.width = 0;
    for (all) |*p| self.width = @max(self.width, p.width);
}

/// Puts those from `first` to `end` on below one another, and returns where they end.
fn stack(self: *Paragraphs, first: usize, end: usize) f64 {
    const all = self.items.items;
    var row: u32 = 0;
    var top: f64 = 0;
    if (first > 0) {
        const p = &all[first - 1];
        row = p.row + p.rows;
        top = p.top + p.height;
    }
    for (all[first..end]) |*p| {
        p.row = row;
        p.top = top;
        row += p.rows;
        top += p.height;
    }
    return top;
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
    return p.row + p.rows;
}

/// How many paragraphs there are, and the one byte `index` is in.
pub fn count(self: *const Paragraphs) usize {
    return self.items.items.len;
}

pub fn numberOf(self: *const Paragraphs, index: u32) usize {
    return if (self.items.items.len == 0) 0 else self.paragraphAt(index);
}

/// Where paragraph `i` starts, and how long it is without its newline.
pub fn extentOf(self: *const Paragraphs, i: usize) struct { start: u32, len: u32 } {
    if (i >= self.items.items.len) return .{ .start = 0, .len = 0 };
    return .{ .start = self.items.items[i].start, .len = @intCast(self.lenOf(i)) };
}

/// Whether all of it is measured.
pub fn measured(self: *const Paragraphs) bool {
    return self.guessed == 0;
}

/// How tall paragraph `i` is, as far as it is known.
pub fn heightOf(self: *const Paragraphs, i: usize) f32 {
    return self.items.items[i].height;
}

/// The paragraph `y` down.
pub fn numberAt(self: *const Paragraphs, y: f32) usize {
    return if (self.items.items.len == 0) 0 else self.paragraphUnder(y);
}

/// The top of paragraph `i` and the height of its first line.
pub fn headOf(self: *Paragraphs, i: usize) struct { y: f32, h: f32 } {
    const lines = self.linesOf(i).lines.items;
    const p = &self.items.items[i];
    return .{ .y = @floatCast(p.top), .h = if (lines.len > 0) lines[0].height else p.height };
}

/// Line `row` in the whole text's bytes and coordinates; `row` is below `rows()`. Its glyphs
/// are its paragraph's.
pub fn line(self: *Paragraphs, row: usize) Layout.Line {
    const i = self.withRow(row);
    const lines = self.linesOf(i).lines.items;
    const p = &self.items.items[i];
    if (lines.len == 0) return .{ .glyph_start = 0, .glyph_end = 0, .text_start = p.start, .text_end = p.start, .width = 0, .top = @floatCast(p.top), .baseline = @floatCast(p.top), .height = p.height };
    var l = lines[@min(row - p.row, lines.len - 1)];
    l.text_start += p.start;
    l.text_end += p.start;
    l.baseline = @floatCast(p.top + l.baseline);
    l.top = @floatCast(p.top + l.top);
    return l;
}

fn withRow(self: *const Paragraphs, row: usize) usize {
    const by = struct {
        fn f(r: usize, p: Paragraph) bool {
            return p.row <= r;
        }
    }.f;
    return std.sort.partitionPoint(Paragraph, self.items.items, row, by) - 1;
}

/// The line the caret before byte `index` is on.
pub fn rowAt(self: *Paragraphs, index: u32) usize {
    if (self.items.items.len == 0) return 0;
    const at = self.paragraphAt(index);
    const lines = self.linesOf(at).lines.items;
    const p = &self.items.items[at];
    var i: usize = 0;
    while (i + 1 < lines.len and lines[i + 1].text_start <= index - p.start) i += 1;
    return p.row + i;
}

/// Where line `row` ends for the caret: before the spaces a soft wrap hangs, so that it stays
/// on the line.
pub fn rowEnd(self: *Paragraphs, row: usize) u32 {
    const at = self.withRow(row);
    const laid = self.linesOf(at);
    const p = &self.items.items[at];
    if (laid.lines.items.len == 0) return p.start;
    const i = @min(row - p.row, laid.lines.items.len - 1);
    const l = laid.lines.items[i];
    var e = l.text_end;
    if (i + 1 < laid.lines.items.len) {
        while (e > l.text_start and laid.text.items[e - 1] == ' ') e -= 1;
    }
    return p.start + e;
}

/// The caret before byte `index`: x and its line's top.
pub fn caret(self: *Paragraphs, index: u32) [2]f32 {
    if (self.items.items.len == 0) return .{ 0, 0 };
    const i = self.paragraphAt(index);
    const laid = self.linesOf(i);
    const p = &self.items.items[i];
    const at = laid.caretAligned(index - p.start, self.room, self.alignment);
    return .{ at[0], @floatCast(p.top + at[1]) };
}

/// The byte nearest the point.
pub fn indexAt(self: *Paragraphs, x: f32, y: f32) u32 {
    if (self.items.items.len == 0) return 0;
    const i = self.paragraphUnder(y);
    const laid = self.linesOf(i);
    const p = &self.items.items[i];
    return p.start + laid.indexAtAligned(x, @floatCast(y - p.top), self.room, self.alignment);
}

/// Where the caret goes to the right or the left on its line, as `Layout.beside`.
pub fn beside(self: *Paragraphs, index: u32, right: bool) ?u32 {
    if (self.items.items.len == 0) return null;
    const i = self.paragraphAt(index);
    const to = self.linesOf(i).beside(index - self.items.items[i].start, right) orelse return null;
    return self.items.items[i].start + to;
}

/// Whether the paragraph of byte `index` runs from right to left.
pub fn rtlAt(self: *Paragraphs, index: u32) bool {
    if (self.items.items.len == 0) return false;
    const i = self.paragraphAt(index);
    return self.linesOf(i).rtlAt(index - self.items.items[i].start);
}

/// The highlight of bytes `start` to `end`, as `Layout.selectionRects`, on the lines between
/// `band[0]` and `band[1]` down.
pub fn selectionRects(self: *Paragraphs, start: u32, end: u32, band: [2]f32, out: *std.ArrayList(scene_mod.Bounds), gpa: std.mem.Allocator) !void {
    const n = self.items.items.len;
    if (n == 0) return;
    var i = @max(self.paragraphAt(start), self.paragraphUnder(band[0]));
    while (i < n) : (i += 1) {
        if (self.items.items[i].start > end or self.items.items[i].top > band[1]) break;
        const laid = self.linesOf(i);
        const p = &self.items.items[i];
        const len: u32 = @intCast(laid.text.items.len);
        const a = start -| p.start;
        if (a > len) continue;
        const from = out.items.len;
        try laid.selectionRectsAligned(a, @min(end - p.start, len), end - p.start > len, self.room, self.alignment, out, gpa);
        for (out.items[from..]) |*r| r.y = @floatCast(p.top + r.y);
    }
}

/// Draws the lines that show, the text's top-left at `origin`, in the colors `tints` gives, else
/// `color`.
pub fn draw(self: *Paragraphs, fonts: *Fonts, scene: *scene_mod.Scene, gpa: std.mem.Allocator, atlas: scene_mod.Atlas, origin: [2]f32, color: Color, tints: ?Layout.Tints) !void {
    const seen = scene.visibleLocal() orelse return;
    const n = self.items.items.len;
    if (n == 0) return;
    // Glyphs reach out of their lines a little.
    var i = self.paragraphUnder(seen.y - origin[1]) -| 2;
    var after: u8 = 0;
    while (i < n and after < 3) : (i += 1) {
        const laid = self.linesOf(i);
        const p = &self.items.items[i];
        if (p.top > seen.y + seen.h - origin[1]) after += 1;
        const at: [2]f32 = .{ origin[0], @floatCast(origin[1] + p.top) };
        if (tints) |t| {
            var own = t;
            own.base += p.start;
            try laid.drawTinted(fonts, scene, gpa, atlas, at, color, self.room, self.alignment, own);
        } else try laid.drawAligned(fonts, scene, gpa, atlas, at, color, self.room, self.alignment);
    }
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
        const later = n % 3 == 0;
        try parts.update(gpa, &fonts, text.items, style, wrap, 1.5, if (later) .later else .now);
        if (later) while ((try parts.show(0, 100, 1 << 20)).more) {};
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
    try parts.update(gpa, &fonts, text.items, style, 200, 1, .now);
    try testing.expectEqual(@as(usize, 501), parts.rows());
    try text.insertSlice(gpa, 100, "x");
    try parts.update(gpa, &fonts, text.items, style, 200, 1, .now);
    try testing.expectEqual(@as(usize, 1), parts.built);
    try parts.update(gpa, &fonts, text.items, style, 200, 1, .now);
    try testing.expectEqual(@as(usize, 0), parts.built);
}

test "a long text is laid out where it shows and measured bit by bit, ending as if all at once" {
    const gpa = testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const font = try fonts.font(try fonts.addFamily("Outfit", @import("bundled_fonts").outfit), 400);
    var prng: std.Random.DefaultPrng = .init(3);
    const r = prng.random();
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    for (0..6000) |i| {
        try text.print(gpa, "{d}", .{i});
        for (0..r.uintLessThan(usize, 30)) |_| try text.appendSlice(gpa, " some words");
        try text.append(gpa, '\n');
    }
    const style: Layout.Style = .{ .font = font, .size = 14, .white_space = .pre_wrap };
    var whole: Paragraphs = .{};
    defer whole.deinit();
    try whole.update(gpa, &fonts, text.items, style, 300, 1, .now);
    try testing.expectEqual(@as(usize, 0), whole.guessed);
    try testing.expect(whole.laid <= kept);

    var parts: Paragraphs = .{};
    defer parts.deinit();
    try parts.update(gpa, &fonts, text.items, style, 300, 1, .later);
    try testing.expect(parts.built < 600);
    // Somewhere in the middle, the line at the top stays there while the rest is measured.
    var y = parts.height / 2;
    const at = parts.indexAt(0, y);
    y = parts.caret(at)[1];
    var rounds: usize = 0;
    while (true) : (rounds += 1) {
        const got = try parts.show(y, 400, 64 << 10);
        y = got.y;
        try testing.expectApproxEqAbs(y, parts.caret(at)[1], 0.6);
        // Edits meanwhile, above and below.
        if (rounds == 3) {
            try text.insertSlice(gpa, 0, "new first line\n");
            try parts.update(gpa, &fonts, text.items, style, 300, 1, .later);
            try whole.update(gpa, &fonts, text.items, style, 300, 1, .now);
            break;
        }
    }
    while ((try parts.show(0, 400, 64 << 10)).more) {}
    try testing.expectEqual(whole.rows(), parts.rows());
    try testing.expectApproxEqAbs(whole.height, parts.height, 1);
    try testing.expectApproxEqAbs(whole.width, parts.width, 0.01);
    try testing.expect(parts.laid <= kept + 40);
    for (0..200) |_| {
        const row = r.uintLessThan(usize, whole.rows());
        try testing.expectEqual(whole.line(row).text_start, parts.line(row).text_start);
    }
}
