//! A set of CSS properties. All fields are optional, and styles are merged property by property.
//! Precedence, from lowest to highest: classes in order, state variants of the classes in order,
//! the element's own style, and its state variants.

const std = @import("std");
const v = @import("values.zig");

const Style = @This();

/// The name displayed in the inspector.
name: ?[]const u8 = null,
display: ?v.Display = null,
position: ?v.Position = null,
/// Defaults to `border-box`, unlike CSS.
box_sizing: ?v.BoxSizing = null,
inset: v.Edges(v.Len) = .{},
z: ?i16 = null,

width: ?v.Len = null,
height: ?v.Len = null,
min_width: ?v.Len = null,
min_height: ?v.Len = null,
max_width: ?v.Len = null,
max_height: ?v.Len = null,
/// The ratio of width to height, used to compute an automatic dimension from the other. 0 disables
/// it.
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
/// Sets the row and column gap. `row_gap` and `column_gap` take precedence.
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

/// Sets overflow for both axes. `overflow_x` and `overflow_y` take precedence.
overflow: ?v.Overflow = null,
overflow_x: ?v.Overflow = null,
overflow_y: ?v.Overflow = null,
/// The scrollbar style. Inherited.
scrollbar: ?v.Scrollbar = null,

background: ?v.Background = null,
/// `background-size` and `background-position` for each layer. If there are fewer values than
/// layers, they repeat.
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
/// The origin of the transform, relative to the border box: `.{ .pct(0), .pct(100) }` is the bottom
/// left corner. Defaults to the center.
transform_origin: ?[2]v.Len = null,
backdrop_blur: ?v.Len = null,

font: ?v.FontRef = null,
font_size: ?v.Len = null,
font_weight: ?u16 = null,
font_style: ?v.FontStyle = null,
color: ?v.ColorRef = null,
line_height: ?v.LineHeight = null,
letter_spacing: ?v.Len = null,
/// OpenType features. Equivalent to `font-feature-settings`. Replaces the inherited list.
font_features: ?[]const v.FontFeature = null,
text_align: ?v.TextAlign = null,
/// The direction of paragraphs. By default it is determined by the first strong character of each
/// paragraph. Inherited. Does not affect box layout.
direction: ?v.Direction = null,
white_space: ?v.WhiteSpace = null,
/// The width of a tab in spaces, where white space is preserved. Defaults to 8.
tab_size: ?f32 = null,
text_overflow: ?v.TextOverflow = null,
/// How an image is sized within its content box.
object_fit: ?v.ObjectFit = null,
/// The position of an image within its content box. `50% 50%` centers it.
object_position: ?[2]v.Len = null,
field_sizing: ?v.FieldSizing = null,
line_clamp: ?u8 = null,
text_transform: ?v.TextTransform = null,
text_decoration: ?v.TextDecoration = null,
/// CSS `text-shadow`. Inherited. The first shadow is on top. `spread` and `inset` are ignored.
text_shadow: ?[]const v.Shadow = null,
writing_mode: ?v.WritingMode = null,

cursor: ?v.Cursor = null,
pointer_events: ?bool = null,
touch_action: ?v.TouchAction = null,
/// The dash pattern of icon strokes, in icon units. Equivalent to `stroke-dasharray`. Inherited.
stroke_dasharray: ?[]const f32 = null,
/// The offset of the dash pattern, in icon units. Inherited and animatable.
stroke_dashoffset: ?f32 = null,
user_select: ?bool = null,
/// The caret color of an input. Defaults to the text color. Inherited.
caret_color: ?v.ColorRef = null,
/// The placeholder color of an input. Defaults to the text color at half opacity. Inherited.
placeholder_color: ?v.ColorRef = null,
/// The background of selected text in an input. Inherited.
selection_color: ?v.ColorRef = null,
transition: ?[]const v.Transition = null,
transition_delay: ?v.Transition.Delay = null,
animation: ?[]const Animation = null,
/// Overrides the delay of every animation in `animation`.
animation_delay: ?Animation.Delay = null,

/// Properties applied when the window matches a media query. Applied after the properties of all
/// classes and before state variants.
media: []const Media = &.{},

/// The style from which an element transitions when it is first displayed. Equivalent to
/// `@starting-style`. Only properties with a transition are affected.
starting: ?*const Style = null,

hover: ?*const Style = null,
/// Applied while the nearest ancestor with the `group` option is hovered.
group_hover: ?*const Style = null,
/// Applied while the element or a descendant has focus.
focus_within: ?*const Style = null,
focus_visible: ?*const Style = null,
selected: ?*const Style = null,
active: ?*const Style = null,
/// Applied during a drag whose value the element accepts.
can_drop: ?*const Style = null,
/// Applied while an accepted value is over the element.
drag_over: ?*const Style = null,
/// Applied to the source element during a drag. Does not affect the copy at the pointer.
dragging: ?*const Style = null,
disabled: ?*const Style = null,

/// A keyframe of an animation. `at` is the position from 0 to 1. Properties not set at 0 or 1 use
/// the element's own value at that point.
pub const Keyframe = struct {
    at: f32,
    style: Style,
    /// The easing from this keyframe to the next. Defaults to the easing of the animation.
    ease: ?v.EaseRef = null,
};

/// CSS `animation`. It starts when it first applies to an element and runs while it continues to
/// apply.
pub const Animation = struct {
    keyframes: []const Keyframe,
    ms: f32,
    delay_ms: f32 = 0,
    /// An additional delay multiplied by the element's index.
    delay_per_index_ms: f32 = 0,
    /// The easing between consecutive keyframes. Equivalent to `animation-timing-function`.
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

/// A viewport condition, as `@media (max-width: 1280px) and (min-width: 900px)` gives it. `em` and
/// `rem` are 16 pixels, whatever the font size.
pub const Media = struct {
    min_width: ?v.Len = null,
    max_width: ?v.Len = null,
    min_height: ?v.Len = null,
    max_height: ?v.Len = null,
    style: *const Style,

    pub fn matches(m: Media, viewport: [2]f32) bool {
        if (m.min_width) |x| if (viewport[0] < pixels(x)) return false;
        if (m.max_width) |x| if (viewport[0] > pixels(x)) return false;
        if (m.min_height) |x| if (viewport[1] < pixels(x)) return false;
        if (m.max_height) |x| if (viewport[1] > pixels(x)) return false;
        return true;
    }

    fn pixels(l: v.Len) f32 {
        return switch (l) {
            .calc => |c| c.px + (c.em + c.rem) * 16,
            else => 0,
        };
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
        .media = &.{.{ .max_width = .px(1280), .style = &.{ .display = .none, .opacity = 0.8 } }},
    };
    try std.testing.expectEqual(v.Display.flex, cascade(&.{&label}, null, .{}, .{ 1281, 800 }).display.?);
    const narrow = cascade(&.{&label}, null, .{}, wide);
    try std.testing.expectEqual(v.Display.none, narrow.display.?);
    try std.testing.expectEqual(@as(f32, 0.8), narrow.opacity.?);
    try std.testing.expectEqual(@as(f32, 0.5), cascade(&.{&label}, null, .{ .hover = true }, wide).opacity.?);
}

test "media conditions count em as 16 pixels, and take any length" {
    const narrow: Media = .{ .max_width = .em(40), .style = &.{} };
    try std.testing.expect(narrow.matches(.{ 640, 100 }));
    try std.testing.expect(!narrow.matches(.{ 641, 100 }));
    try std.testing.expect((Media{ .min_width = .auto, .style = &.{} }).matches(.{ 1, 1 }));
}

test "starting styles of media queries and variants apply with them" {
    const wide_start: Style = .{ .starting = &.{ .opacity = 0.25 } };
    const hover_start: Style = .{ .starting = &.{ .opacity = 0.5 } };
    const box: Style = .{ .opacity = 1, .media = &.{.{ .min_width = .px(1000), .style = &wide_start }}, .hover = &hover_start };
    try std.testing.expectEqual(@as(?f32, 0.25), cascadeStarting(&.{&box}, null, .{}, .{ 1280, 800 }).?.opacity);
    try std.testing.expectEqual(@as(?f32, 0.5), cascadeStarting(&.{&box}, null, .{ .hover = true }, .{ 1280, 800 }).?.opacity);
    try std.testing.expectEqual(@as(?Style, null), cascadeStarting(&.{&box}, null, .{}, .{ 600, 800 }));
}

test "a media query's own states apply after the class's, and disabled still wins" {
    const btn: Style = .{
        .opacity = 1,
        .hover = &.{ .opacity = 0.8 },
        .disabled = &.{ .opacity = 0.4 },
        .media = &.{.{ .max_width = .px(1300), .style = &.{ .hover = &.{ .opacity = 0.6 } } }},
    };
    try std.testing.expectEqual(@as(f32, 0.6), cascade(&.{&btn}, null, .{ .hover = true }, wide).opacity.?);
    try std.testing.expectEqual(@as(f32, 0.8), cascade(&.{&btn}, null, .{ .hover = true }, .{ 1400, 800 }).opacity.?);
    try std.testing.expectEqual(@as(f32, 0.4), cascade(&.{&btn}, null, .{ .hover = true, .disabled = true }, wide).opacity.?);
}
