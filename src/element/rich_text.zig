//! Rich text: one paragraph of spans, each in its own weight, font, size, color, background
//! and decoration, laid out and wrapped together, with links the pointer clicks.

const std = @import("std");
const core = @import("core");
const text = @import("text");
const style = @import("style");
const scene = @import("scene");
const Element = @import("Element.zig");
const Frame = @import("Frame.zig");
const text_boxes = @import("text_boxes.zig");
const snap = @import("paint.zig").snap;

const Color = core.Color;
const Env = Frame.Env;
const Error = Frame.Error;

/// A styled range of text in a paragraph. Null fields inherit the style of the element.
pub const Span = struct {
    text: []const u8,
    font_weight: ?u16 = null,
    font_style: ?style.FontStyle = null,
    /// The font family, such as `.{ .stack = &.{"monospace"} }`.
    font: ?style.FontRef = null,
    /// The font size as a multiple of the element's font size.
    size: ?f32 = null,
    color: ?style.ColorRef = null,
    /// The background behind the text, with rounded ends.
    background: ?style.ColorRef = null,
    /// Padding, border and corner radius around the text. The background fills the box.
    box: ?Box = null,
    decoration: ?style.TextDecoration = null,
    /// Makes the span a link. The value is passed to the nearest `on_link` handler when it is
    /// clicked.
    link: ?u32 = null,
};

/// An inline box around a span, as inline code and key caps have. One broken over lines is
/// open where it breaks.
pub const Box = struct {
    /// Between the border and the text, across and down.
    padding: [2]style.Len = .{ .zero, .zero },
    /// A border 1 pixel wide.
    border: ?style.ColorRef = null,
    radius: style.Len = .zero,

    fn edge(b: Box) f32 {
        return if (b.border != null) 1 else 0;
    }
};

/// What a rich text element holds; `origin` is where paint put its lines, `width` and `align`
/// where they go across it.
pub const Rich = struct {
    spans: []const Span,
    origin: [2]f32 = .{ 0, 0 },
    width: f32 = 0,
    alignment: style.TextAlign = .left,
};

/// The element's spans laid out at `width`, through the text cache.
pub fn layout(el: *const Element, env: *const Env, width: ?f32) Error!*const text.Layout {
    const c = el.computed;
    const rich = el.data.rich;
    const fam = try env.fonts.resolveFamily(c.font, c.font_weight, env.default_family);
    const st: text.Layout.Style = .{
        .font = try env.fonts.fontStyled(fam, c.font_weight, c.font_style),
        .size = c.font_size,
        .line_height = c.line_height,
        .letter_spacing = c.letter_spacing,
        .tab_size = c.tab_size,
        .features = .of(c.font_features),
        .white_space = c.white_space,
        .direction = c.direction,
    };
    const spans = try env.arena.alloc(text.Layout.Span, rich.spans.len);
    var caser = text_boxes.caserOf(c.text_transform);
    for (rich.spans, spans) |sp, *out| {
        out.* = .{ .text = if (caser) |*k| try k.apply(env.arena, sp.text) else sp.text };
        if (sp.font_weight != null or sp.font_style != null or sp.font != null) {
            const weight = sp.font_weight orelse c.font_weight;
            const stack = if (sp.font) |f| switch (f) {
                .token => |t| env.theme.font(t),
                .stack => |s| s,
            } else c.font;
            const f = try env.fonts.resolveFamily(stack, weight, env.default_family);
            out.font = try env.fonts.fontStyled(f, weight, sp.font_style orelse c.font_style);
        }
        if (sp.size) |k| out.size = k * c.font_size;
        if (sp.box) |b| out.room = @splat(env.pixels(b.padding[0], (sp.size orelse 1) * c.font_size) + b.edge());
        if (sp.color) |col| out.color = style.Computed.resolveColor(col, c.color, env.theme);
    }
    return env.texts.getSpans(env.gpa, env.fonts, spans, st, .{
        .width = width,
        .max_lines = c.line_clamp,
        .ellipsis = c.text_overflow == .ellipsis,
        .scale = env.scale,
    });
}

/// Mixes what `layout` takes from the spans into `h`.
pub fn sign(h: *style.deep_hash.Hasher, spans: []const Span, env: *const Env) void {
    // The fonts and lengths a theme names, and what lengths are of.
    style.deep_hash.deep(h, .{ env.theme_version, env.viewport, env.root_font_size.* });
    for (spans) |sp| style.deep_hash.deep(h, .{ sp.text, sp.font_weight, sp.font_style, sp.font, sp.size, if (sp.box) |b| b.padding else null, if (sp.box) |b| b.edge() else 0 });
}

/// Span `i`'s piece of the laid-out text: its run, past the paragraph's own first one.
fn range(lines: *const text.Layout, i: usize) ?[2]u32 {
    if (i + 1 >= lines.runs.items.len) return null;
    const r = lines.runs.items[i + 1];
    return if (r.text_end > r.text_start) .{ r.text_start, r.text_end } else null;
}

/// Backgrounds behind the spans that have one, before the text paints, at `origin`.
pub fn paintBackgrounds(el: *const Element, env: *const Env, sc: *scene.Scene, lines: *const text.Layout, origin: [2]f32) Error!void {
    const c = el.computed;
    var rects: std.ArrayList(scene.Bounds) = .empty;
    for (el.data.rich.spans, 0..) |sp, i| {
        if (sp.background == null and sp.box == null) continue;
        const r = range(lines, i) orelse continue;
        const fill = if (sp.background) |col| style.Computed.resolveColor(col, c.color, env.theme) else Color.transparent;
        const em = (sp.size orelse 1) * c.font_size;
        const pad = 0.2 * em;
        rects.clearRetainingCapacity();
        try lines.selectionRectsAligned(r[0], r[1], false, el.data.rich.width, el.data.rich.alignment, &rects, env.arena);
        if (sp.box) |b| {
            try paintBox(b, el, env, sc, lines, origin, rects.items, i, em, fill);
            continue;
        }
        for (rects.items) |b| {
            const box = snap(.{ .x = origin[0] + b.x - pad, .y = origin[1] + b.y, .w = b.w + 2 * pad, .h = b.h }, env.scale);
            try sc.addQuad(env.gpa, box, .{ .background = fill, .corner_radii = .all(0.25 * em) });
        }
    }
}

/// The box of span `i` behind its part on each line, as high as its font.
fn paintBox(b: Box, el: *const Element, env: *const Env, sc: *scene.Scene, lines: *const text.Layout, origin: [2]f32, rects: []const scene.Bounds, i: usize, em: f32, fill: Color) Error!void {
    const run = lines.runs.items[i + 1];
    const ascent, const descent = text.Layout.contentMetrics(env.fonts.get(run.font), run.px);
    const over = env.pixels(b.padding[1], em) + b.edge();
    const radius = env.pixels(b.radius, em);
    const color = if (b.border) |col| style.Computed.resolveColor(col, el.computed.color, env.theme) else Color.transparent;
    for (rects, 0..) |r, n| {
        const line = lineAt(lines, r.y) orelse continue;
        // One read from right to left starts at the right.
        const ends = [2]bool{ n == 0, n + 1 == rects.len };
        const rtl = @intFromBool(lines.rtlAt(run.text_start));
        const first = ends[rtl];
        const last = ends[1 - rtl];
        const box = snap(.{
            .x = origin[0] + r.x,
            .y = origin[1] + line.baseline - ascent / env.scale - over,
            .w = r.w,
            .h = (ascent + descent) / env.scale + 2 * over,
        }, env.scale);
        const l: f32 = if (first) radius else 0;
        const t: f32 = if (last) radius else 0;
        try sc.addQuad(env.gpa, box, .{
            .background = fill,
            .border_color = color,
            .border_widths = .{ .top = b.edge(), .right = if (last) b.edge() else 0, .bottom = b.edge(), .left = if (first) b.edge() else 0 },
            .corner_radii = .{ .top_left = l, .bottom_left = l, .top_right = t, .bottom_right = t },
        });
    }
}

/// Lines under, through or over the spans that ask for them, after the text paints.
pub fn paintDecorations(el: *const Element, env: *const Env, sc: *scene.Scene, lines: *const text.Layout, origin: [2]f32) Error!void {
    const c = el.computed;
    const thick = @max(1, @round(c.font_size / 14 * env.scale)) / env.scale;
    var rects: std.ArrayList(scene.Bounds) = .empty;
    for (el.data.rich.spans, 0..) |sp, i| {
        const deco = sp.decoration orelse continue;
        if (!deco.any()) continue;
        const r = range(lines, i) orelse continue;
        const em = (sp.size orelse 1) * c.font_size;
        const color = if (sp.color) |col| style.Computed.resolveColor(col, c.color, env.theme) else c.color;
        rects.clearRetainingCapacity();
        try lines.selectionRectsAligned(r[0], r[1], false, el.data.rich.width, el.data.rich.alignment, &rects, env.arena);
        for (rects.items) |b| {
            const line = lineAt(lines, b.y) orelse continue;
            const base_y = origin[1] + line.baseline;
            const x = @round((origin[0] + b.x) * env.scale) / env.scale;
            const w = @round(b.w * env.scale) / env.scale;
            const at = [_]struct { bool, f32 }{
                .{ deco.under, base_y + @max(1, 0.12 * em) },
                .{ deco.through, base_y - 0.3 * em },
                .{ deco.over, base_y - 0.85 * em },
            };
            for (at) |a| if (a[0]) {
                const y = @round(a[1] * env.scale) / env.scale;
                try sc.addQuad(env.gpa, .{ .x = x, .y = y, .w = w, .h = thick }, .{ .background = color });
            };
        }
    }
}

fn lineAt(lines: *const text.Layout, top: f32) ?text.Layout.Line {
    for (lines.lines.items) |l| if (l.top == top) return l;
    return null;
}

/// The box around span `i`, in the box's own coordinates, as the element last painted.
pub fn boundsOf(el: *const Element, arena: std.mem.Allocator, i: usize) error{OutOfMemory}!?scene.Bounds {
    const lines = el.lines orelse return null;
    const rich = el.data.rich;
    const r = range(lines, i) orelse return null;
    var rects: std.ArrayList(scene.Bounds) = .empty;
    defer rects.deinit(arena);
    try lines.selectionRectsAligned(r[0], r[1], false, rich.width, rich.alignment, &rects, arena);
    if (rects.items.len == 0) return null;
    var out = rects.items[0];
    for (rects.items[1..]) |b| {
        const x = @min(out.x, b.x);
        const y = @min(out.y, b.y);
        out = .{ .x = x, .y = y, .w = @max(out.x + out.w, b.x + b.w) - x, .h = @max(out.y + out.h, b.y + b.h) - y };
    }
    out.x += rich.origin[0];
    out.y += rich.origin[1];
    return out;
}

/// The link under the point, in the box's own coordinates (`Hit.local`), as the element last
/// painted.
pub fn linkAt(el: *const Element, gpa: std.mem.Allocator, x: f32, y: f32) ?u32 {
    if (el.kind != .rich) return null;
    const lines = el.lines orelse return null;
    const rich = el.data.rich;
    const px = x - rich.origin[0];
    const py = y - rich.origin[1];
    var rects: std.ArrayList(scene.Bounds) = .empty;
    defer rects.deinit(gpa);
    for (rich.spans, 0..) |sp, i| {
        const id = sp.link orelse continue;
        const r = range(lines, i) orelse continue;
        rects.clearRetainingCapacity();
        lines.selectionRectsAligned(r[0], r[1], false, rich.width, rich.alignment, &rects, gpa) catch return null;
        for (rects.items) |b| if (px >= b.x and px < b.x + b.w and py >= b.y and py < b.y + b.h) return id;
    }
    return null;
}
