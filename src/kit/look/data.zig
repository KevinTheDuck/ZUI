//! How tables and trees look.

const style = @import("style");
const Look = @import("../Look.zig");

const Style = style.Style;
const ColorRef = style.ColorRef;

const Data = @This();

table: Style,
/// A row's cells, the titles' among them.
row: Style,
/// Every other row, when a table is striped.
striped: Style,
cell: Style,
cell_center: Style,
cell_end: Style,
titles: Style,
title: Style,
/// What a title that sorts adds, and the arrow of the one that does.
title_sorts: Style,
title_arrow: Style,
/// The strip between two titles that sets the width of the one before.
grip: Style,
grip_line: Style,
/// Where a dragged title goes, before or after the one under it.
drop_before: Style,
drop_after: Style,
tree: Style,
node: Style,
/// The arrow of a branch, its room before a leaf, and what it adds while open.
arrow: Style,
arrow_open: Style,
/// The step in of each level, with its line.
indent: Style,

pub fn make(comptime p: Look.Palette) Data {
    const r = p.radius;
    const drop: Style = .{ .position = .absolute, .width = .px(2), .inset = .{ .top = .px(2), .bottom = .px(2) }, .radius = .px(1), .background = .color(p.accent), .pointer_events = false };
    var before = drop;
    before.inset.left = .px(-1);
    var after = drop;
    after.inset.right = .px(-1);
    return .{
        .table = .{ .name = "kit-table", .border = .all(.px(1), p.border), .radius = .all(r.plus(.px(2))), .background = .color(p.surface), .color = p.text, .font_size = .px(13) },
        .row = .{ .display = .flex, .flex_grow = 1, .align_items = .stretch, .min_width = .px(0) },
        .striped = .{ .background = .color(ColorRef.mixed(p.text, 3, .transparent)) },
        .cell = .{
            .display = .flex,
            .align_items = .center,
            .gap = .px(8),
            .flex_shrink = 0,
            .min_width = .px(0),
            .padding = .xy(.px(10), .px(0)),
            .overflow_x = .hidden,
            .overflow_y = .hidden,
            .white_space = .nowrap,
            .text_overflow = .ellipsis,
        },
        .cell_center = .{ .justify_content = .center },
        .cell_end = .{ .justify_content = .end },
        .titles = .{ .display = .flex, .height = .px(32), .border = .{ .width = .{ .bottom = .px(1) }, .color = .all(p.border) } },
        .title = .{
            .position = .relative,
            .display = .flex,
            .align_items = .center,
            .gap = .px(4),
            .flex_shrink = 0,
            .min_width = .px(0),
            .padding = .xy(.px(10), .px(0)),
            .font_size = .px(12),
            .font_weight = 500,
            .color = p.muted,
            .white_space = .nowrap,
            .user_select = false,
            .focus_visible = &.{ .outline = .{ .width = .px(2), .color = p.focus, .offset = .px(-2) } },
            .dragging = &.{ .opacity = 0.5 },
        },
        .title_sorts = .{ .cursor = .pointer, .hover = &.{ .color = p.text, .background = .color(ColorRef.mixed(p.text, 5, .transparent)) } },
        .title_arrow = .{ .flex_shrink = 0, .color = p.text },
        .grip = .{ .touch_action = .none, .position = .absolute, .inset = .{ .top = .px(0), .bottom = .px(0), .right = .px(-4) }, .width = .px(8), .z = 1, .display = .flex, .justify_content = .center, .align_items = .center, .cursor = .col_resize, .group_hover = &.{}, .hover = &.{ .color = p.accent }, .color = p.border },
        .grip_line = .{ .width = .px(1), .height = .px(16), .background = .color(.current) },
        .drop_before = before,
        .drop_after = after,
        .tree = .{ .name = "kit-tree", .color = p.text, .font_size = .px(13) },
        .node = .{ .display = .flex, .flex_grow = 1, .align_items = .center, .gap = .px(6), .min_width = .px(0), .padding = .{ .left = .px(4), .right = .px(8) }, .white_space = .nowrap },
        .arrow = .{ .display = .flex, .align_items = .center, .justify_content = .center, .flex_shrink = 0, .width = .px(16), .height = .px(16), .color = p.muted, .transition = &.{.{ .props = .{ .transform = true }, .ms = 120, .ease = .{ .easing = .ease_out } }} },
        .arrow_open = .{ .transform = .rotate(90) },
        .indent = .{ .align_self = .stretch, .flex_shrink = 0, .margin = .{ .right = .px(-6) }, .border = .{ .width = .{ .left = .px(1) }, .color = .all(ColorRef.mixed(p.border, 70, .transparent)) } },
    };
}
