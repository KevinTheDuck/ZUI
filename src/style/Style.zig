//! A set of CSS properties, each optional, so styles merge property by property. Classes are
//! `const` styles. An element's style is, as CSS specificity orders it: its classes in order,
//! then their variants for the states it is in (`.btn:hover` beats a later class's base), then
//! its own style and own variants, as inline style beats class rules.

const std = @import("std");
const v = @import("values.zig");

const Style = @This();

/// What the inspector calls the style: a class's name.
name: ?[]const u8 = null,
display: ?v.Display = null,
position: ?v.Position = null,
/// `border-box` unless set: unlike CSS's `content-box` default, as most UI stylesheets reset it.
box_sizing: ?v.BoxSizing = null,
inset: v.Edges(v.Len) = .{},
z: ?i16 = null,

width: ?v.Len = null,
height: ?v.Len = null,
min_width: ?v.Len = null,
min_height: ?v.Len = null,
max_width: ?v.Len = null,
max_height: ?v.Len = null,
/// Width over height, which gives an auto size from the other (16/9); 0 for none.
aspect_ratio: ?f32 = null,
padding: v.Edges(v.Len) = .{},
margin: v.Edges(v.Len) = .{},

flex_direction: ?v.FlexDirection = null,
flex_wrap: ?v.FlexWrap = null,
flex_grow: ?f32 = null,
flex_shrink: ?f32 = null,
flex_basis: ?v.Len = null,
order: ?i16 = null,
align_items: ?v.Align = null,
align_self: ?v.Align = null,
align_content: ?v.Justify = null,
justify_content: ?v.Justify = null,
justify_items: ?v.Align = null,
justify_self: ?v.Align = null,
/// Both gaps; `row_gap` and `column_gap` override one.
gap: ?v.Len = null,
row_gap: ?v.Len = null,
column_gap: ?v.Len = null,
grid_template_columns: ?[]const v.Track = null,
grid_template_rows: ?[]const v.Track = null,
grid_column: ?v.Place = null,
grid_row: ?v.Place = null,
grid_auto_flow: ?v.GridAutoFlow = null,
grid_auto_columns: ?[]const v.Track = null,
grid_auto_rows: ?[]const v.Track = null,

/// Both axes; `overflow_x` and `overflow_y` override one.
overflow: ?v.Overflow = null,
overflow_x: ?v.Overflow = null,
overflow_y: ?v.Overflow = null,
/// Inherited: every scroll container inside draws its bars so.
scrollbar: ?v.Scrollbar = null,

background: ?[]const v.Paint = null,
/// `background-size` and `background-position`, per layer (repeating, as CSS lists do): each
/// image is laid out in a tile this size at this position, and repeats. Auto is the padding box.
background_size: ?[]const [2]v.Len = null,
background_position: ?[]const [2]v.Len = null,
border: v.Border = .{},
radius: v.Corners(v.Len) = .{},
clip_path: ?v.ClipPath = null,
shadow: ?v.Shadows = null,
outline: v.Outline = .{},
opacity: ?f32 = null,
visibility: ?v.Visibility = null,
transform: ?v.Transform = null,
/// The point the transform turns and scales about, from the border box's corner: `.{ .pct(0),
/// .pct(100) }` is the bottom-left corner. The center when unset.
transform_origin: ?[2]v.Len = null,
backdrop_blur: ?f32 = null,

font: ?v.FontRef = null,
font_size: ?v.Len = null,
weight: ?u16 = null,
font_style: ?v.FontStyle = null,
color: ?v.ColorRef = null,
line_height: ?v.LineHeight = null,
letter_spacing: ?v.Len = null,
/// OpenType features, inherited: `font-feature-settings`, and `font-variant-numeric` as the
/// features it names (`tabular-nums` is `tnum`). The list replaces the parent's.
font_features: ?[]const v.FontFeature = null,
text_align: ?v.TextAlign = null,
/// Which way paragraphs run, inherited: each as its first letter does unless given. Boxes are
/// laid out from left to right either way.
direction: ?v.Direction = null,
white_space: ?v.WhiteSpace = null,
/// How many spaces wide a tab is where white space is kept: 8 unless given.
tab_size: ?f32 = null,
text_overflow: ?v.TextOverflow = null,
/// How an image fills its content box, and where in it it sits (50% 50% centers it).
object_fit: ?v.ObjectFit = null,
object_position: ?[2]v.Len = null,
field_sizing: ?v.FieldSizing = null,
line_clamp: ?u8 = null,
text_transform: ?v.TextTransform = null,
text_decoration: ?v.TextDecoration = null,
/// CSS `text-shadow`, inherited: blurred copies of the text under it, the first on top.
/// `spread` and `inset` do not apply.
text_shadow: ?[]const v.Shadow = null,
writing_mode: ?v.WritingMode = null,

cursor: ?v.Cursor = null,
pointer_events: ?bool = null,
touch_action: ?v.TouchAction = null,
/// An icon's strokes drawn as dashes and gaps of these lengths, in the icon's view units, as
/// SVG's `stroke-dasharray`; inherited. Empty draws them whole.
stroke_dasharray: ?[]const f32 = null,
/// Where the dashes start along the stroke, in view units; inherited and animatable, as the
/// `draw` and progress-ring animations use it.
stroke_dashoffset: ?f32 = null,
user_select: ?bool = null,
/// An input's caret, as CSS `caret-color`; the text color when unset. Inherited.
caret_color: ?v.ColorRef = null,
/// An input's placeholder text, as `::placeholder { color }`; the text color at half its
/// alpha when unset. Inherited.
placeholder_color: ?v.ColorRef = null,
/// Behind selected text in an input, as `::selection { background }`. Inherited.
selection_color: ?v.ColorRef = null,
transition: ?[]const v.Transition = null,
transition_delay: ?v.Transition.Delay = null,
animation: ?[]const Animation = null,
/// `animation-delay`, set apart from `animation`: it replaces the delay of every animation.
animation_delay: ?Animation.Delay = null,

/// Rules under `@media`: each applies after every class's own properties when the viewport
/// matches, and before state variants.
media: []const Media = &.{},

/// CSS `@starting-style`: what a box transitions from when it first shows, or shows again
/// after `display: none`, laid over its own style. Only properties with a transition move.
starting: ?*const Style = null,

hover: ?*const Style = null,
/// While the nearest box around it marked `group` is hovered, as Tailwind's `group-hover`
/// (`.row:hover .check` in CSS): a tab's close button showing as the pointer is on the tab.
group_hover: ?*const Style = null,
/// `:focus-within`: focus is on the box or inside it, however it came there.
focus_within: ?*const Style = null,
focus_visible: ?*const Style = null,
selected: ?*const Style = null,
active: ?*const Style = null,
/// While a drag it can take is on, wherever the pointer is; and while it would drop on it.
can_drop: ?*const Style = null,
drag_over: ?*const Style = null,
/// While it is dragged; the copy at the pointer keeps its own style.
dragging: ?*const Style = null,
disabled: ?*const Style = null,

pub fn bg(comptime c: v.ColorRef) []const v.Paint {
    return &.{.{ .solid = c }};
}

/// One frame of a CSS `@keyframes`: the properties it sets, `at` 0 to 1. A property that no
/// frame sets at 0 or 1 starts or ends at the box's own value there, as in CSS.
pub const Keyframe = struct {
    at: f32,
    style: Style,
    /// The easing from this frame to the next one that sets the same property; the
    /// animation's when null.
    ease: ?v.EaseRef = null,
};

/// CSS `animation`. It starts when it first applies to a box, its first style included, and
/// runs for as long as it keeps applying.
pub const Animation = struct {
    keyframes: []const Keyframe,
    ms: f32,
    delay_ms: f32 = 0,
    /// Added once per sibling index (`animation-delay: calc(var(--i) * 32ms)`).
    delay_per_index_ms: f32 = 0,
    /// Eases each interval between keyframes, as `animation-timing-function` does.
    ease: v.EaseRef = .{ .easing = .ease },
    iterations: f32 = 1,
    direction: Direction = .normal,
    fill: Fill = .none,

    pub const infinite = std.math.inf(f32);
    pub const Direction = enum { normal, reverse, alternate, alternate_reverse };
    pub const Fill = enum { none, forwards, backwards, both };
    pub const Delay = struct { ms: f32 = 0, per_index_ms: f32 = 0 };
};

/// The states an element can be in; variants apply in this order, so `disabled` wins.
pub const States = packed struct(u16) {
    hover: bool = false,
    group_hover: bool = false,
    focus_within: bool = false,
    focus_visible: bool = false,
    selected: bool = false,
    active: bool = false,
    can_drop: bool = false,
    drag_over: bool = false,
    dragging: bool = false,
    disabled: bool = false,
    _: u6 = 0,
};

const variants = [_][]const u8{ "hover", "group_hover", "focus_within", "focus_visible", "selected", "active", "can_drop", "drag_over", "dragging", "disabled" };

/// A viewport condition, as `@media (max-width: 1280px) and (min-width: 900px)` gives it.
pub const Media = struct {
    min_width: ?f32 = null,
    max_width: ?f32 = null,
    min_height: ?f32 = null,
    max_height: ?f32 = null,
    style: *const Style,

    pub fn matches(m: Media, viewport: [2]f32) bool {
        if (m.min_width) |x| if (viewport[0] < x) return false;
        if (m.max_width) |x| if (viewport[0] > x) return false;
        if (m.min_height) |x| if (viewport[1] < x) return false;
        if (m.max_height) |x| if (viewport[1] > x) return false;
        return true;
    }
};

/// Sets every property `src` sets.
pub fn merge(dst: *Style, src: *const Style) void {
    @setEvalBranchQuota(20_000);
    inline for (@typeInfo(Style).@"struct".field_names) |name| {
        if (comptime isVariant(name) or std.mem.eql(u8, name, "media") or std.mem.eql(u8, name, "name") or std.mem.eql(u8, name, "starting")) continue;
        mergeField(@FieldType(Style, name), &@field(dst, name), &@field(src, name));
    }
}

fn mergeField(comptime F: type, dst: *F, src: *const F) void {
    switch (@typeInfo(F)) {
        .optional => if (src.*) |x| {
            dst.* = x;
        },
        .@"struct" => inline for (@typeInfo(F).@"struct".field_names) |name| {
            mergeField(@FieldType(F, name), &@field(dst, name), &@field(src, name));
        },
        else => @compileError("style properties are optional: " ++ @typeName(F)),
    }
}

fn isVariant(name: []const u8) bool {
    for (variants) |x| if (std.mem.eql(u8, x, name)) return true;
    return false;
}

/// The cascaded style of an element with these classes and own style, in these states.
pub fn cascade(classes: []const *const Style, own: ?*const Style, states: States, viewport: [2]f32) Style {
    var out: Style = .{};
    for (classes) |c| out.merge(c);
    for (classes) |c| for (c.media) |m| if (m.matches(viewport)) out.merge(m.style);
    for (classes) |c| out.mergeVariants(c, states, viewport);
    if (own) |s| {
        out.merge(s);
        for (s.media) |m| if (m.matches(viewport)) out.merge(m.style);
        out.mergeVariants(s, states, viewport);
    }
    return out;
}

/// The style a box with this cascade starts from (`@starting-style`), or null when none of
/// its classes or own style, or what of their media queries and variants applies, has one.
pub fn cascadeStarting(classes: []const *const Style, own: ?*const Style, states: States, viewport: [2]f32) ?Style {
    var starts: Starts = .{ .states = states, .viewport = viewport };
    const any = for (classes) |c| {
        if (starts.of(c)) break true;
    } else if (own) |s| starts.of(s) else false;
    if (!any) return null;
    var out = cascade(classes, own, states, viewport);
    starts.into = &out;
    for (classes) |c| _ = starts.of(c);
    if (own) |s| _ = starts.of(s);
    return out;
}

/// The starting styles that apply, merged `into` a style in cascade order.
const Starts = struct {
    states: States,
    viewport: [2]f32,
    into: ?*Style = null,

    /// Whether `s` has any.
    fn of(self: Starts, s: *const Style) bool {
        var any = self.one(s);
        for (s.media) |m| if (m.matches(self.viewport) and self.one(m.style)) {
            any = true;
        };
        inline for (variants) |name| if (@field(self.states, name)) {
            if (@field(s, name)) |variant| if (self.one(variant)) {
                any = true;
            };
        };
        return any;
    }

    fn one(self: Starts, s: *const Style) bool {
        const st = s.starting orelse return false;
        if (self.into) |out| {
            out.merge(st);
            for (st.media) |m| if (m.matches(self.viewport)) out.merge(m.style);
            out.mergeVariants(st, self.states, self.viewport);
        }
        return true;
    }
};

/// The variants of `s` for `states`, each with its media queries' and then the ones `s`'s own
/// media queries give the state.
fn mergeVariants(self: *Style, s: *const Style, states: States, viewport: [2]f32) void {
    inline for (variants) |name| {
        if (@field(states, name)) {
            if (@field(s, name)) |variant| {
                self.merge(variant);
                for (variant.media) |m| if (m.matches(viewport)) self.merge(m.style);
            }
            for (s.media) |m| if (m.matches(viewport)) if (@field(m.style, name)) |variant| self.merge(variant);
        }
    }
}

const wide: [2]f32 = .{ 1280, 800 };

test "classes merge in order, variants on top, own style last" {
    const btn: Style = .{
        .height = .px(36),
        .padding = .xy(.px(14), .zero),
        .opacity = 1,
        .hover = &.{ .opacity = 0.8 },
        .disabled = &.{ .opacity = 0.45 },
    };
    const sm: Style = .{ .height = .px(30), .opacity = 0.9 };
    var s = cascade(&.{ &btn, &sm }, null, .{}, wide);
    try std.testing.expectEqual(@as(f32, 30), s.height.?.calc.px);
    try std.testing.expectEqual(@as(f32, 0.9), s.opacity.?);
    try std.testing.expectEqual(@as(f32, 14), s.padding.left.?.calc.px);

    s = cascade(&.{ &btn, &sm }, null, .{ .hover = true }, wide);
    try std.testing.expectEqual(@as(f32, 0.8), s.opacity.?);
    s = cascade(&.{ &btn, &sm }, null, .{ .hover = true, .disabled = true }, wide);
    try std.testing.expectEqual(@as(f32, 0.45), s.opacity.?);

    const own: Style = .{ .padding = .{ .top = .px(2) }, .opacity = 0.5 };
    s = cascade(&.{&btn}, &own, .{ .hover = true }, wide);
    try std.testing.expectEqual(@as(f32, 0.5), s.opacity.?);
    try std.testing.expectEqual(@as(f32, 2), s.padding.top.?.calc.px);
    try std.testing.expectEqual(@as(f32, 14), s.padding.right.?.calc.px);
}

test "media rules apply when the viewport matches, under state variants" {
    const label: Style = .{
        .display = .flex,
        .opacity = 1,
        .hover = &.{ .opacity = 0.5 },
        .media = &.{.{ .max_width = 1280, .style = &.{ .display = .none, .opacity = 0.8 } }},
    };
    try std.testing.expectEqual(v.Display.flex, cascade(&.{&label}, null, .{}, .{ 1281, 800 }).display.?);
    const narrow = cascade(&.{&label}, null, .{}, wide);
    try std.testing.expectEqual(v.Display.none, narrow.display.?);
    try std.testing.expectEqual(@as(f32, 0.8), narrow.opacity.?);
    try std.testing.expectEqual(@as(f32, 0.5), cascade(&.{&label}, null, .{ .hover = true }, wide).opacity.?);
}

test "starting styles of media queries and variants apply with them" {
    const wide_start: Style = .{ .starting = &.{ .opacity = 0.25 } };
    const hover_start: Style = .{ .starting = &.{ .opacity = 0.5 } };
    const box: Style = .{ .opacity = 1, .media = &.{.{ .min_width = 1000, .style = &wide_start }}, .hover = &hover_start };
    try std.testing.expectEqual(@as(?f32, 0.25), cascadeStarting(&.{&box}, null, .{}, .{ 1280, 800 }).?.opacity);
    try std.testing.expectEqual(@as(?f32, 0.5), cascadeStarting(&.{&box}, null, .{ .hover = true }, .{ 1280, 800 }).?.opacity);
    try std.testing.expectEqual(@as(?Style, null), cascadeStarting(&.{&box}, null, .{}, .{ 600, 800 }));
}

test "a media query's own states apply after the class's, and disabled still wins" {
    const btn: Style = .{
        .opacity = 1,
        .hover = &.{ .opacity = 0.8 },
        .disabled = &.{ .opacity = 0.4 },
        .media = &.{.{ .max_width = 1300, .style = &.{ .hover = &.{ .opacity = 0.6 } } }},
    };
    try std.testing.expectEqual(@as(f32, 0.6), cascade(&.{&btn}, null, .{ .hover = true }, wide).opacity.?);
    try std.testing.expectEqual(@as(f32, 0.8), cascade(&.{&btn}, null, .{ .hover = true }, .{ 1400, 800 }).opacity.?);
    try std.testing.expectEqual(@as(f32, 0.4), cascade(&.{&btn}, null, .{ .hover = true, .disabled = true }, wide).opacity.?);
}
