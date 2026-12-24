//! How charts look: the colors of series, and the boxes around the drawing.

const style = @import("style");
const Look = @import("../Look.zig");

const Style = style.Style;
const ColorRef = style.ColorRef;

const Charts = @This();

/// The colors series take in order, each told apart from the next with any color vision; past
/// them series are `rest`.
series: [8]ColorRef,
rest: ColorRef,
grid: ColorRef,
text: ColorRef,
/// Numbers along the axes, and names.
muted: ColorRef,
surface: ColorRef,
/// The box that says the values at the pointer.
tip: ColorRef,
tip_border: ColorRef,
/// The drawing under the legend, which takes the room left.
chart: Style,
plot: Style,
legend: Style,
legend_item: Style,
/// What the item of a hidden series adds.
legend_off: Style,
swatch: Style,

pub fn make(comptime p: Look.Palette) Charts {
    return .{
        .series = p.series,
        .rest = p.muted,
        .grid = p.border,
        .text = p.text,
        .muted = p.muted,
        .surface = p.surface,
        .tip = p.popover,
        .tip_border = p.border,
        .chart = .{ .name = "chart", .display = .flex, .flex_direction = .column, .gap = .px(10), .height = .px(240), .min_width = .px(0), .color = p.text, .font_size = .px(12) },
        .plot = .{ .flex_grow = 1, .flex_basis = .px(0), .min_height = .px(0), .radius = .all(.px(4)), .user_select = false, .focus_visible = &.{ .outline = .{ .width = 2, .color = p.focus, .offset = 2 } } },
        .legend = .{ .display = .flex, .flex_wrap = .wrap, .flex_shrink = 0, .gap = .px(4) },
        .legend_item = .{ .display = .flex, .align_items = .center, .gap = .px(6), .padding = .xy(.px(6), .px(2)), .radius = .all(.px(4)), .cursor = .pointer, .user_select = false, .hover = &.{ .background = &.{.color(ColorRef.mixed(p.text, 7, .transparent))} }, .focus_visible = Look.focusRing(p) },
        .legend_off = .{ .opacity = 0.45 },
        .swatch = .{ .width = .px(10), .height = .px(10), .radius = .all(.px(2)), .flex_shrink = 0 },
    };
}
