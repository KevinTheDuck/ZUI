//! What `ui.input` and `ui.textArea` show: a `text.Field` in the content box, on one line or
//! across many, scrolled to keep the caret in view after it moves, with its selection, marks and
//! IME composition, and the caret while it has focus. With `field_sizing: .fixed` (the default)
//! it measures the same whatever it holds, as a browser's fields do: 20 characters of about half
//! an em wide, and one line tall, or two for a text area. So editing repaints and never lays out
//! again, but for scroll bars. With `.content` it fits its text within its min and max sizes, and
//! edits lay it out again.
//!
//! A text area is a scroll container whose content is its text. One that does not fit its text
//! lays out what shows and measures the rest over the frames that follow.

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
const paint_tree = @import("paint_tree.zig");
const scrolling = @import("scrolling.zig");
const Scroll = @import("Scroll.zig");
const Canvas = @import("Canvas.zig");
const Gutter = @import("Gutter.zig");

const TextInput = @This();

field: *text.Field,
/// Shown while the field is empty.
placeholder: []const u8 = "",
/// A text area: lines wrap, Enter starts a new one, and it scrolls.
multiline: bool = false,
read_only: bool = false,
/// In characters.
max_length: ?u32 = null,
keyboard: Keyboard = .text,
gutter: ?Gutter = null,
/// Behind the line the caret is on.
current_line: ?style.ColorRef = null,

/// What an on-screen keyboard has keys for.
pub const Keyboard = enum { text, decimal, digits, phone, email, url, search };

const Env = Frame.Env;
const Error = Frame.Error;

/// Behind selected text when `selection_color` is unset.
pub const default_selection: core.Color = .rgba8(0x33, 0x90, 0xff, 0.35);

pub const base: style.Style = .{ .name = "input", .cursor = .text };
pub const area_base: style.Style = .{ .name = "text-area", .cursor = .text, .overflow = .auto, .white_space = .pre_wrap };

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
    const beside = try gutterWidth(el, env);
    if (known[0] == null) w += beside;
    // A text area's lines wrap in the room there is, down to its longest word.
    if (known[0] == null and avail != .max_content and wraps(el)) {
        const longest = beside + (try shownLayout(el, env, .narrowest, 0)).lines.width + 1;
        w = if (avail == .definite) @min(w, @max(longest, avail.definite)) else longest;
    }
    const h = known[1] orelse @max(line.height, (try shownLayout(el, env, .box, wrapIn(el, env, w - beside))).lines.height);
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
const Shown = struct { lines: *Paragraphs, empty: bool };

fn wraps(el: *const Element) bool {
    return switch (el.computed.white_space) {
        .pre, .nowrap => false,
        else => true,
    };
}

/// How wide the lines of a text area may be in `w`, with room for the caret at their end.
fn wrapIn(el: *const Element, env: *const Env, w: f32) ?f32 {
    return if (wraps(el)) @max(0, w - 1 / env.scale) else null;
}

/// What shows, laid out: the field with its composition, or the placeholder while empty.
fn shownLayout(el: *const Element, env: *const Env, fit: Fit, width: ?f32) Error!Shown {
    const self = el.data.input;
    const s = try self.field.display(env.arena);
    const empty = s.len == 0;
    const st = try text_boxes.styleOf(el, env, if (self.multiline and wraps(el)) .pre_wrap else .pre);
    const lines = self.field.view.lines.getPtr(fit);
    const when: Paragraphs.When = if (self.multiline and el.computed.field_sizing == .fixed) .later else .now;
    try lines.update(env.gpa, env.fonts, if (empty) self.placeholder else s, st, width, env.scale, when);
    if (width) |w| place(el, lines, w);
    return .{ .lines = lines, .empty = empty };
}

/// Aligns a text area's lines in `w`.
fn place(el: *const Element, lines: *Paragraphs, w: f32) void {
    if (!el.data.input.multiline) return;
    lines.alignment = el.computed.text_align;
    lines.room = @max(w, lines.width);
}

/// The field's text as it was last painted; null while it is empty.
pub fn painted(el: *const Element) ?*Paragraphs {
    const v = &el.data.input.field.view;
    return v.lines.getPtr(v.painted orelse return null);
}

fn gutterWidth(el: *const Element, env: *const Env) Error!f32 {
    const g = el.data.input.gutter orelse return 0;
    if (g.width) |w| return @max(0, env.pixels(w, el.computed.font_size));
    const digits = @max(2, std.math.log10_int(el.data.input.field.lineCount()) + 1);
    return @ceil(@as(f32, @floatFromInt(digits)) * (try lineLayout(el, env, "0")).width + 2 * Gutter.pad * el.computed.font_size);
}

/// Whether a text area's text changed since its scroll bars were settled.
pub fn unsettled(el: *const Element) bool {
    const f = el.data.input.field;
    return f.view.settled != f.version;
}

/// How big a text area's text is in a content box of size `box`, its gutter counted, by as much
/// as is measured of it.
pub fn sizeIn(el: *const Element, env: *const Env, box: [2]f32) Error![2]f32 {
    const v = &el.data.input.field.view;
    v.gutter = try gutterWidth(el, env);
    v.wrap = wrapIn(el, env, box[0] - v.gutter);
    v.settled = el.data.input.field.version;
    const lines = (try shownLayout(el, env, .box, v.wrap)).lines;
    const line = try lineLayout(el, env, " ");
    // Wrapped lines never scroll sideways, whatever hangs past them.
    return .{ if (v.wrap != null) 0 else v.gutter + lines.width + 1 / env.scale, @max(lines.height, line.height) };
}

/// How many bytes of a long text are measured a frame besides what shows: about two milliseconds'.
const measured_a_frame = 12 << 10;

/// Readies what shows of a text area scrolled by `s`, in a content box of size `box`: with the
/// caret in view if it moved, and what was at the top still there as more of the text is measured.
pub fn arrange(frame: *Frame, el: *Element, env: *const Env, s: *Scroll, box: [2]f32) Error!void {
    const f = el.data.input.field;
    const v = &f.view;
    const shown = try shownLayout(el, env, .box, v.wrap);
    const lines = shown.lines;
    var bytes: usize = if (lines.measured()) 0 else measured_a_frame;
    var tries: u8 = 0;
    while (tries < 3) : (tries += 1) {
        const before = s.offset;
        if (v.reveal) {
            const at = if (shown.empty) [2]f32{ 0, 0 } else lines.caret(f.displayCaret());
            const h = if (shown.empty) (try lineLayout(el, env, " ")).height else rowHeight(lines, f.displayCaret()) orelse 0;
            const to: [2]f32 = .{
                if (v.wrap != null) 0 else into(s.offset[0], at[0], 1 / env.scale, box[0] - v.gutter),
                into(s.offset[1], at[1], h, box[1]),
            };
            const size = try scrolling.contentOf(frame, el);
            for (&s.max, size, s.client) |*m, n, c| m.* = @max(0, n - c);
            if (to[0] != s.offset[0] or to[1] != s.offset[1]) s.to(to[0], to[1]);
        }
        const tall = lines.height;
        const wide = lines.width;
        const got = try lines.show(s.offset[1], s.client[1], bytes);
        bytes = 0;
        if (got.more) frame.animating = true;
        if (lines.height != tall or lines.width != wide) {
            // Other bars may be due, which the next frame sees to.
            v.settled = null;
            frame.animating = true;
            const size = try scrolling.contentOf(frame, el);
            v.settled = null;
            const c = el.computed;
            s.max = .{
                if (c.overflow_x.scrolls()) scrolling.past(size[0], s.client[0]) else 0,
                if (c.overflow_y.scrolls()) scrolling.past(size[1], s.client[1]) else 0,
            };
        }
        if (got.y != s.offset[1]) s.shift(1, got.y - s.offset[1]);
        s.clamp();
        if (!v.reveal or (tries > 0 and before[0] == s.offset[0] and before[1] == s.offset[1])) break;
    }
    v.reveal = false;
}

/// The scroll nearest `from` that shows `len` at `at` in `room`.
fn into(from: f32, at: f32, len: f32, room: f32) f32 {
    var to = from;
    if (at + len - to > room) to = at + len - room;
    return if (at < to) at else to;
}

/// The content box less scroll bars and the gutter.
fn textBox(el: *const Element, cb_width: f32) scene.Bounds {
    const c = el.computed;
    const beside = if (el.data.input.gutter != null) el.data.input.field.view.gutter else 0;
    const b = paint_box.contentBox(c, el.bounds, cb_width);
    return .{ .x = b.x + beside, .y = b.y, .w = @max(0, b.w - beside - c.gutter[0]), .h = @max(0, b.h - c.gutter[1]) };
}

/// Paints the field, keeping in its `view` the scroll and where its text went. `to_window` is
/// from the box's coordinates.
pub fn paint(frame: *Frame, el: *Element, env: *const Env, sc: *scene.Scene, atlas: scene.Atlas, cb_width: f32, to_window: scene.Transform) Error!void {
    const self = el.data.input;
    const f = self.field;
    const v = &f.view;
    const c = el.computed;
    const gpa = env.gpa;
    const box = textBox(el, cb_width);
    const caret_w = 1 / env.scale;
    const fit: Fit = if (self.multiline) .box else .widest;
    const scrolls = self.multiline and scrolling.isScroller(c);
    // One that does not scroll was not arranged.
    if (self.multiline and !scrolls) v.wrap = wrapIn(el, env, box.w);
    const shown = try shownLayout(el, env, fit, if (self.multiline) v.wrap else null);
    const lines = shown.lines;
    if (self.multiline and v.wrap == null) place(el, lines, box.w - caret_w);
    const line = try lineLayout(el, env, " ");
    v.painted = if (shown.empty) null else fit;
    const focused = env.caret.gid != 0 and env.caret.gid == el.gid;
    const caret = if (shown.empty) [2]f32{ 0, 0 } else lines.caret(f.displayCaret());
    const caret_h = if (shown.empty) line.height else rowHeight(lines, f.displayCaret()) orelse line.height;
    const extent: [2]f32 = .{ lines.width + caret_w, @max(lines.height, line.height) };

    if (self.multiline) {
        v.scroll = if (scrolls) scrolling.scrollOf(frame, el).offset else .{ 0, 0 };
    } else {
        // As far as the caret needs after it moved, and never past the text.
        const x = if (v.reveal) into(v.scroll[0], caret[0], caret_w, box.w) else v.scroll[0];
        v.scroll = .{ std.math.clamp(x, 0, @max(0, extent[0] - box.w)), 0 };
    }
    v.reveal = false;
    v.extent = extent;
    v.size = .{ box.w, box.h };
    const rtl = lines.rtlAt(0);
    const alignment: f32 = if (self.multiline) 0 else switch (c.text_align) {
        .left => 0,
        .center => 0.5,
        .right => 1,
        .start => if (rtl) 1 else 0,
        .end => if (rtl) 0 else 1,
    };
    const dx = @max(0, box.w - extent[0]) * alignment;
    const ox = @round((box.x - v.scroll[0] + dx) * env.scale) / env.scale;
    const top = if (self.multiline) box.y - v.scroll[1] else box.y + (box.h - line.height) / 2;
    const oy = @round(top * env.scale) / env.scale;
    v.origin = .{ ox, oy };
    noteCaret(frame, el, to_window.mapBounds(.{ .x = ox + caret[0], .y = oy + caret[1], .w = caret_w, .h = caret_h }));

    // A text area scrolls its lines through its padding, as a browser's does.
    const clip = if (self.multiline) blk: {
        const border = paint_box.borderWidths(c);
        const b = el.bounds;
        break :blk scene.Bounds{ .x = b.x + border.left, .y = b.y + border.top, .w = @max(0, b.w - border.left - border.right - c.gutter[0]), .h = @max(0, b.h - border.top - border.bottom - c.gutter[1]) };
    } else box;
    try sc.pushClip(gpa, clip, .{});
    defer sc.popClip();
    const at: Painting = .{ .el = el, .env = env, .sc = sc, .atlas = atlas, .lines = lines, .origin = .{ ox, oy }, .edges = .{ clip.x, clip.x + clip.w }, .baseline = line.lines.items[0].baseline, .empty = shown.empty };
    if (self.gutter) |*g| try paintGutter(at, frame, g, .{ .x = box.x - v.gutter, .y = clip.y, .w = v.gutter, .h = clip.h }, line.height);
    var beside = false;
    if (self.gutter != null) {
        // The lines go under the gutter when scrolled sideways, up to the room beside its numbers.
        const x = box.x - Gutter.pad / 2.0 * c.font_size;
        try sc.pushClip(gpa, .{ .x = x, .y = clip.y, .w = @max(0, clip.x + clip.w - x), .h = clip.h }, .{});
        beside = true;
    }
    defer if (beside) sc.popClip();
    const seen = sc.visibleLocal() orelse return;
    const band = [2]f32{ seen.y - oy, seen.y + seen.h - oy };
    const marked = !shown.empty and !f.secret and f.marks.layers.items.len > 0;
    if (self.current_line) |ref| try sc.addQuad(gpa, .{ .x = clip.x, .y = oy + caret[1], .w = clip.w, .h = caret_h }, .{ .background = at.color(ref) });
    if (marked) try paintMarks(at, band, .backgrounds);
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
    const tints: Tinting = .{ .field = f, .theme = env.theme };
    try lines.draw(env.fonts, sc, gpa, atlas, .{ ox, oy }, color, if (marked) .{ .ctx = &tints, .f = Tinting.at } else null);
    if (marked) try paintMarks(at, band, .underlines);
    if (f.composing.items.len > 0) {
        var rects: std.ArrayList(scene.Bounds) = .empty;
        try lines.selectionRects(f.masked(f.head), f.masked(f.head + @as(u32, @intCast(f.composing.items.len))), band, &rects, env.arena);
        const thick = at.thickness();
        for (rects.items) |q| try sc.addQuad(gpa, .{ .x = ox + q.x, .y = oy + q.y + q.h - thick, .w = q.w, .h = thick }, .{ .background = c.color });
    }
    if (focused and env.caret.on and f.anchor == f.head) {
        const x = @round((ox + caret[0]) * env.scale) / env.scale;
        try sc.addQuad(gpa, .{ .x = x, .y = oy + caret[1], .w = caret_w, .h = caret_h }, .{ .background = c.caret_color orelse c.color });
    }
}

/// Keeps where the caret is for overlays placed by it, and notes that it moved for `on_caret`.
fn noteCaret(frame: *Frame, el: *const Element, bounds: scene.Bounds) void {
    if (frame.ghosting) return;
    const f = el.data.input.field;
    const v = &f.view;
    // One placed by it went where it was.
    if (frame.follows_caret and !std.meta.eql(v.caret, @as(?scene.Bounds, bounds))) frame.animating = true;
    v.caret = bounds;
    const now = [3]u32{ f.anchor, f.head, f.version };
    const told = v.told orelse {
        v.told = now;
        return;
    };
    if (std.mem.eql(u32, &told, &now)) return;
    v.told = now;
    if (el.disabled or el.eventsOf().on_caret == null) return;
    frame.carets.append(frame.gpa, el) catch {};
}

/// Gives glyphs the colors of the field's marks.
const Tinting = struct {
    field: *const text.Field,
    theme: *const style.Theme,

    fn at(ctx: *const anyopaque, index: u32) text.Layout.Tints.Tint {
        const self: *const Tinting = @ptrCast(@alignCast(ctx));
        const f = self.field;
        const composed: u32 = @intCast(f.composing.items.len);
        if (composed > 0 and index >= f.head and index < f.head + composed) return .{ .color = null, .until = f.head + composed };
        const got = f.marks.colorAt(f.valueIndex(index));
        const until = if (composed == 0) got.until else if (index < f.head) @min(got.until, f.head) else got.until +| composed;
        return .{ .color = if (got.tint) |t| tinted(t, self.theme) else null, .until = until };
    }
};

fn tinted(t: text.Marks.Tint, theme: *const style.Theme) core.Color {
    return switch (t) {
        .color => |c| c,
        .named => |n| theme.named.get(n),
        .token => |n| theme.color(@fromBackingInt(n)),
    };
}

/// What the parts of a field's painting share.
const Painting = struct {
    el: *const Element,
    env: *const Env,
    sc: *scene.Scene,
    atlas: scene.Atlas,
    lines: *Paragraphs,
    /// The text's top-left.
    origin: [2]f32,
    /// Where what goes across whole lines starts and ends.
    edges: [2]f32,
    /// A line's baseline from its top.
    baseline: f32,
    /// The placeholder shows.
    empty: bool,

    fn color(self: Painting, ref: style.ColorRef) core.Color {
        return style.Computed.resolveColor(ref, self.el.computed.color, self.env.theme);
    }

    fn thickness(self: Painting) f32 {
        return @max(1, @round(self.el.computed.font_size / 14 * self.env.scale)) / self.env.scale;
    }
};

fn paintMarks(p: Painting, band: [2]f32, what: enum { backgrounds, underlines }) Error!void {
    const f = p.el.data.input.field;
    const start = toValue(f, p.lines.indexAt(-std.math.inf(f32), band[0]));
    const end = toValue(f, p.lines.indexAt(std.math.inf(f32), band[1])) +| 1;
    var rects: std.ArrayList(scene.Bounds) = .empty;
    for (0..f.marks.layers.items.len) |i| for (f.marks.over(i, start, end)) |k| {
        const m = k.mark;
        if (m.end <= start) continue;
        if ((what == .backgrounds and m.background == null) or (what == .underlines and m.underline == null)) continue;
        const a = f.displayIndex(m.start);
        const b = f.displayIndex(m.end);
        if (what == .backgrounds and m.whole_line) {
            const first = p.lines.line(p.lines.rowAt(a));
            const last = p.lines.line(p.lines.rowAt(b -| 1));
            const y = p.origin[1] + first.top;
            try p.sc.addQuad(p.env.gpa, .{ .x = p.edges[0], .y = y, .w = p.edges[1] - p.edges[0], .h = p.origin[1] + last.top + last.height - y }, .{ .background = tinted(m.background.?, p.env.theme) });
            continue;
        }
        rects.clearRetainingCapacity();
        try p.lines.selectionRects(a, b, band, &rects, p.env.arena);
        for (rects.items) |q| {
            const r: scene.Bounds = .{ .x = p.origin[0] + q.x, .y = p.origin[1] + q.y, .w = q.w, .h = q.h };
            if (what == .backgrounds) {
                try p.sc.addQuad(p.env.gpa, r, .{ .background = tinted(m.background.?, p.env.theme) });
            } else {
                const u = m.underline.?;
                try underline(p, r, u.shape, if (u.color) |t| tinted(t, p.env.theme) else p.el.computed.color);
            }
        }
    };
}

/// Underlines the text of a line, whose box is `r`, as far as it shows.
fn underline(p: Painting, r: scene.Bounds, shape: @FieldType(text.Marks.Underline, "shape"), color: core.Color) Error!void {
    const gpa = p.env.gpa;
    const scale = p.env.scale;
    const t = p.thickness();
    const y = @round((r.y + p.baseline + 2 * t) * scale) / scale;
    const every: f32 = switch (shape) {
        .line => 0,
        .dotted => 2 * t,
        .dashed => 5 * t,
        .wavy => 6 * t,
    };
    // From where it shows, in step with its start.
    const hidden = @max(0, p.edges[0] - r.x);
    const x0 = r.x + if (every > 0) @floor(hidden / every) * every else hidden;
    const x1 = @min(r.x + r.w, p.edges[1]);
    if (x1 <= x0) return;
    switch (shape) {
        .line => try p.sc.addQuad(gpa, .{ .x = x0, .y = y, .w = x1 - x0, .h = t }, .{ .background = color }),
        .dotted, .dashed => {
            const on: f32 = if (shape == .dotted) t else 3 * t;
            var x = x0;
            while (x < x1) : (x += every) try p.sc.addQuad(gpa, .{ .x = x, .y = y, .w = @min(on, x1 - x), .h = t }, .{ .background = color });
        },
        .wavy => {
            // Drawn in whole eights of waves and cut to length, so that the atlas keeps few.
            var wave: scene.Path = .{};
            const n: usize = @intFromFloat(@ceil((x1 - x0) / every / 8) * 8);
            try wave.moveTo(p.env.arena, 0, t);
            for (0..n) |i| {
                const x = @as(f32, @floatFromInt(i)) * every;
                try wave.quadTo(p.env.arena, x + every / 4, -t, x + every / 2, t);
                try wave.quadTo(p.env.arena, x + every * 3 / 4, 3 * t, x + every, t);
            }
            try p.sc.pushClip(gpa, .{ .x = x0, .y = y - 2 * t, .w = x1 - x0, .h = 6 * t }, .{});
            defer p.sc.popClip();
            try p.sc.pushTransform(gpa, .translate(@round(x0 * scale) / scale, y));
            defer p.sc.popTransform();
            p.sc.strokePath(gpa, p.atlas, &wave, .{ .ink = .{ .color = color }, .style = .{ .width = t } }) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => {},
            };
        },
    }
}

/// Draws the gutter's part of each line in view, and numbers it for the pointer.
fn paintGutter(p: Painting, frame: *Frame, g: *const Gutter, area: scene.Bounds, line_height: f32) Error!void {
    if (area.w <= 0) return;
    const f = p.el.data.input.field;
    try p.sc.pushClip(p.env.gpa, area, .{});
    defer p.sc.popClip();
    const seen = p.sc.visibleLocal() orelse return;
    const count = if (p.empty) 1 else p.lines.count();
    const current = if (p.empty) 0 else p.lines.numberOf(f.displayCaret());
    var i = if (p.empty) 0 else p.lines.numberAt(seen.y - p.origin[1]);
    while (i < count) : (i += 1) {
        const head = if (p.empty) .{ 0, line_height } else blk: {
            const h = p.lines.headOf(i);
            break :blk .{ h.y, h.h };
        };
        const y = p.origin[1] + head[0];
        if (y > seen.y + seen.h) break;
        const part: PaintedLine = .{ .gutter = g, .number = @intCast(i + 1), .current = i == current, .whole = if (p.empty) line_height else p.lines.heightOf(i) };
        try Canvas.paintIn(frame, p.el, .{ .x = area.x, .y = y, .w = area.w, .h = head[1] }, p.env, p.sc, p.atlas, part);
    }
}

const PaintedLine = struct {
    gutter: *const Gutter,
    number: u32,
    current: bool,
    /// How tall all of its rows are.
    whole: f32,

    pub fn call(self: PaintedLine, c: *Canvas) void {
        c.region(self.number, .{ .rect = .{ .x = 0, .y = 0, .w = c.width, .h = self.whole } });
        var line: Gutter.Line = .{ .canvas = c, .number = self.number, .current = self.current, .gutter = self.gutter };
        if (self.gutter.draw) |h| h.call(&line) else line.drawNumber();
    }
};

/// The height of the line byte `index` is on.
fn rowHeight(lines: *Paragraphs, index: u32) ?f32 {
    return if (lines.rows() == 0) null else lines.line(lines.rowAt(index)).height;
}

/// The bytes of line `number`, from 1, and its newline, by the last paint.
pub fn lineRange(el: *const Element, number: usize) [2]u32 {
    const f = el.data.input.field;
    const lines = painted(el) orelse return .{ 0, 0 };
    return f.lineAt(toValue(f, lines.extentOf(@min(number, lines.count()) -| 1).start));
}

/// The point of the area's box nearest `p`, where its text shows, for selecting by a drag that
/// went past it.
pub fn within(el: *const Element, p: [2]f32) [2]f32 {
    const v = &el.data.input.field.view;
    const x = v.origin[0] + v.scroll[0];
    const y = v.origin[1] + v.scroll[1];
    return .{ std.math.clamp(p[0], x - 1, x + v.size[0]), std.math.clamp(p[1], y, y + @max(0, v.size[1] - 1)) };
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

/// Where the caret goes from byte `index` to the next place on its line to the right or the
/// left, where text runs both ways; null at the line's end, and in text from left to right.
pub fn besideIndex(el: *const Element, index: u32, right: bool) ?u32 {
    const f = el.data.input.field;
    const lines = painted(el) orelse return null;
    return toValue(f, lines.beside(f.displayIndex(index), right) orelse return null);
}

/// Whether byte `index` is in a paragraph that runs from right to left.
pub fn rtlAt(el: *const Element, index: u32) bool {
    const lines = painted(el) orelse return false;
    return lines.rtlAt(el.data.input.field.displayIndex(index));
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
    const h = rowHeight(lines, f.displayCaret()) orelse return 1;
    // Lines of no height, as `line-height: 0`, page by one.
    if (!(h > 0)) return 1;
    const rows = @floor(f.view.size[1] / h);
    if (!(rows >= 1)) return 1;
    return @intFromFloat(@min(rows, 1 << 20));
}

/// The caret's box in the input's own coordinates, by the last paint, for the IME's window.
pub fn caretRect(el: *const Element) scene.Bounds {
    const f = el.data.input.field;
    const lines = painted(el) orelse return .{ .x = f.view.origin[0], .y = f.view.origin[1], .w = 1, .h = el.bounds.h };
    const at = lines.caret(f.displayCaret());
    return .{ .x = f.view.origin[0] + at[0], .y = f.view.origin[1] + at[1], .w = 1, .h = rowHeight(lines, f.displayCaret()) orelse el.bounds.h };
}
