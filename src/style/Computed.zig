//! An element's style with every value known except what layout decides: tokens looked up, em,
//! density and viewport units turned into pixels, colors mixed, and inherited properties taken
//! from the parent, as CSS computes values. Percentages stay as such for layout.

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const text = @import("text");
const v = @import("values.zig");
const deep_hash = @import("deep_hash.zig");
const deep_copy = @import("deep_copy.zig");
const Style = @import("Style.zig");
const Theme = @import("Theme.zig");
const Color = core.Color;
const Length = v.Length;

const Computed = @This();

display: v.Display = .block,
position: v.Position = .static,
box_sizing: v.BoxSizing = .border_box,
inset: Sides(Length) = .all(.auto_),
z: ?i16 = null,

width: Length = .auto_,
height: Length = .auto_,
/// Auto: a flex item's content-based minimum.
min_width: Length = .auto_,
min_height: Length = .auto_,
/// Auto: none.
max_width: Length = .auto_,
max_height: Length = .auto_,
/// Width over height for a box with one size auto; 0 for none.
aspect_ratio: f32 = 0,
padding: Sides(Length) = .all(.zero),
margin: Sides(Length) = .all(.zero),
/// Whole device pixels at `scale`.
border: Sides(f32) = .all(0),
scale: f32 = 1,
border_style: Sides(v.BorderStyle) = .all(.solid),

flex_direction: v.FlexDirection = .row,
flex_wrap: v.FlexWrap = .nowrap,
flex_grow: f32 = 0,
flex_shrink: f32 = 1,
flex_basis: Length = .auto_,
order: i16 = 0,
align_items: v.Align = .stretch,
align_self: v.Align = .auto,
align_content: v.Justify = .stretch,
justify_content: v.Justify = .stretch,
justify_items: v.Align = .stretch,
justify_self: v.Align = .auto,
row_gap: Length = .zero,
column_gap: Length = .zero,
grid_template_columns: []const Track = &.{},
grid_template_rows: []const Track = &.{},
grid_column: v.Place = .{},
grid_row: v.Place = .{},
grid_auto_flow: v.GridAutoFlow = .row,
/// Empty: `auto`.
grid_auto_columns: []const Track = &.{},
grid_auto_rows: []const Track = &.{},

overflow_x: v.Overflow = .visible,
overflow_y: v.Overflow = .visible,
/// The scrollbar gutters showing: the vertical bar's width on the right and the horizontal
/// bar's height at the bottom. The frame sets them from the scroll state; layout takes them
/// as border.
gutter: [2]f32 = .{ 0, 0 },

background: []const Fill = &.{},
/// Per layer, repeating; auto sizes are the padding box's.
background_size: []const [2]Length = &.{},
background_position: []const [2]Length = &.{},
border_color: Sides(Color) = .all(.transparent),
/// Top-left, top-right, bottom-right, bottom-left; percentages of the box.
radius: [4]Length = @splat(.zero),
clip_path: ClipPath = .none,
shadows: []const Shadow = &.{},
outline_width: f32 = 0,
/// The text color when null.
outline_color: ?Color = null,
outline_offset: f32 = 0,
opacity: f32 = 1,
transform: Transform = .{},
transform_origin: [2]Length = .{ .{ .pct = 50, .rel = true }, .{ .pct = 50, .rel = true } },
visibility: v.Visibility = .visible,
backdrop_blur: f32 = 0,
transitions: []const v.Transition = &.{},
/// The style transitions start from when the box first shows (`@starting-style`).
starting: ?*const Computed = null,
/// Overrides the delays in `transitions` when set.
transition_delay: ?v.Transition.Delay = null,
animations: []const Style.Animation = &.{},
/// Overrides the delays in `animations` when set.
animation_delay: ?Style.Animation.Delay = null,

// Inherited.
font: []const []const u8 = &.{},
font_size: f32 = 16,
font_weight: u16 = 400,
font_style: v.FontStyle = .normal,
color: Color = .black,
line_height: text.Layout.LineHeight = .normal,
letter_spacing: f32 = 0,
tab_size: f32 = 8,
font_features: []const v.FontFeature = &.{},
text_align: v.TextAlign = .start,
direction: v.Direction = .auto,
white_space: v.WhiteSpace = .normal,
writing_mode: v.WritingMode = .horizontal_tb,
text_transform: v.TextTransform = .none,
text_decoration: v.TextDecoration = .none,
text_shadows: []const Shadow = &.{},
cursor: v.Cursor = .default,
pointer_events: bool = true,
stroke_dasharray: []const f32 = &.{},
stroke_dashoffset: f32 = 0,
user_select: bool = true,
/// Null: the text color.
caret_color: ?Color = null,
/// Null: the text color at half its alpha.
placeholder_color: ?Color = null,
/// Null: `default_selection`.
selection_color: ?Color = null,
scrollbar: Scrollbar = .{},

text_overflow: v.TextOverflow = .clip,
object_fit: v.ObjectFit = .fill,
object_position: [2]Length = .{ .{ .pct = 50, .rel = true }, .{ .pct = 50, .rel = true } },
field_sizing: v.FieldSizing = .fixed,
touch_action: v.TouchAction = .auto,
line_clamp: u8 = 0,

pub fn Sides(comptime T: type) type {
    return struct {
        top: T,
        right: T,
        bottom: T,
        left: T,

        pub fn all(x: T) @This() {
            return .{ .top = x, .right = x, .bottom = x, .left = x };
        }
    };
}

pub const ColorStop = struct { color: Color, at: ?Length };

/// When no style sets one: a thin rounded thumb in a 10px gutter.
pub const Scrollbar = struct {
    size: f32 = 10,
    track: Color = .transparent,
    thumb: Color = .{ .r = 0.5, .g = 0.5, .b = 0.5, .a = 0.5 },
    thumb_inset: f32 = 3,
    thumb_radius: f32 = 10,
    /// Arrow buttons at both ends, this long; then the thumb is inset only across the bar.
    buttons: f32 = 0,
    arrow: Color = .transparent,
    /// The thumb and arrow colors while pressed, when they change.
    thumb_pressed: ?Color = null,
    arrow_pressed: ?Color = null,
    overlay: bool = false,
    auto_hide: bool = false,

    /// Chromium's own scrollbar on Linux, in a light color scheme: what the viewport shows
    /// when the page styles none.
    pub const chromium: Scrollbar = .{
        .size = 15,
        .track = .rgba8(0xFC, 0xFC, 0xFC, 1),
        .thumb = .rgba8(0x8B, 0x8B, 0x8B, 1),
        .thumb_inset = 3,
        .thumb_radius = 7.5,
        .buttons = 18,
        .arrow = .rgba8(0x8B, 0x8B, 0x8B, 1),
        .thumb_pressed = .rgba8(0x63, 0x63, 0x63, 1),
        .arrow_pressed = .rgba8(0x63, 0x63, 0x63, 1),
    };
};

pub const Fill = union(enum) {
    solid: Color,
    linear: struct { deg: f32, stops: []const ColorStop, repeating: bool },
    radial: struct { circle: bool, size: ?[2]Length, at: [2]Length, stops: []const ColorStop, repeating: bool },
    svg: *const scene.Svg,
};

pub const Shadow = struct { x: f32, y: f32, blur: f32, spread: f32, color: Color, inset: bool };

/// A `clip-path` shape with its lengths resolved: radii are top-left, top-right, bottom-right,
/// bottom-left; edges top, right, bottom, left.
pub const ClipPath = union(enum) {
    none,
    inset: struct { edges: [4]Length, radius: [4]Length },
    circle: struct { r: ?Length, at: [2]Length },
    ellipse: struct { r: [2]?Length, at: [2]Length },
    polygon: []const [2]Length,
};

pub const Transform = struct {
    x: Length = .zero,
    y: Length = .zero,
    sx: f32 = 1,
    sy: f32 = 1,
    deg: f32 = 0,

    pub fn isIdentity(t: Transform) bool {
        return t.x.px == 0 and t.x.pct == 0 and t.y.px == 0 and t.y.pct == 0 and t.sx == 1 and t.sy == 1 and t.deg == 0;
    }
};

/// `t` with its lengths resolved against the font size `em` and the context.
pub fn resolveTransform(t: v.Transform, em: f32, cx: Context) Transform {
    return .{ .x = length(t.x, em, cx), .y = length(t.y, em, cx), .sx = t.sx, .sy = t.sy, .deg = t.deg };
}

pub const Sizing = union(enum) { len: Length, fr: f32, auto, min_content, max_content };

pub const Track = union(enum) {
    len: Length,
    fr: f32,
    auto,
    min_content,
    max_content,
    minmax: struct { min: Sizing, max: Sizing },
    fit_content: Length,
    table,
};

pub const Context = struct {
    theme: *const Theme,
    /// Holds the computed paints, shadows and tracks: the frame arena.
    arena: std.mem.Allocator,
    /// The window's logical size, for `vw` and `vh`.
    viewport: [2]f32,
    /// Root element's computed font size in px, for `rem` units.
    root_font_size: f32 = 16,
    /// Device pixels per logical pixel, which border widths are whole numbers of.
    scale: f32 = 1,
};

/// A border's width as browsers use it, in layout as in paint: down to whole device pixels, and
/// at least one if it has any.
pub fn borderWidth(w: f32, scale: f32) f32 {
    if (!(w > 0)) return 0;
    // One already whole stays as it is.
    return @max(1, @floor(w * scale + 1e-3)) / scale;
}

pub fn compute(s: *const Style, parent: ?*const Computed, cx: Context) error{OutOfMemory}!Computed {
    var c: Computed = .{ .scale = cx.scale };
    if (parent) |p| {
        c.font = p.font;
        c.font_size = p.font_size;
        c.font_weight = p.font_weight;
        c.font_style = p.font_style;
        c.color = p.color;
        c.line_height = p.line_height;
        c.letter_spacing = p.letter_spacing;
        c.tab_size = p.tab_size;
        c.font_features = p.font_features;
        c.text_align = p.text_align;
        c.direction = p.direction;
        c.white_space = p.white_space;
        c.writing_mode = p.writing_mode;
        c.text_transform = p.text_transform;
        c.text_decoration = p.text_decoration;
        c.text_shadows = p.text_shadows;
        c.cursor = p.cursor;
        c.pointer_events = p.pointer_events;
        c.user_select = p.user_select;
        c.caret_color = p.caret_color;
        c.placeholder_color = p.placeholder_color;
        c.selection_color = p.selection_color;
        c.visibility = p.visibility;
        c.stroke_dasharray = p.stroke_dasharray;
        c.stroke_dashoffset = p.stroke_dashoffset;
        c.scrollbar = p.scrollbar;
    }
    const parent_size = c.font_size;
    if (s.font_size) |fs| c.font_size = @max(0, fontSize(fs, parent_size, cx));
    const em = c.font_size;
    if (s.font) |f| c.font = switch (f) {
        .token => |t| cx.theme.font(t),
        .stack => |stack| try deep_copy.copy(cx.arena, stack),
    };
    if (s.font_weight) |w| c.font_weight = w;
    set(&c.font_style, s.font_style);
    // `currentColor` in `color` is the inherited color.
    if (s.color) |col| c.color = resolveColor(col, c.color, cx.theme);
    if (s.line_height) |lh| c.line_height = switch (lh) {
        .normal => .normal,
        .factor => |f| .{ .factor = f },
        .len => |l| .{ .px = length(l, em, cx).of(em) },
    };
    if (s.letter_spacing) |l| c.letter_spacing = length(l, em, cx).px;
    if (s.tab_size) |n| c.tab_size = @max(0, n);
    // Copied, as the style it comes from may be a view's, gone when the view renders again.
    if (s.font_features) |f| c.font_features = try cx.arena.dupe(v.FontFeature, f);
    set(&c.text_align, s.text_align);
    set(&c.direction, s.direction);
    set(&c.white_space, s.white_space);
    set(&c.writing_mode, s.writing_mode);
    set(&c.text_transform, s.text_transform);
    set(&c.text_decoration, s.text_decoration);
    set(&c.cursor, s.cursor);
    set(&c.pointer_events, s.pointer_events);
    if (s.stroke_dasharray) |d| c.stroke_dasharray = try cx.arena.dupe(f32, d);
    set(&c.stroke_dashoffset, s.stroke_dashoffset);
    set(&c.user_select, s.user_select);
    set(&c.text_overflow, s.text_overflow);
    set(&c.object_fit, s.object_fit);
    if (s.object_position) |pos| c.object_position = .{ length(pos[0], em, cx), length(pos[1], em, cx) };
    set(&c.field_sizing, s.field_sizing);
    set(&c.touch_action, s.touch_action);
    set(&c.line_clamp, s.line_clamp);

    set(&c.display, s.display);
    set(&c.position, s.position);
    set(&c.box_sizing, s.box_sizing);
    set(&c.z, s.z);
    c.inset = sides(s.inset, c.inset, em, cx);
    inline for (.{ "width", "height", "min_width", "min_height", "max_width", "max_height", "flex_basis" }) |name| {
        if (@field(s, name)) |l| @field(c, name) = length(l, em, cx);
    }
    set(&c.aspect_ratio, s.aspect_ratio);
    c.padding = sides(s.padding, c.padding, em, cx);
    c.margin = sides(s.margin, c.margin, em, cx);
    inline for (.{ "top", "right", "bottom", "left" }) |side| {
        if (@field(s.border.width, side)) |w| @field(c.border, side) = borderWidth(pixels(w, em, cx), cx.scale);
    }

    set(&c.flex_direction, s.flex_direction);
    set(&c.flex_wrap, s.flex_wrap);
    if (s.flex_grow) |g| c.flex_grow = @max(0, g);
    if (s.flex_shrink) |g| c.flex_shrink = @max(0, g);
    set(&c.order, s.order);
    set(&c.align_items, s.align_items);
    set(&c.align_self, s.align_self);
    set(&c.align_content, s.align_content);
    set(&c.justify_content, s.justify_content);
    set(&c.justify_items, s.justify_items);
    set(&c.justify_self, s.justify_self);
    if (s.row_gap orelse s.gap) |g| c.row_gap = length(g, em, cx);
    if (s.column_gap orelse s.gap) |g| c.column_gap = length(g, em, cx);
    if (s.grid_template_columns) |t| c.grid_template_columns = try tracks(t, em, cx);
    if (s.grid_template_rows) |t| c.grid_template_rows = try tracks(t, em, cx);
    set(&c.grid_column, s.grid_column);
    set(&c.grid_row, s.grid_row);
    set(&c.grid_auto_flow, s.grid_auto_flow);
    if (s.grid_auto_columns) |t| c.grid_auto_columns = try tracks(t, em, cx);
    if (s.grid_auto_rows) |t| c.grid_auto_rows = try tracks(t, em, cx);

    if (s.overflow_x orelse s.overflow) |o| c.overflow_x = o;
    if (s.overflow_y orelse s.overflow) |o| c.overflow_y = o;
    if (s.scrollbar) |sb| c.scrollbar = resolveScrollbar(sb, c.color, em, cx);

    if (s.background) |*b| c.background = try fillList(b.paints(), c.color, em, cx);
    if (s.background_size) |l| c.background_size = try lengthPairs(l, em, cx);
    if (s.background_position) |l| c.background_position = try lengthPairs(l, em, cx);
    inline for (.{ "top", "right", "bottom", "left" }) |side| {
        if (@field(s.border.color, side)) |col| @field(c.border_color, side) = resolveColor(col, c.color, cx.theme);
        if (@field(s.border.style, side)) |st| @field(c.border_style, side) = st;
    }
    inline for (.{ "top_left", "top_right", "bottom_right", "bottom_left" }, 0..) |corner, i| {
        if (@field(s.radius, corner)) |l| {
            c.radius[i] = length(l, em, cx);
            // Less than none, as `r.plus(.px(-2))` may be.
            if (!c.radius[i].relative()) c.radius[i].px = @max(0, c.radius[i].px);
        }
    }
    if (s.text_shadow) |l| c.text_shadows = try shadowList(l, c.color, em, cx);
    if (s.shadow) |sh| c.shadows = try shadowList(switch (sh) {
        .list => |l| l,
        .token => |t| cx.theme.shadow(t),
    }, c.color, em, cx);
    if (s.outline.width) |w| c.outline_width = @max(0, pixels(w, em, cx));
    if (s.outline.offset) |o| c.outline_offset = pixels(o, em, cx);
    if (s.outline.color) |col| c.outline_color = resolveColor(col, c.color, cx.theme);
    if (s.caret_color) |col| c.caret_color = resolveColor(col, c.color, cx.theme);
    if (s.placeholder_color) |col| c.placeholder_color = resolveColor(col, c.color, cx.theme);
    if (s.selection_color) |col| c.selection_color = resolveColor(col, c.color, cx.theme);
    if (s.opacity) |o| c.opacity = std.math.clamp(o, 0, 1);
    if (s.transform) |t| c.transform = resolveTransform(t, em, cx);
    if (s.transform_origin) |o| c.transform_origin = .{ length(o[0], em, cx), length(o[1], em, cx) };
    if (s.clip_path) |cp| c.clip_path = switch (cp) {
        .none => .none,
        .inset => |i| .{ .inset = .{
            .edges = .{ optLength(i.edges.top, em, cx), optLength(i.edges.right, em, cx), optLength(i.edges.bottom, em, cx), optLength(i.edges.left, em, cx) },
            .radius = .{ optLength(i.radius.top_left, em, cx), optLength(i.radius.top_right, em, cx), optLength(i.radius.bottom_right, em, cx), optLength(i.radius.bottom_left, em, cx) },
        } },
        .circle => |ci| .{ .circle = .{ .r = if (ci.r) |r| length(r, em, cx) else null, .at = .{ length(ci.at[0], em, cx), length(ci.at[1], em, cx) } } },
        .ellipse => |e| .{ .ellipse = .{
            .r = .{ if (e.r[0]) |r| length(r, em, cx) else null, if (e.r[1]) |r| length(r, em, cx) else null },
            .at = .{ length(e.at[0], em, cx), length(e.at[1], em, cx) },
        } },
        .polygon => |pts| blk: {
            const out = try cx.arena.alloc([2]Length, pts.len);
            for (pts, out) |q, *o| o.* = .{ length(q[0], em, cx), length(q[1], em, cx) };
            break :blk .{ .polygon = out };
        },
    };
    set(&c.visibility, s.visibility);
    if (s.backdrop_blur) |b| c.backdrop_blur = pixels(b, em, cx);
    // Kept as long as the computed style, which may outlive the style it came from.
    if (s.transition) |t| c.transitions = try deep_copy.copy(cx.arena, t);
    if (s.transition_delay) |d| c.transition_delay = d;
    if (s.animation) |a| c.animations = try deep_copy.copy(cx.arena, a);
    if (s.animation_delay) |d| c.animation_delay = d;
    return c;
}

fn set(dst: anytype, src: anytype) void {
    if (src) |x| dst.* = x;
}

fn lengthPairs(in: []const [2]v.Len, em: f32, cx: Context) error{OutOfMemory}![]const [2]Length {
    const out = try cx.arena.alloc([2]Length, in.len);
    for (in, out) |l, *o| o.* = .{ length(l[0], em, cx), length(l[1], em, cx) };
    return out;
}

fn optLength(l: ?v.Len, em: f32, cx: Context) Length {
    return if (l) |x| length(x, em, cx) else .zero;
}

/// A length that has no reference size, such as a border's: percentages of it are nothing.
pub fn pixels(l: v.Len, em: f32, cx: Context) f32 {
    return length(l, em, cx).px;
}

pub fn length(l: v.Len, em: f32, cx: Context) Length {
    return switch (l) {
        .auto => .auto_,
        .calc => |c| calc(c, em, cx),
        .min_content => .{ .content = .min },
        .max_content => .{ .content = .max },
        .fit_content => .{ .content = .fit },
        .fit_content_to => |c| blk: {
            var out = calc(c, em, cx);
            out.content = .fit_to;
            break :blk out;
        },
    };
}

fn calc(c: v.Len.Calc, em: f32, cx: Context) Length {
    return .{
        .px = c.px + c.d * cx.theme.density + c.em * em + c.rem * cx.root_font_size +
            c.vw * cx.viewport[0] / 100 + c.vh * cx.viewport[1] / 100 +
            if (c.token) |t| cx.theme.length(t) else 0,
        .pct = c.pct,
        .rel = c.rel or c.pct != 0,
    };
}

/// Resolves a style `Scrollbar` into concrete colors and geometry.
pub fn resolveScrollbar(sb: v.Scrollbar, current: Color, em: f32, cx: Context) Scrollbar {
    const theme = cx.theme;
    return .{
        .size = pixels(sb.size, em, cx),
        .track = resolveColor(sb.track, current, theme),
        .thumb = resolveColor(sb.thumb, current, theme),
        .thumb_inset = pixels(sb.thumb_inset, em, cx),
        .thumb_radius = pixels(sb.thumb_radius, em, cx),
        .buttons = pixels(sb.buttons, em, cx),
        .arrow = resolveColor(sb.arrow, current, theme),
        .thumb_pressed = if (sb.thumb_pressed) |tp| resolveColor(tp, current, theme) else null,
        .arrow_pressed = if (sb.arrow_pressed) |ap| resolveColor(ap, current, theme) else null,
        .overlay = sb.overlay,
        .auto_hide = sb.auto_hide,
    };
}

/// `font-size` takes em and % of the parent's size.
fn fontSize(l: v.Len, parent: f32, cx: Context) f32 {
    const r = length(l, parent, cx);
    return if (r.auto) parent else r.of(parent);
}

fn sides(e: v.Edges(v.Len), base: Sides(Length), em: f32, cx: Context) Sides(Length) {
    var out = base;
    inline for (.{ "top", "right", "bottom", "left" }) |side| {
        if (@field(e, side)) |l| @field(out, side) = length(l, em, cx);
    }
    return out;
}

/// A color reference against the theme, with `current` as `currentColor`.
pub fn resolveColor(ref: v.ColorRef, current: Color, theme: *const Theme) Color {
    return switch (ref) {
        .color => |c| c,
        .token => |t| theme.color(t),
        .named => |n| theme.named.get(n),
        .current => current,
        .mix => |m| mix(m, current, theme),
    };
}

/// CSS Color 5 `color-mix()`: percentages that sum under 100% scale the alpha.
fn mix(m: *const v.Mix, current: Color, theme: *const Theme) Color {
    const a = resolveColor(m.a, current, theme);
    const b = resolveColor(m.b, current, theme);
    const pa = std.math.clamp(m.a_pct, 0, 100);
    const pb = std.math.clamp(m.b_pct orelse 100 - pa, 0, 100);
    const sum = pa + pb;
    if (sum <= 0) return .transparent;
    var out = Color.mix(a, pa / sum, b);
    if (sum < 100) out.a *= sum / 100;
    return out;
}

fn fillList(layers: []const v.Paint, current: Color, em: f32, cx: Context) error{OutOfMemory}![]const Fill {
    var n: usize = 0;
    for (layers) |p| n += if (p == .token) cx.theme.paint(p.token).len else 1;
    const out = try cx.arena.alloc(Fill, n);
    var i: usize = 0;
    for (layers) |p| {
        const expanded: []const v.Paint = if (p == .token) cx.theme.paint(p.token) else (&p)[0..1];
        for (expanded) |q| {
            out[i] = try fill(q, current, em, cx);
            i += 1;
        }
    }
    return out;
}

fn fill(p: v.Paint, current: Color, em: f32, cx: Context) error{OutOfMemory}!Fill {
    return switch (p) {
        .solid => |c| .{ .solid = resolveColor(c, current, cx.theme) },
        .linear => |g| .{ .linear = .{ .deg = g.deg, .stops = try stops(g.stops, current, em, cx), .repeating = g.repeating } },
        .radial => |g| .{ .radial = .{
            .circle = g.circle,
            .size = if (g.size) |sz| .{ length(sz[0], em, cx), length(sz[1], em, cx) } else null,
            .at = .{ length(g.at[0], em, cx), length(g.at[1], em, cx) },
            .stops = try stops(g.stops, current, em, cx),
            .repeating = g.repeating,
        } },
        .svg => |doc| .{ .svg = doc },
        // Tokens are expanded by `fillList`; a token inside a token's paints is not.
        .token => .{ .solid = .transparent },
    };
}

fn stops(list: []const v.Stop, current: Color, em: f32, cx: Context) error{OutOfMemory}![]const ColorStop {
    const out = try cx.arena.alloc(ColorStop, list.len);
    for (list, out) |s, *o| o.* = .{
        .color = resolveColor(s.color, current, cx.theme),
        .at = if (s.at) |at| length(at, em, cx) else null,
    };
    return out;
}

fn shadowList(list: []const v.Shadow, current: Color, em: f32, cx: Context) error{OutOfMemory}![]const Shadow {
    const out = try cx.arena.alloc(Shadow, list.len);
    for (list, out) |s, *o| o.* = .{
        .x = pixels(s.x, em, cx),
        .y = pixels(s.y, em, cx),
        .blur = pixels(s.blur, em, cx),
        .spread = pixels(s.spread, em, cx),
        .color = resolveColor(s.color, current, cx.theme),
        .inset = s.inset,
    };
    return out;
}

fn sizing(s: v.Track.Sizing, em: f32, cx: Context) Sizing {
    return switch (s) {
        .len => |l| .{ .len = length(l, em, cx) },
        .fr => |f| .{ .fr = f },
        .auto => .auto,
        .min_content => .min_content,
        .max_content => .max_content,
    };
}

fn tracks(list: []const v.Track, em: f32, cx: Context) error{OutOfMemory}![]const Track {
    const out = try cx.arena.alloc(Track, list.len);
    for (list, out) |t, *o| o.* = switch (t) {
        .len => |l| .{ .len = length(l, em, cx) },
        .fr => |f| .{ .fr = f },
        .auto => .auto,
        .min_content => .min_content,
        .max_content => .max_content,
        .minmax => |m| .{ .minmax = .{ .min = sizing(m.min, em, cx), .max = sizing(m.max, em, cx) } },
        .fit_content => |l| .{ .fit_content = length(l, em, cx) },
        .table => .table,
    };
    return out;
}

fn lengthEql(a: Length, b: Length) bool {
    return a.px == b.px and a.pct == b.pct and a.auto == b.auto and a.rel == b.rel and a.content == b.content;
}

fn sidesLenEql(a: Sides(Length), b: Sides(Length)) bool {
    return lengthEql(a.top, b.top) and lengthEql(a.right, b.right) and lengthEql(a.bottom, b.bottom) and lengthEql(a.left, b.left);
}

fn sidesF32Eql(a: Sides(f32), b: Sides(f32)) bool {
    return a.top == b.top and a.right == b.right and a.bottom == b.bottom and a.left == b.left;
}

fn sizingEql(a: Sizing, b: Sizing) bool {
    if (@backingInt(a) != @backingInt(b)) return false;
    return switch (a) {
        .len => |l| lengthEql(l, b.len),
        .fr => |f| f == b.fr,
        .auto, .min_content, .max_content => true,
    };
}

fn trackEql(a: Track, b: Track) bool {
    if (@backingInt(a) != @backingInt(b)) return false;
    return switch (a) {
        .len => |l| lengthEql(l, b.len),
        .fr => |f| f == b.fr,
        .auto, .min_content, .max_content, .table => true,
        .minmax => |m| sizingEql(m.min, b.minmax.min) and sizingEql(m.max, b.minmax.max),
        .fit_content => |l| lengthEql(l, b.fit_content),
    };
}

fn tracksEql(a: []const Track, b: []const Track) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!trackEql(x, y)) return false;
    return true;
}

fn fontStackEql(a: []const []const u8, b: []const []const u8) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!std.mem.eql(u8, x, y)) return false;
    return true;
}

fn lineHeightEql(a: text.Layout.LineHeight, b: text.Layout.LineHeight) bool {
    if (@backingInt(a) != @backingInt(b)) return false;
    return switch (a) {
        .normal => true,
        .px => |x| x == b.px,
        .factor => |x| x == b.factor,
    };
}

fn colorEql(a: Color, b: Color) bool {
    return a.r == b.r and a.g == b.g and a.b == b.b and a.a == b.a;
}

fn optColorEql(a: ?Color, b: ?Color) bool {
    if (a == null or b == null) return a == null and b == null;
    return colorEql(a.?, b.?);
}

fn scrollbarEql(a: Scrollbar, b: Scrollbar) bool {
    return a.size == b.size and colorEql(a.track, b.track) and colorEql(a.thumb, b.thumb) and
        a.thumb_inset == b.thumb_inset and a.thumb_radius == b.thumb_radius and a.buttons == b.buttons and
        colorEql(a.arrow, b.arrow) and optColorEql(a.thumb_pressed, b.thumb_pressed) and
        optColorEql(a.arrow_pressed, b.arrow_pressed) and a.overlay == b.overlay and a.auto_hide == b.auto_hide;
}

fn normF32(v_in: f32) f32 {
    return if (v_in == 0) 0 else v_in;
}

/// Whether two computed styles produce the exact same layout (and containing-block behavior).
pub fn layoutEqual(a: *const Computed, b: *const Computed) bool {
    return a.display == b.display and
        a.field_sizing == b.field_sizing and
        a.position == b.position and
        a.box_sizing == b.box_sizing and
        sidesLenEql(a.inset, b.inset) and
        lengthEql(a.width, b.width) and
        a.aspect_ratio == b.aspect_ratio and
        lengthEql(a.height, b.height) and
        lengthEql(a.min_width, b.min_width) and
        lengthEql(a.min_height, b.min_height) and
        lengthEql(a.max_width, b.max_width) and
        lengthEql(a.max_height, b.max_height) and
        sidesLenEql(a.padding, b.padding) and
        sidesLenEql(a.margin, b.margin) and
        sidesF32Eql(a.border, b.border) and
        a.flex_direction == b.flex_direction and
        a.flex_wrap == b.flex_wrap and
        a.flex_grow == b.flex_grow and
        a.flex_shrink == b.flex_shrink and
        lengthEql(a.flex_basis, b.flex_basis) and
        a.order == b.order and
        a.align_items == b.align_items and
        a.align_self == b.align_self and
        a.align_content == b.align_content and
        a.justify_content == b.justify_content and
        a.justify_items == b.justify_items and
        a.justify_self == b.justify_self and
        lengthEql(a.row_gap, b.row_gap) and
        lengthEql(a.column_gap, b.column_gap) and
        tracksEql(a.grid_template_columns, b.grid_template_columns) and
        tracksEql(a.grid_template_rows, b.grid_template_rows) and
        std.meta.eql(a.grid_column, b.grid_column) and
        std.meta.eql(a.grid_row, b.grid_row) and
        a.grid_auto_flow == b.grid_auto_flow and
        tracksEql(a.grid_auto_columns, b.grid_auto_columns) and
        tracksEql(a.grid_auto_rows, b.grid_auto_rows) and
        a.overflow_x == b.overflow_x and
        a.overflow_y == b.overflow_y and
        a.gutter[0] == b.gutter[0] and
        a.gutter[1] == b.gutter[1] and
        a.scrollbar.size == b.scrollbar.size and
        a.scrollbar.overlay == b.scrollbar.overlay and
        a.transform.isIdentity() == b.transform.isIdentity() and
        (a.backdrop_blur > 0) == (b.backdrop_blur > 0) and
        fontStackEql(a.font, b.font) and
        a.font_size == b.font_size and
        a.font_weight == b.font_weight and
        a.font_style == b.font_style and
        lineHeightEql(a.line_height, b.line_height) and
        a.letter_spacing == b.letter_spacing and
        a.tab_size == b.tab_size and
        featuresEql(a.font_features, b.font_features) and
        a.white_space == b.white_space and
        a.direction == b.direction and
        a.writing_mode == b.writing_mode and
        a.text_transform == b.text_transform and
        a.text_overflow == b.text_overflow and
        a.line_clamp == b.line_clamp;
}

/// A hash of what `layoutEqual` compares, but for the gutter, which changes with the bars.
pub fn layoutHash(c: *const Computed) u128 {
    var h: deep_hash.Hasher = .init(0);
    inline for (.{
        "display",            "field_sizing",   "position",      "box_sizing",     "inset",             "width",
        "aspect_ratio",       "height",         "min_width",     "min_height",     "max_width",         "max_height",
        "padding",            "margin",         "border",        "flex_direction", "flex_wrap",         "flex_grow",
        "flex_shrink",        "flex_basis",     "order",         "align_items",    "align_self",        "align_content",
        "justify_content",    "justify_items",  "justify_self",  "row_gap",        "column_gap",        "grid_template_columns",
        "grid_template_rows", "grid_column",    "grid_row",      "grid_auto_flow", "grid_auto_columns", "grid_auto_rows",
        "overflow_x",         "overflow_y",     "font",          "font_size",      "font_weight",       "font_style",
        "line_height",        "letter_spacing", "tab_size",      "font_features",  "white_space",       "direction",
        "writing_mode",       "text_transform", "text_overflow", "line_clamp",
    }) |name| deep_hash.deep(&h, @field(c, name));
    deep_hash.deep(&h, .{ c.scrollbar.size, c.scrollbar.overlay, c.transform.isIdentity(), c.backdrop_blur > 0 });
    return h.final128();
}

fn featuresEql(a: []const v.FontFeature, b: []const v.FontFeature) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!std.mem.eql(u8, &x.tag, &y.tag) or x.value != y.value) return false;
    return true;
}

fn textShadowsEql(a: []const Shadow, b: []const Shadow) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (x.x != y.x or x.y != y.y or x.blur != y.blur or !colorEql(x.color, y.color)) return false;
    return true;
}

/// Whether all CSS-inherited properties match.
pub fn inheritedEqual(a: *const Computed, b: *const Computed) bool {
    return fontStackEql(a.font, b.font) and
        a.font_size == b.font_size and
        a.font_weight == b.font_weight and
        a.font_style == b.font_style and
        colorEql(a.color, b.color) and
        lineHeightEql(a.line_height, b.line_height) and
        a.letter_spacing == b.letter_spacing and
        a.tab_size == b.tab_size and
        featuresEql(a.font_features, b.font_features) and
        a.text_align == b.text_align and
        a.direction == b.direction and
        a.white_space == b.white_space and
        a.text_transform == b.text_transform and
        a.text_decoration == b.text_decoration and
        a.writing_mode == b.writing_mode and
        textShadowsEql(a.text_shadows, b.text_shadows) and
        a.cursor == b.cursor and
        a.pointer_events == b.pointer_events and
        a.user_select == b.user_select and
        optColorEql(a.caret_color, b.caret_color) and
        optColorEql(a.placeholder_color, b.placeholder_color) and
        optColorEql(a.selection_color, b.selection_color) and
        a.visibility == b.visibility and
        std.mem.eql(f32, a.stroke_dasharray, b.stroke_dasharray) and
        a.stroke_dashoffset == b.stroke_dashoffset and
        scrollbarEql(a.scrollbar, b.scrollbar);
}

/// Hash of all CSS-inherited properties for invalidating cached descendant styles.
pub fn inheritedHash(c: *const Computed) u64 {
    const bar = &c.scrollbar;
    const line_height: f32 = switch (c.line_height) {
        .normal => 0,
        .px => |x| x,
        .factor => |x| x,
    };
    const tags = [_]u8{
        @backingInt(c.line_height),
        @backingInt(c.font_style),
        @backingInt(c.text_align),
        @backingInt(c.direction),
        @backingInt(c.white_space),
        @backingInt(c.writing_mode),
        @backingInt(c.text_transform),
        @bitCast(c.text_decoration),
        @backingInt(c.cursor),
        @intFromBool(c.pointer_events),
        @intFromBool(c.user_select),
        @backingInt(c.visibility),
        @intFromBool(bar.overlay),
        @intFromBool(bar.auto_hide),
        @truncate(c.font_weight),
        @truncate(c.font_weight >> 8),
    };
    const lens = [_]u32{ @intCast(c.font.len), @intCast(c.font_features.len), @intCast(c.text_shadows.len), @intCast(c.stroke_dasharray.len) };
    // In one go: a hash call for each field costs several times as much.
    const fixed = lens ++ @as([4]u32, @bitCast(tags)) ++
        floatWords(.{ c.font_size, line_height, c.letter_spacing, c.tab_size, c.stroke_dashoffset, bar.size, bar.thumb_inset, bar.thumb_radius, bar.buttons }) ++
        colorWords(c.color) ++ colorWords(bar.track) ++ colorWords(bar.thumb) ++ colorWords(bar.arrow) ++
        optColorWords(c.caret_color) ++ optColorWords(c.placeholder_color) ++ optColorWords(c.selection_color) ++
        optColorWords(bar.thumb_pressed) ++ optColorWords(bar.arrow_pressed);
    var h = std.hash.Wyhash.hash(0x1a4e_9001, std.mem.asBytes(&fixed));
    for (c.font) |f| h = std.hash.Wyhash.hash(h, f);
    for (c.font_features) |f| h = std.hash.Wyhash.hash(h, std.mem.asBytes(&[_]u32{ std.mem.readInt(u32, &f.tag, .big), f.value }));
    for (c.text_shadows) |s| h = std.hash.Wyhash.hash(h, std.mem.asBytes(&(floatWords(.{ s.x, s.y, s.blur }) ++ colorWords(s.color))));
    for (c.stroke_dasharray) |d| h = std.hash.Wyhash.hash(h, std.mem.asBytes(&floatWords(.{d})));
    return h;
}

/// The bits of `values`, with one zero.
fn floatWords(values: anytype) [values.len]u32 {
    var out: [values.len]u32 = undefined;
    inline for (values, &out) |x, *o| o.* = @bitCast(normF32(x));
    return out;
}

fn colorWords(c: Color) [4]u32 {
    return floatWords(.{ c.r, c.g, c.b, c.a });
}

fn optColorWords(c: ?Color) [5]u32 {
    return if (c) |col| [1]u32{1} ++ colorWords(col) else @splat(0);
}

const testing = std.testing;

const Tok = struct {
    const panel: v.ColorToken = @fromBackingInt(@intCast(0));
    const accent: v.ColorToken = @fromBackingInt(@intCast(1));
    const r_md: v.LenToken = @fromBackingInt(@intCast(0));
    const fs: v.LenToken = @fromBackingInt(@intCast(1));
    const ui: v.FontToken = @fromBackingInt(@intCast(0));
};

const test_theme: Theme = .{
    .colors = &.{ .hex("#1b1b1b"), .hex("#ffffff") },
    .lengths = &.{ 10, 14 },
    .fonts = &.{&.{ "Outfit", "sans-serif" }},
    .density = 0.78,
};

test "border widths are whole device pixels, and one at least" {
    try testing.expectEqual(@as(f32, 0.5), borderWidth(0.3, 2));
    try testing.expectEqual(@as(f32, 1.5), borderWidth(1.6, 2));
    try testing.expectEqual(@as(f32, 0.8), borderWidth(1, 1.25));
    try testing.expectEqual(@as(f32, 0), borderWidth(0, 2));
    try testing.expectEqual(@as(f32, 0), borderWidth(-1, 2));
    // Rounded again, as when it is animated, it stays.
    for ([_]f32{ 1, 1.1, 1.25, 1.5, 1.75, 2.25, 3 }) |scale| for (1..20) |w| {
        const once = borderWidth(@floatFromInt(w), scale);
        try testing.expectEqual(once, borderWidth(once, scale));
    };
}

test "lengths resolve tokens, density, em and keep percentages" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const cx: Context = .{ .theme = &test_theme, .arena = arena.allocator(), .viewport = .{ 1000, 800 } };
    const root = try compute(&.{ .font = .{ .token = Tok.ui }, .font_size = .token(Tok.fs), .color = .{ .token = Tok.accent } }, null, cx);
    try testing.expectEqual(@as(f32, 14), root.font_size);
    try testing.expectEqualStrings("Outfit", root.font[0]);

    const btn = try compute(&.{
        .height = .d(36),
        .padding = .xy(.d(14), .zero),
        .font_size = .em(0.93),
        .radius = .all(.token(Tok.r_md)),
        .width = Len.pct(100).plus(.px(-32)),
        .max_width = .vw(50),
        .letter_spacing = .em(0.1),
    }, &root, cx);
    try testing.expectApproxEqAbs(@as(f32, 28.08), btn.height.px, 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 10.92), btn.padding.left.px, 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 13.02), btn.font_size, 1e-4);
    try testing.expectEqual(@as(f32, 10), btn.radius[2].px);
    try testing.expectEqual(@as(f32, 100), btn.width.pct);
    try testing.expectEqual(@as(f32, -32), btn.width.px);
    try testing.expectEqual(@as(f32, 500), btn.max_width.px);
    // em in other properties is the element's own font size.
    try testing.expectApproxEqAbs(@as(f32, 1.302), btn.letter_spacing, 1e-4);
    // Inherited.
    try testing.expectEqualStrings("Outfit", btn.font[0]);
    try testing.expect(btn.color.eql8(.white));
}

const Len = v.Len;

test "color-mix mixes premultiplied, and percentages under 100% scale alpha" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const cx: Context = .{ .theme = &test_theme, .arena = arena.allocator(), .viewport = .{ 0, 0 } };
    const c = try compute(&.{
        .color = .{ .token = Tok.panel },
        .background = .{ .layers = &.{
            .color(.mixed(.{ .token = Tok.accent }, 30, .transparent)),
            .color(.{ .mix = &.{ .a = .{ .token = Tok.panel }, .a_pct = 88, .b = .{ .token = Tok.accent }, .b_pct = 5 } }),
            .color(.current),
        } },
        .shadow = .{ .list = &.{.{ .y = .px(14), .blur = .px(34), .color = .current }} },
    }, null, cx);
    // White at 30% over transparent keeps white, at 30% alpha.
    try testing.expect(c.background[0].solid.eql8(Color.white.withAlpha(0.3)));
    const m = c.background[1].solid;
    try testing.expectApproxEqAbs(@as(f32, 0.93), m.a, 1e-5);
    const want: f32 = (27.0 / 255.0) * (88.0 / 93.0) + 5.0 / 93.0;
    try testing.expectApproxEqAbs(want, m.r, 1e-5);
    try testing.expect(c.background[2].solid.eql8(.hex("#1b1b1b")));
    try testing.expect(c.shadows[0].color.eql8(.hex("#1b1b1b")));
}

test "layoutEqual ignores visual-only changes and detects layout or CB changes" {
    const a: Computed = .{ .width = .{ .px = 100 }, .background = &.{.{ .solid = .black }}, .opacity = 1 };
    var b = a;
    b.background = &.{.{ .solid = .white }};
    b.color = .white;
    b.opacity = 0.5;
    b.border_color = .all(.white);
    b.cursor = .pointer;
    try testing.expect(layoutEqual(&a, &b));

    b.width = .{ .px = 120 };
    try testing.expect(!layoutEqual(&a, &b));
    b = a;
    b.transform = .{ .sx = 0.5, .sy = 0.5 };
    try testing.expect(!layoutEqual(&a, &b));
    b = a;
    b.backdrop_blur = 8;
    try testing.expect(!layoutEqual(&a, &b));
    b = a;
    b.font_size = 20;
    try testing.expect(!layoutEqual(&a, &b));
}

/// `x` with one thing in it another, the one at `at` of them; null past the last.
fn another(x: anytype, at: *usize) ?@TypeOf(x) {
    const T = @TypeOf(x);
    switch (@typeInfo(T)) {
        .@"struct" => |s| {
            var y = x;
            inline for (s.field_names) |name| if (another(@field(x, name), at)) |z| {
                @field(y, name) = z;
                return y;
            };
            return null;
        },
        .optional => |o| if (x) |z| return another(z, at) else {
            if (@typeInfo(o.child) == .pointer) return null;
            if (at.* == 0) return @as(o.child, std.mem.zeroes(o.child));
            at.* -= 1;
            return null;
        },
        else => {
            if (at.* > 0) {
                at.* -= 1;
                return null;
            }
            return switch (@typeInfo(T)) {
                .bool => !x,
                .int => x +% 1,
                .float => x + 1,
                .@"enum" => blk: {
                    for (std.enums.values(T)) |other| if (other != x) break :blk other;
                    break :blk null;
                },
                else => null,
            };
        },
    }
}

test "layoutHash differs wherever layoutEqual does" {
    const a: Computed = .{ .scrollbar = .{ .size = 10 }, .line_height = .{ .px = 20 } };
    var found: usize = 0;
    inline for (@typeInfo(Computed).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "gutter")) continue;
        for (0..64) |i| {
            var at = i;
            const other = another(@field(a, name), &at) orelse continue;
            var b = a;
            @field(b, name) = other;
            const equal = layoutEqual(&a, &b);
            errdefer std.debug.print("{s}, {d}\n", .{ name, i });
            try testing.expectEqual(equal, layoutHash(&a) == layoutHash(&b));
            found += @intFromBool(!equal);
        }
    }
    try testing.expect(found > 60);
    for ([_]Computed{
        .{ .grid_template_columns = &.{.{ .fr = 1 }} },
        .{ .grid_template_rows = &.{.auto} },
        .{ .grid_auto_columns = &.{.{ .fr = 1 }} },
        .{ .grid_auto_rows = &.{.{ .fr = 1 }} },
        .{ .font = &.{"Outfit"} },
        .{ .font_features = &.{.{ .tag = "tnum".* }} },
        .{ .line_height = .{ .factor = 2 } },
    }) |b| {
        try testing.expect(!layoutEqual(&.{}, &b));
        try testing.expect(layoutHash(&.{}) != layoutHash(&b));
    }
}

test "inheritedHash and inheritedEqual track all inherited fields" {
    const a: Computed = .{};
    var b = a;
    try testing.expect(inheritedEqual(&a, &b));
    try testing.expectEqual(inheritedHash(&a), inheritedHash(&b));

    b.color = .white;
    try testing.expect(!inheritedEqual(&a, &b));
    try testing.expect(inheritedHash(&a) != inheritedHash(&b));

    b = a;
    b.scrollbar.arrow_pressed = .white;
    try testing.expect(!inheritedEqual(&a, &b));
    try testing.expect(inheritedHash(&a) != inheritedHash(&b));

    b = a;
    b.stroke_dasharray = &.{ 4, 2 };
    try testing.expect(!inheritedEqual(&a, &b));
    try testing.expect(inheritedHash(&a) != inheritedHash(&b));

    b = a;
    b.stroke_dashoffset = 3.5;
    try testing.expect(!inheritedEqual(&a, &b));
    try testing.expect(inheritedHash(&a) != inheritedHash(&b));
}

test "rem lengths, font_style, text_decoration, and resolveScrollbar resolve cleanly" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const cx: Context = .{ .theme = &test_theme, .arena = arena.allocator(), .viewport = .{ 1000, 800 }, .root_font_size = 20 };
    const parent = try compute(&.{
        .font_size = .em(1.5),
        .font_style = .italic,
        .text_decoration = .underline,
        .scrollbar = .{
            .size = .px(12),
            .track = .current,
            .thumb = .{ .token = Tok.accent },
            .buttons = .px(14),
            .arrow = .{ .token = Tok.panel },
            .thumb_pressed = .hex("#333333"),
            .arrow_pressed = .hex("#555555"),
        },
        .color = .{ .token = Tok.panel },
    }, null, cx);
    try testing.expectEqual(@as(f32, 24), parent.font_size);
    const child = try compute(&.{
        .width = .rem(2),
        .padding = .all(.em(1)),
    }, &parent, cx);
    try testing.expectEqual(@as(f32, 40), child.width.px);
    try testing.expectEqual(@as(f32, 24), child.padding.left.px);
    try testing.expectEqual(v.FontStyle.italic, child.font_style);
    try testing.expect(child.text_decoration.under);
    try testing.expectEqual(@as(f32, 14), child.scrollbar.buttons);
    try testing.expect(child.scrollbar.track.eql8(.hex("#1b1b1b")));
    try testing.expect(child.scrollbar.thumb.eql8(.white));
    try testing.expect(child.scrollbar.arrow_pressed.?.eql8(.hex("#555555")));
}

test "per-side border colors resolve independently and merge per side" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const cx: Context = .{ .theme = &test_theme, .arena = arena.allocator(), .viewport = .{ 1000, 800 } };
    const base: Style = .{ .border = .all(.px(2), .hex("#112233")) };
    const override: Style = .{ .border = .{ .width = .{ .left = .px(4) }, .color = .{ .left = .hex("#ff0000"), .bottom = .current } } };
    const merged = Style.cascade(&.{&base}, &override, .{}, .{ 1000, 800 });
    const c = try compute(&.{ .color = .hex("#00ff00"), .border = merged.border }, null, cx);
    try testing.expectEqual(@as(f32, 2), c.border.top);
    try testing.expectEqual(@as(f32, 4), c.border.left);
    try testing.expect(c.border_color.top.eql8(.hex("#112233")));
    try testing.expect(c.border_color.right.eql8(.hex("#112233")));
    try testing.expect(c.border_color.bottom.eql8(.hex("#00ff00")));
    try testing.expect(c.border_color.left.eql8(.hex("#ff0000")));
}
