//! What `ui.input` and `ui.textArea` show: a `text.Field` in the content box, on one line or
//! wrapped across many, scrolled to keep the caret in view after it moves, with its
//! selection and IME composition, and the caret while it has focus. With `field_sizing:
//! .fixed` (the default) it measures the same whatever it holds, as a browser's fields do: 20
//! characters of about half an em wide, and one line tall, or two for a text area. So editing
//! repaints and never lays out again. With `.content` it fits its text within its min and
//! max sizes, and edits lay it out again.

const std = @import("std");
const core = @import("core");
const text = @import("text");
const scene = @import("scene");
const layout = @import("layout");
const style = @import("style");
const Element = @import("Element.zig");
const Frame = @import("Frame.zig");
const paint_box = @import("paint.zig");
const text_boxes = @import("text_boxes.zig");

const TextInput = @This();

field: *text.Field,
/// Shown while the field is empty.
placeholder: []const u8 = "",
/// A text area: lines wrap, Enter starts a new one, and it scrolls up and down.
multiline: bool = false,

const Env = Frame.Env;
const Error = Frame.Error;

/// Behind selected text when `selection_color` is unset.
pub const default_selection: core.Color = .rgba8(0x33, 0x90, 0xff, 0.35);

pub const base: style.Style = .{ .name = "input", .cursor = .text };
pub const area_base: style.Style = .{ .name = "text-area", .cursor = .text };

pub fn measureOf(el: *Element) layout.Measure {
    return .{ .ctx = el, .f = measure, .baseline = baseline };
}

fn measure(ctx: *anyopaque, cx: ?*const anyopaque, known: [2]?f32, avail: [2]layout.Avail) layout.Tree.Error![2]f32 {
    const el: *Element = @ptrCast(@alignCast(ctx));
    const env: *const Env = @ptrCast(@alignCast(cx orelse return error.MeasureFailed));
    return measureIn(el, env, known, avail[0]) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.MeasureFailed,
    };
}

fn measureIn(el: *Element, env: *const Env, known: [2]?f32, avail: layout.Avail) Error![2]f32 {
    const self = el.data.input;
    const line = try lineLayout(el, env, " ");
    const fixed_w = el.computed.font_size * 10;
    if (el.computed.field_sizing == .fixed) {
        const rows: f32 = if (self.multiline) 2 else 1;
        return .{ known[0] orelse fixed_w, known[1] orelse rows * line.height };
    }
    self.field.view.measured = self.field.version;
    var w = known[0] orelse (try shownLayout(el, env, .widest, null)).lines.width + 1;
    if (!self.multiline) return .{ w, known[1] orelse line.height };
    // A text area's lines wrap in the room there is, down to its longest word.
    if (known[0] == null and avail != .max_content) {
        const longest = (try shownLayout(el, env, .narrowest, 0)).lines.width + 1;
        w = if (avail == .definite) @min(w, @max(longest, avail.definite)) else longest;
    }
    const h = known[1] orelse @max(line.height, (try shownLayout(el, env, .box, @max(0, w - 1 / env.scale))).lines.height);
    return .{ w, h };
}

fn baseline(ctx: *anyopaque, cx: ?*const anyopaque, _: f32) layout.Tree.Error!?[2]f32 {
    const el: *Element = @ptrCast(@alignCast(ctx));
    const env: *const Env = @ptrCast(@alignCast(cx orelse return error.MeasureFailed));
    const line = lineLayout(el, env, " ") catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return error.MeasureFailed,
    };
    return @splat(line.lines.items[0].baseline);
}

/// Whether an input sized by its content changed since it was measured, so it must be laid
/// out again.
pub fn resized(el: *const Element) bool {
    const f = el.data.input.field;
    return el.computed.field_sizing == .content and f.view.measured != f.version;
}

fn lineLayout(el: *const Element, env: *const Env, s: []const u8) Error!*const text.Layout {
    return text_boxes.layoutString(el, env, s, null, .pre);
}

const Paragraphs = text.Paragraphs;
const Fit = text.Field.View.Fit;
const Shown = struct { lines: *const Paragraphs, empty: bool };

/// What shows, laid out: the field with its composition, or the placeholder while empty.
fn shownLayout(el: *const Element, env: *const Env, fit: Fit, width: ?f32) Error!Shown {
    const self = el.data.input;
    const s = try self.field.display(env.arena);
    const empty = s.len == 0;
    const st = try text_boxes.styleOf(el, env, if (self.multiline) .pre_wrap else .pre);
    const lines = self.field.view.lines.getPtr(fit);
    try lines.update(env.gpa, env.fonts, if (empty) self.placeholder else s, st, width, env.scale);
    return .{ .lines = lines, .empty = empty };
}

/// The field's text as it was last painted; null while it is empty.
fn painted(el: *const Element) ?*const Paragraphs {
    const v = &el.data.input.field.view;
    return v.lines.getPtrConst(v.painted orelse return null);
}

fn contentBox(el: *const Element, cb_width: f32, scale: f32) scene.Bounds {
    const c = el.computed;
    const border = paint_box.borderWidths(c, scale);
    const pl = c.padding.left.of(cb_width) + border.left;
    const pt = c.padding.top.of(cb_width) + border.top;
    const b = el.bounds;
    return .{
        .x = b.x + pl,
        .y = b.y + pt,
        .w = @max(0, b.w - pl - c.padding.right.of(cb_width) - border.right),
        .h = @max(0, b.h - pt - c.padding.bottom.of(cb_width) - border.bottom),
    };
}

/// Paints the field, keeping in its `view` the scroll and where its text went.
pub fn paint(el: *Element, env: *const Env, sc: *scene.Scene, gpa: std.mem.Allocator, atlas: scene.Atlas, cb_width: f32) Error!void {
    const self = el.data.input;
    const f = self.field;
    const c = el.computed;
    const box = contentBox(el, cb_width, env.scale);
    const caret_w = 1 / env.scale;
    const fit: Fit = if (self.multiline) .box else .widest;
    const shown = try shownLayout(el, env, fit, if (self.multiline) @max(0, box.w - caret_w) else null);
    const lines = shown.lines;
    const line = try lineLayout(el, env, " ");
    f.view.painted = if (shown.empty) null else fit;
    const focused = env.caret.gid != 0 and env.caret.gid == el.gid;
    const caret = if (shown.empty) [2]f32{ 0, 0 } else lines.caret(f.displayCaret());
    const caret_h = if (shown.empty) line.height else rowHeight(lines, f.displayCaret()) orelse line.height;
    const extent: [2]f32 = .{ lines.width + caret_w, @max(lines.height, line.height) };

    // Scroll as far as the caret needs after it moved, and never past the text.
    var s = f.view.scroll;
    if (self.multiline) {
        s[0] = 0;
        if (f.view.reveal) {
            if (caret[1] + caret_h - s[1] > box.h) s[1] = caret[1] + caret_h - box.h;
            if (caret[1] < s[1]) s[1] = caret[1];
        }
        s[1] = std.math.clamp(s[1], 0, @max(0, extent[1] - box.h));
    } else {
        s[1] = 0;
        if (f.view.reveal) {
            if (caret[0] - s[0] > box.w - caret_w) s[0] = caret[0] - box.w + caret_w;
            if (caret[0] < s[0]) s[0] = caret[0];
        }
        s[0] = std.math.clamp(s[0], 0, @max(0, extent[0] - box.w));
    }
    f.view.scroll = s;
    f.view.reveal = false;
    f.view.extent = extent;
    f.view.size = .{ box.w, box.h };
    const @"align": f32 = if (self.multiline) 0 else switch (c.text_align) {
        .center => 0.5,
        .right, .end => 1,
        else => 0,
    };
    const dx = @max(0, box.w - extent[0]) * @"align";
    const ox = @round((box.x - s[0] + dx) * env.scale) / env.scale;
    const top = if (self.multiline) box.y - s[1] else box.y + (box.h - line.height) / 2;
    const oy = @round(top * env.scale) / env.scale;
    f.view.origin = .{ ox, oy };

    // A text area scrolls its lines through its padding, as a browser's does.
    const clip = if (self.multiline) blk: {
        const border = paint_box.borderWidths(c, env.scale);
        const b = el.bounds;
        break :blk scene.Bounds{ .x = b.x + border.left, .y = b.y + border.top, .w = @max(0, b.w - border.left - border.right), .h = @max(0, b.h - border.top - border.bottom) };
    } else box;
    try sc.pushClip(gpa, clip, .{});
    defer sc.popClip();
    const seen = sc.visibleLocal() orelse return;
    const band = [2]f32{ seen.y - oy, seen.y + seen.h - oy };
    if (focused and !shown.empty) {
        const r = f.selection();
        if (r[0] != r[1]) {
            var rects: std.ArrayList(scene.Bounds) = .empty;
            try lines.selectionRects(f.displayIndex(r[0]), f.displayIndex(r[1]), band, &rects, env.arena);
            const color = c.selection_color orelse default_selection;
            for (rects.items) |q| try sc.addQuad(gpa, .{ .x = ox + q.x, .y = oy + q.y, .w = q.w, .h = q.h }, .{ .background = color });
        }
    }
    const color = if (shown.empty) c.placeholder_color orelse c.color.withAlpha(c.color.a / 2) else c.color;
    try lines.draw(env.fonts, sc, gpa, atlas, .{ ox, oy }, color);
    if (f.composing.items.len > 0) {
        var rects: std.ArrayList(scene.Bounds) = .empty;
        try lines.selectionRects(f.masked(f.head), f.masked(f.head + @as(u32, @intCast(f.composing.items.len))), band, &rects, env.arena);
        const thick = @max(1, @round(c.font_size / 14 * env.scale)) / env.scale;
        for (rects.items) |q| try sc.addQuad(gpa, .{ .x = ox + q.x, .y = oy + q.y + q.h - thick, .w = q.w, .h = thick }, .{ .background = c.color });
    }
    if (focused and env.caret.on and f.anchor == f.head) {
        const x = @round((ox + caret[0]) * env.scale) / env.scale;
        try sc.addQuad(gpa, .{ .x = x, .y = oy + caret[1], .w = caret_w, .h = caret_h }, .{ .background = c.caret_color orelse c.color });
    }
}

/// The height of the line byte `index` is on.
fn rowHeight(lines: *const Paragraphs, index: u32) ?f32 {
    return if (lines.rows() == 0) null else lines.line(lines.rowAt(index)).height;
}

fn toValue(f: *const text.Field, display_index: u32) u32 {
    return @min(f.valueIndex(display_index), @as(u32, @intCast(f.value.items.len)));
}

/// The byte of the field's value nearest a point in the box's own coordinates (`Hit.local`), by
/// its last paint.
pub fn indexAt(el: *const Element, x: f32, y: f32) u32 {
    const f = el.data.input.field;
    const lines = painted(el) orelse return 0;
    return toValue(f, lines.indexAt(x - f.view.origin[0], y - f.view.origin[1]));
}

/// The caret's x in the text at byte `index` of the value, by the last paint.
pub fn caretX(el: *const Element, index: u32) f32 {
    const lines = painted(el) orelse return 0;
    return lines.caret(el.data.input.field.displayIndex(index))[0];
}

/// Where the caret goes `rows` laid-out lines down from byte `index` (up when negative),
/// nearest `x`; the text's start or end when it runs out of lines, as browsers move.
pub fn rowIndex(el: *const Element, index: u32, x: f32, rows: i32) u32 {
    const f = el.data.input.field;
    const len: u32 = @intCast(f.value.items.len);
    const lines = painted(el) orelse return if (rows < 0) 0 else len;
    const target = @as(i64, @intCast(lines.rowAt(f.displayIndex(index)))) + rows;
    if (target < 0) return 0;
    if (target >= lines.rows()) return len;
    const row: usize = @intCast(target);
    const l = lines.line(row);
    return toValue(f, @min(lines.indexAt(x, l.top + l.height / 2), lines.rowEnd(row)));
}

/// The start or end of the laid-out line byte `index` is on.
pub fn rowEdge(el: *const Element, index: u32, forward: bool) u32 {
    const f = el.data.input.field;
    const lines = painted(el) orelse return if (forward) @intCast(f.value.items.len) else 0;
    const row = lines.rowAt(f.displayIndex(index));
    return toValue(f, if (forward) lines.rowEnd(row) else lines.line(row).text_start);
}

/// How many lines a page is: the box's height in lines, at least one.
pub fn pageRows(el: *const Element) i32 {
    const f = el.data.input.field;
    const lines = painted(el) orelse return 1;
    const h = if (lines.rows() > 0) lines.line(0).height else return 1;
    // Lines of no height, as `line-height: 0`, page by one.
    if (!(h > 0)) return 1;
    const rows = @floor(f.view.size[1] / h);
    if (!(rows >= 1)) return 1;
    return @intFromFloat(@min(rows, 1 << 20));
}

/// Scrolls a text area by `dy`; whether it moved.
pub fn scrollBy(el: *const Element, dy: f32) bool {
    const v = &el.data.input.field.view;
    const to = std.math.clamp(v.scroll[1] + dy, 0, @max(0, v.extent[1] - v.size[1]));
    if (to == v.scroll[1]) return false;
    v.scroll[1] = to;
    return true;
}

/// The caret's box in the input's own coordinates, by the last paint, for the IME's window.
pub fn caretRect(el: *const Element) scene.Bounds {
    const f = el.data.input.field;
    const lines = painted(el) orelse return .{ .x = f.view.origin[0], .y = f.view.origin[1], .w = 1, .h = el.bounds.h };
    const at = lines.caret(f.displayCaret());
    return .{ .x = f.view.origin[0] + at[0], .y = f.view.origin[1] + at[1], .w = 1, .h = rowHeight(lines, f.displayCaret()) orelse el.bounds.h };
}
