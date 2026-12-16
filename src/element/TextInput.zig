//! What `ui.input` shows: a `text.Field` on one line in the content box, scrolled to keep
//! the caret in view, with its selection and IME composition, and the caret while it has
//! focus. It measures the same whatever it holds, as a browser's `<input>` does: 20
//! characters of about half an em wide unless styled, one line tall. So editing repaints
//! and never lays out again.

const std = @import("std");
const core = @import("core");
const text = @import("text");
const scene = @import("scene");
const layout = @import("layout");
const Element = @import("Element.zig");
const Frame = @import("Frame.zig");
const paint_box = @import("paint.zig");
const text_boxes = @import("text_boxes.zig");

const TextInput = @This();

field: *text.Field,
/// Shown while the field is empty.
placeholder: []const u8 = "",

const Env = Frame.Env;
const Error = Frame.Error;

/// Behind selected text when `selection_color` is unset.
pub const default_selection: core.Color = .rgba8(0x33, 0x90, 0xff, 0.35);

pub const base: @import("style").Style = .{ .name = "input", .cursor = .text };

pub fn measureOf(el: *Element) layout.Measure {
    return .{ .ctx = el, .f = measure, .baseline = baseline };
}

fn measure(ctx: *anyopaque, cx: ?*const anyopaque, known: [2]?f32, _: [2]layout.Avail) layout.Tree.Error![2]f32 {
    const el: *Element = @ptrCast(@alignCast(ctx));
    const line = try lineOf(el, cx);
    return .{ known[0] orelse el.computed.font_size * 10, known[1] orelse line.height };
}

fn baseline(ctx: *anyopaque, cx: ?*const anyopaque, _: f32) layout.Tree.Error!?f32 {
    const el: *Element = @ptrCast(@alignCast(ctx));
    const line = try lineOf(el, cx);
    return line.lines.items[0].baseline;
}

/// One line of the input's font, for its height.
fn lineOf(el: *const Element, cx: ?*const anyopaque) layout.Tree.Error!*const text.Layout {
    const env: *const Env = @ptrCast(@alignCast(cx orelse return error.MeasureFailed));
    return lineLayout(el, env, " ") catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.MeasureFailed,
    };
}

fn lineLayout(el: *const Element, env: *const Env, s: []const u8) Error!*const text.Layout {
    return text_boxes.layoutString(el, env, s, null, .pre);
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

/// Paints the field, keeping its scroll and where its text is for `indexAt` and `caretRect`.
pub fn paint(el: *Element, env: *const Env, sc: *scene.Scene, gpa: std.mem.Allocator, atlas: scene.Atlas, cb_width: f32) Error!void {
    const self = el.data.input;
    const f = self.field;
    const c = el.computed;
    const box = contentBox(el, cb_width, env.scale);
    const shown = try f.display(env.arena);
    const empty = shown.len == 0;
    const lines = try lineLayout(el, env, if (empty) self.placeholder else shown);
    const line = try lineLayout(el, env, " ");
    el.lines = if (empty) null else lines;
    const focused = env.caret.gid != 0 and env.caret.gid == el.gid;
    const caret_w = 1 / env.scale;
    const caret_x = if (empty) 0 else lines.caret(f.displayCaret())[0];

    // Scroll only as far as the caret needs, and no further than the text goes.
    const room = box.w;
    var sx = f.scroll[0];
    if (caret_x - sx > room - caret_w) sx = caret_x - room + caret_w;
    if (caret_x < sx) sx = caret_x;
    sx = std.math.clamp(sx, 0, @max(0, lines.width + caret_w - room));
    f.scroll = .{ sx, 0 };
    const @"align": f32 = switch (c.text_align) {
        .center => 0.5,
        .right, .end => 1,
        else => 0,
    };
    const dx = @max(0, room - lines.width - caret_w) * @"align";
    const ox = @round((box.x - sx + dx) * env.scale) / env.scale;
    const oy = @round((box.y + (box.h - line.height) / 2) * env.scale) / env.scale;
    f.origin = .{ ox, oy };

    try sc.pushClip(gpa, box, .{});
    defer sc.popClip();
    if (focused and !empty) {
        const r = f.selection();
        if (r[0] != r[1]) {
            var rects: std.ArrayList(scene.Bounds) = .empty;
            try lines.selectionRects(f.displayIndex(r[0]), f.displayIndex(r[1]), false, &rects, env.arena);
            const color = c.selection_color orelse default_selection;
            for (rects.items) |q| try sc.addQuad(gpa, .{ .x = ox + q.x, .y = oy + q.y, .w = q.w, .h = q.h }, .{ .background = color });
        }
    }
    const color = if (empty) c.placeholder_color orelse c.color.withAlpha(c.color.a / 2) else c.color;
    try lines.draw(env.fonts, sc, gpa, atlas, .{ ox, oy }, color);
    if (f.composing.items.len > 0) {
        var rects: std.ArrayList(scene.Bounds) = .empty;
        try lines.selectionRects(f.head, f.head + @as(u32, @intCast(f.composing.items.len)), false, &rects, env.arena);
        const thick = @max(1, @round(c.font_size / 14 * env.scale)) / env.scale;
        for (rects.items) |q| try sc.addQuad(gpa, .{ .x = ox + q.x, .y = oy + q.y + q.h - thick, .w = q.w, .h = thick }, .{ .background = c.color });
    }
    if (focused and env.caret.on and f.anchor == f.head) {
        const x = @round((ox + caret_x) * env.scale) / env.scale;
        try sc.addQuad(gpa, .{ .x = x, .y = oy, .w = caret_w, .h = line.height }, .{ .background = c.caret_color orelse c.color });
    }
}

/// The byte of the field's value nearest the window point, by its last paint.
pub fn indexAt(el: *const Element, x: f32, y: f32) u32 {
    const f = el.data.input.field;
    const lines = el.lines orelse return 0;
    return f.valueIndex(lines.indexAt(x - f.origin[0], y - f.origin[1]));
}

/// The caret's box in window coordinates, by the last paint, for the IME's window.
pub fn caretRect(el: *const Element) scene.Bounds {
    const f = el.data.input.field;
    const at = if (el.lines) |l| l.caret(f.displayCaret()) else [2]f32{ 0, 0 };
    const h = if (el.lines) |l| (if (l.lines.items.len > 0) l.lines.items[0].height else el.bounds.h) else el.bounds.h;
    return .{ .x = f.origin[0] + at[0], .y = f.origin[1] + at[1], .w = 1, .h = h };
}
