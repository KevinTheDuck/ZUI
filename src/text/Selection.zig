//! A selection across many laid-out paragraphs in document order, as a browser selects across
//! blocks: press, drag and release with click counts for words and paragraphs, the highlight,
//! its bounds and the selected text to copy. Paragraphs are added again each frame in the same
//! order; positions refer to them by that order.

const std = @import("std");
const Color = @import("core").Color;
const scene_mod = @import("scene");
const Scene = scene_mod.Scene;
const Bounds = scene_mod.Bounds;
const Transform = scene_mod.Transform;
const Layout = @import("Layout.zig");

const Selection = @This();

items: std.ArrayList(Item) = .empty,
anchor: Pos = .{},
focus: Pos = .{},
granularity: Granularity = .char,
/// The word or paragraph pressed, which a drag at that granularity keeps selected.
unit: [2]Pos = .{ .{}, .{} },
dragging: bool = false,

pub const Item = struct {
    layout: *const Layout,
    /// The layout's top-left, in logical pixels, before `transform`.
    origin: [2]f32,
    /// From where `origin` is to the window: a scrolled or transformed box's.
    transform: Transform = .identity,
    /// Lines drawn moved by `align` (0 left, 0.5 center, 1 right) of the room they leave in
    /// `width`, as `Layout.drawAligned` draws them.
    width: f32 = 0,
    @"align": f32 = 0,

    /// A point in the window, from the layout's top-left.
    pub fn local(it: Item, point: [2]f32) [2]f32 {
        const p = if (it.transform.invert()) |inv| inv.apply(point[0], point[1]) else point;
        return .{ p[0] - it.origin[0], p[1] - it.origin[1] };
    }
};

pub const Pos = struct {
    item: u32 = 0,
    index: u32 = 0,

    pub fn order(a: Pos, b: Pos) std.math.Order {
        if (a.item != b.item) return std.math.order(a.item, b.item);
        return std.math.order(a.index, b.index);
    }

    fn min(a: Pos, b: Pos) Pos {
        return if (a.order(b) == .gt) b else a;
    }

    fn max(a: Pos, b: Pos) Pos {
        return if (a.order(b) == .lt) b else a;
    }
};

pub const Granularity = enum { char, word, paragraph };

pub fn deinit(self: *Selection, gpa: std.mem.Allocator) void {
    self.items.deinit(gpa);
}

/// Forgets last frame's paragraphs, keeping the selection.
pub fn begin(self: *Selection) void {
    self.items.clearRetainingCapacity();
}

pub fn add(self: *Selection, gpa: std.mem.Allocator, layout: *const Layout, origin: [2]f32) error{OutOfMemory}!void {
    try self.items.append(gpa, .{ .layout = layout, .origin = origin });
}

pub fn addItem(self: *Selection, gpa: std.mem.Allocator, item: Item) error{OutOfMemory}!void {
    try self.items.append(gpa, item);
}

/// The position nearest a point: in the closest paragraph, at the closest caret.
pub fn hit(self: *const Selection, point: [2]f32) ?Pos {
    var best: ?Pos = null;
    var best_d = std.math.inf(f32);
    for (self.items.items, 0..) |it, i| {
        const p = it.local(point);
        const box = localBox(it);
        const dx = @max(box.x - p[0], 0, p[0] - (box.x + box.w));
        const dy = @max(box.y - p[1], 0, p[1] - (box.y + box.h));
        const d = dx * dx + dy * dy;
        if (d < best_d) {
            best_d = d;
            best = .{ .item = @intCast(i), .index = it.layout.indexAtAligned(p[0], p[1], it.width, it.@"align") };
        }
    }
    return best;
}

/// Whether a point is over one of the paragraphs, for the text cursor.
pub fn over(self: *const Selection, point: [2]f32) bool {
    for (self.items.items) |it| {
        const p = it.local(point);
        const b = localBox(it);
        if (p[0] >= b.x and p[0] < b.x + b.w and p[1] >= b.y and p[1] < b.y + b.h) return true;
    }
    return false;
}

/// The paragraph's box in the window, as wide as its widest line.
pub fn itemBox(it: Item) Bounds {
    const b = localBox(it);
    return it.transform.mapBounds(.{ .x = b.x + it.origin[0], .y = b.y + it.origin[1], .w = b.w, .h = b.h });
}

/// The lines' box from the layout's top-left: across `width` when they are aligned in it.
fn localBox(it: Item) Bounds {
    const w = if (it.@"align" != 0) @max(it.width, it.layout.width) else it.layout.width;
    return .{ .x = 0, .y = 0, .w = w, .h = it.layout.height };
}

/// Starts a selection at a point: one click places it, two select a word, three a paragraph;
/// `extend` (shift) moves the focus and keeps the anchor.
pub fn press(self: *Selection, point: [2]f32, clicks: u8, extend: bool) void {
    const p = self.hit(point) orelse return self.clear();
    self.dragging = true;
    if (extend) {
        // A drag from here goes by characters from the anchor, whatever was pressed before.
        self.byChar();
        self.focus = p;
        return;
    }
    self.granularity = switch (clicks) {
        0, 1 => .char,
        2 => .word,
        else => .paragraph,
    };
    self.unit = self.unitAt(p);
    self.anchor = self.unit[0];
    self.focus = self.unit[1];
}

/// Moves the focus with the pointer while pressed, by the granularity of the press.
pub fn drag(self: *Selection, point: [2]f32) void {
    if (!self.dragging) return;
    const p = self.hit(point) orelse return;
    const u = self.unitAt(p);
    if (p.order(self.unit[0]) == .lt) {
        self.anchor = self.unit[1];
        self.focus = u[0];
    } else {
        self.anchor = self.unit[0];
        self.focus = u[1].max(self.unit[1]);
    }
}

pub fn release(self: *Selection) void {
    self.dragging = false;
}

fn byChar(self: *Selection) void {
    self.granularity = .char;
    self.unit = .{ self.anchor, self.anchor };
}

fn unitAt(self: *const Selection, p: Pos) [2]Pos {
    const layout = self.items.items[p.item].layout;
    return switch (self.granularity) {
        .char => .{ p, p },
        .word => blk: {
            const w = layout.wordAt(p.index);
            break :blk .{ .{ .item = p.item, .index = w[0] }, .{ .item = p.item, .index = w[1] } };
        },
        .paragraph => .{ .{ .item = p.item }, .{ .item = p.item, .index = @intCast(layout.text.items.len) } },
    };
}

pub fn selectAll(self: *Selection) void {
    if (self.items.items.len == 0) return;
    const last: u32 = @intCast(self.items.items.len - 1);
    self.anchor = .{};
    self.byChar();
    self.focus = .{ .item = last, .index = @intCast(self.items.items[last].layout.text.items.len) };
}

pub fn clear(self: *Selection) void {
    self.anchor = .{};
    self.focus = .{};
    self.byChar();
    self.dragging = false;
}

/// The selected range in document order, clamped to this frame's paragraphs; null when empty.
pub fn range(self: *const Selection) ?[2]Pos {
    if (self.items.items.len == 0) return null;
    const a = self.clamp(self.anchor.min(self.focus));
    const b = self.clamp(self.anchor.max(self.focus));
    if (a.order(b) != .lt) return null;
    return .{ a, b };
}

fn clamp(self: *const Selection, p: Pos) Pos {
    const last: u32 = @intCast(self.items.items.len - 1);
    if (p.item > last) return .{ .item = last, .index = @intCast(self.items.items[last].layout.text.items.len) };
    // The text may have changed under it: no further than its end, and not inside a character.
    const t = self.items.items[p.item].layout.text.items;
    var i = @min(p.index, t.len);
    while (i > 0 and i < t.len and t[i] & 0xC0 == 0x80) i -= 1;
    return .{ .item = p.item, .index = @intCast(i) };
}

/// The selected text, paragraphs joined by newlines, owned by the caller.
pub fn text(self: *const Selection, gpa: std.mem.Allocator) error{OutOfMemory}![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    const r = self.range() orelse return out.toOwnedSlice(gpa);
    for (r[0].item..r[1].item + 1) |i| {
        const t = self.items.items[i].layout.text.items;
        const a = if (i == r[0].item) r[0].index else 0;
        const b = if (i == r[1].item) r[1].index else t.len;
        if (i != r[0].item) try out.append(gpa, if (sideBySide(self.items.items[i - 1], self.items.items[i])) '\t' else '\n');
        try out.appendSlice(gpa, t[a..b]);
    }
    return out.toOwnedSlice(gpa);
}

/// Whether `b` starts on the row `a` is on, as the next cell in a table row: copied text
/// joins them with a tab rather than a line break.
fn sideBySide(a: Item, b: Item) bool {
    const x = itemBox(a);
    const y = itemBox(b);
    return y.x >= x.x + x.w - 0.5 and y.y < x.y + x.h - 0.5 and y.y + y.h > x.y + 0.5;
}

/// The highlight rectangles in logical pixels.
pub fn rects(self: *const Selection, gpa: std.mem.Allocator, out: *std.ArrayList(Bounds)) error{OutOfMemory}!void {
    const r = self.range() orelse return;
    for (r[0].item..r[1].item + 1) |i| {
        const it = self.items.items[i];
        const len: u32 = @intCast(it.layout.text.items.len);
        const a = if (i == r[0].item) r[0].index else 0;
        const b = if (i == r[1].item) r[1].index else len;
        const first = out.items.len;
        try it.layout.selectionRectsAligned(a, b, i != r[1].item, it.width, it.@"align", out, gpa);
        for (out.items[first..]) |*rect| {
            rect.* = it.transform.mapBounds(.{ .x = rect.x + it.origin[0], .y = rect.y + it.origin[1], .w = rect.w, .h = rect.h });
        }
    }
}

/// The union of the highlight, where "Ask about this" floats; null when nothing is selected.
pub fn bounds(self: *const Selection, gpa: std.mem.Allocator) error{OutOfMemory}!?Bounds {
    var list: std.ArrayList(Bounds) = .empty;
    defer list.deinit(gpa);
    try self.rects(gpa, &list);
    if (list.items.len == 0) return null;
    var x0 = std.math.inf(f32);
    var y0 = std.math.inf(f32);
    var x1 = -std.math.inf(f32);
    var y1 = -std.math.inf(f32);
    for (list.items) |b| {
        x0 = @min(x0, b.x);
        y0 = @min(y0, b.y);
        x1 = @max(x1, b.x + b.w);
        y1 = @max(y1, b.y + b.h);
    }
    return .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
}

/// Adds the highlight to `scene`, snapped to device pixels; draw it before the text.
pub fn draw(self: *const Selection, scene: *Scene, gpa: std.mem.Allocator, color: Color) error{OutOfMemory}!void {
    var list: std.ArrayList(Bounds) = .empty;
    defer list.deinit(gpa);
    try self.rects(gpa, &list);
    const s = scene.scale;
    for (list.items) |b| {
        const x0 = @round(b.x * s) / s;
        const y0 = @round(b.y * s) / s;
        const x1 = @round((b.x + b.w) * s) / s;
        const y1 = @round((b.y + b.h) * s) / s;
        try scene.addQuad(gpa, .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 }, .{ .background = color });
    }
}

const testing = std.testing;

test "selects across paragraphs, copies with newlines and highlights line breaks" {
    const Fonts = @import("Fonts.zig");
    const gpa = testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const font = try fonts.font(try fonts.addFamily("Outfit", @import("bundled_fonts").outfit), 400);
    var a: Layout = .{};
    defer a.deinit(gpa);
    var b: Layout = .{};
    defer b.deinit(gpa);
    try a.build(gpa, &fonts, "first paragraph here", .{ .font = font, .size = 16 }, .{});
    try b.build(gpa, &fonts, "second one", .{ .font = font, .size = 16 }, .{});

    var sel: Selection = .{};
    defer sel.deinit(gpa);
    sel.begin();
    try sel.add(gpa, &a, .{ 10, 10 });
    try sel.add(gpa, &b, .{ 10, 10 + a.height });

    const x = a.caret(6)[0] + 10 + 0.1;
    sel.press(.{ x, 15 }, 1, false);
    sel.drag(.{ 10 + b.caret(6)[0] + 0.1, 15 + a.height });
    sel.release();
    const copied = try sel.text(gpa);
    defer gpa.free(copied);
    try testing.expectEqualStrings("paragraph here\nsecond", copied);

    var list: std.ArrayList(Bounds) = .empty;
    defer list.deinit(gpa);
    try sel.rects(gpa, &list);
    try testing.expectEqual(@as(usize, 2), list.items.len);
    try testing.expect(list.items[0].x + list.items[0].w > 10 + a.width);
    try testing.expectEqual(list.items[0].y + list.items[0].h, list.items[1].y);

    sel.press(.{ x, 15 }, 2, false);
    const word = try sel.text(gpa);
    defer gpa.free(word);
    try testing.expectEqualStrings("paragraph", word);

    sel.press(.{ x, 15 }, 3, false);
    sel.drag(.{ 12, 15 + a.height });
    const both = try sel.text(gpa);
    defer gpa.free(both);
    try testing.expectEqualStrings("first paragraph here\nsecond one", both);

    // Shift and a drag go by characters from there, not by the paragraphs pressed before.
    sel.press(.{ 10 + b.caret(6)[0] + 0.1, 15 + a.height }, 1, true);
    sel.drag(.{ 10 + b.caret(3)[0] + 0.1, 15 + a.height });
    const less = try sel.text(gpa);
    defer gpa.free(less);
    try testing.expectEqualStrings("first paragraph here\nsec", less);

    // The foot of one column and the head of the next are not in one row; cells are.
    const at = struct {
        fn f(l: *const Layout, x0: f32, y0: f32) Item {
            return .{ .layout = l, .origin = .{ x0, y0 } };
        }
    }.f;
    try testing.expect(!sideBySide(at(&a, 0, 300), at(&b, 300, 0)));
    try testing.expect(sideBySide(at(&a, 0, 300), at(&b, 300, 300)));
}

test "words split at spaces and punctuation" {
    var layout: Layout = .{};
    defer layout.deinit(testing.allocator);
    try layout.text.appendSlice(testing.allocator, "std.heap  arena");
    try testing.expectEqual([2]u32{ 0, 3 }, layout.wordAt(1));
    try testing.expectEqual([2]u32{ 0, 3 }, layout.wordAt(3));
    try testing.expectEqual([2]u32{ 4, 8 }, layout.wordAt(4));
    try testing.expectEqual([2]u32{ 8, 10 }, layout.wordAt(9));
    try testing.expectEqual([2]u32{ 10, 15 }, layout.wordAt(15));
}
