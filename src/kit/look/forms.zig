//! How forms look past the text field: groups of fields, a number's steps, options found by
//! typing, chips, and calendars.

const style = @import("style");
const Look = @import("../Look.zig");

const Style = style.Style;
const ColorRef = style.ColorRef;

const Forms = @This();

/// Several fields under a title.
group: Style,
group_title: Style,
group_description: Style,
group_fields: Style,
/// A field with its control at the end of its row, and the label and description before it.
row: Style,
row_text: Style,
/// The mark after the label of a field that must be filled.
required: Style,
steps: Style,
step: Style,
/// An option in a list a field opens, lit while it is the active one.
option: Style,
option_empty: Style,
/// What a field's box adds when it holds chips, which wrap.
chips_box: Style,
chips: Style,
/// What the row adds once it has some: they start nearer the edge than text does.
chips_some: Style,
chip: Style,
chip_close: Style,
/// The button at a field's end that opens what goes with it.
opener: Style,
calendar: Style,
/// What a calendar adds in a popup.
calendar_popup: Style,
calendar_head: Style,
calendar_title: Style,
calendar_grid: Style,
calendar_week: Style,
calendar_weekday: Style,
day: Style,
/// What a day adds: of the month before or after, today, and the one keys are on.
day_other: Style,
day_today: Style,
day_active: Style,
/// The twelve months, and one of them.
months: Style,
month: Style,
/// What the list of a time field adds.
times: Style,

pub fn make(comptime p: Look.Palette) Forms {
    const r = p.radius;
    const wash: ColorRef = .mixed(p.text, 8, .transparent);
    const picked: Style = .{ .background = &.{.color(p.accent)}, .color = p.on_accent };
    return .{
        .group = .{ .name = "kit-field-group", .display = .flex, .flex_direction = .column, .gap = .px(14), .min_width = .px(0) },
        .group_title = .{ .font_size = .px(15), .weight = 600, .color = p.text },
        .group_description = .{ .font_size = .px(13), .color = p.muted, .margin = .{ .top = .px(-8) } },
        .group_fields = .{ .display = .flex, .flex_direction = .column, .gap = .px(14), .min_width = .px(0) },
        .row = .{ .display = .flex, .align_items = .center, .justify_content = .space_between, .gap = .px(24), .min_width = .px(0) },
        .row_text = .{ .display = .flex, .flex_direction = .column, .gap = .px(2), .min_width = .px(0), .flex_shrink = 1 },
        .required = .{ .color = p.danger, .margin = .{ .left = .px(3) } },
        .steps = .{ .display = .flex, .flex_direction = .column, .flex_shrink = 0, .align_self = .stretch, .margin = .{ .right = .px(-10) }, .border = .{ .width = .{ .left = 1 }, .color = .all(p.border) } },
        .step = .{
            .touch_action = .none,
            .display = .flex,
            .align_items = .center,
            .justify_content = .center,
            .flex_grow = 1,
            .flex_basis = .px(0),
            .width = .px(22),
            .color = p.muted,
            .cursor = .pointer,
            .hover = &.{ .color = p.text, .background = &.{.color(wash)} },
            .active = &.{ .background = &.{.color(ColorRef.mixed(p.text, 14, .transparent))} },
            .disabled = &.{ .opacity = 0.4, .cursor = .default, .background = &.{.color(.transparent)} },
        },
        .option = .{
            .display = .flex,
            .align_items = .center,
            .gap = .px(8),
            .flex_shrink = 0,
            .min_height = .px(30),
            .padding = .{ .left = .px(8), .right = .px(8) },
            .radius = .all(.px(@max(0, r - 2))),
            .white_space = .nowrap,
            .user_select = false,
            .cursor = .pointer,
            .selected = Look.itemOn(p),
            .disabled = &.{ .opacity = 0.45, .cursor = .default, .background = &.{.color(.transparent)} },
        },
        .option_empty = .{ .padding = .xy(.px(8), .px(6)), .color = p.muted, .user_select = false },
        .chips_box = .{ .height = .auto, .min_height = .px(36), .padding = .{ .top = .px(4), .bottom = .px(4), .left = .px(10), .right = .px(10) } },
        .chips = .{ .display = .flex, .flex_wrap = .wrap, .align_items = .center, .gap = .px(4), .flex_grow = 1, .flex_basis = .px(0), .min_width = .px(0) },
        .chips_some = .{ .margin = .{ .left = .px(-5) } },
        .chip = .{
            .display = .flex,
            .align_items = .center,
            .gap = .px(4),
            .height = .px(24),
            .max_width = .pct(100),
            .padding = .{ .left = .px(8), .right = .px(4) },
            .radius = .all(.px(@max(0, r - 1))),
            .background = &.{.color(ColorRef.mixed(p.text, 10, .transparent))},
            .color = p.text,
            .font_size = .px(13),
            .white_space = .nowrap,
            .user_select = false,
            .cursor = .default,
        },
        .chip_close = .{
            .display = .flex,
            .align_items = .center,
            .justify_content = .center,
            .flex_shrink = 0,
            .width = .px(16),
            .height = .px(16),
            .radius = .all(.px(3)),
            .color = p.muted,
            .cursor = .pointer,
            .hover = &.{ .color = p.text, .background = &.{.color(ColorRef.mixed(p.text, 14, .transparent))} },
        },
        .opener = .{ .margin = .{ .right = .px(-4) }, .width = .px(24), .height = .px(24), .padding = .all(.px(0)), .color = p.muted },
        .calendar = .{ .name = "kit-calendar", .display = .flex, .flex_direction = .column, .gap = .px(6), .width = .px(252), .color = p.text, .font_size = .px(13), .user_select = false },
        .calendar_popup = .{
            .position = .absolute,
            .padding = .all(.px(10)),
            .radius = .all(.px(r + 2)),
            .background = &.{.color(p.popover)},
            .border = .all(1, p.border),
            .shadow = .{ .list = &.{.{ .y = 8, .blur = 24, .color = p.shadow }} },
            .cursor = .default,
        },
        .calendar_head = .{ .display = .flex, .align_items = .center, .justify_content = .space_between },
        .calendar_title = .{ .font_size = .px(14), .weight = 600 },
        .calendar_grid = .{ .display = .flex, .flex_direction = .column, .radius = .all(.px(r)), .focus_visible = Look.focusRing(p) },
        .calendar_week = .{ .display = .flex },
        .calendar_weekday = .{ .width = .px(36), .height = .px(24), .display = .flex, .align_items = .center, .justify_content = .center, .color = p.muted, .font_size = .px(12) },
        .day = .{
            .width = .px(36),
            .height = .px(32),
            .display = .flex,
            .align_items = .center,
            .justify_content = .center,
            .radius = .all(.px(r)),
            .cursor = .pointer,
            .hover = &.{ .background = &.{.color(wash)} },
            .selected = &picked,
            .disabled = &.{ .opacity = 0.3, .cursor = .default, .background = &.{.color(.transparent)} },
        },
        .day_other = .{ .color = .mixed(p.muted, 70, .transparent) },
        .day_today = .{ .weight = 700, .border = .all(1, p.border) },
        .day_active = .{ .outline = .{ .width = 2, .color = p.focus, .offset = -2 } },
        .months = .{ .display = .grid, .grid_template_columns = &.{ .{ .fr = 1 }, .{ .fr = 1 }, .{ .fr = 1 } }, .gap = .px(4) },
        .month = .{
            .display = .flex,
            .align_items = .center,
            .justify_content = .center,
            .height = .px(50),
            .radius = .all(.px(r)),
            .cursor = .pointer,
            .hover = &.{ .background = &.{.color(wash)} },
            .focus_visible = Look.focusRing(p),
            .selected = &picked,
            .disabled = &.{ .opacity = 0.3, .cursor = .default },
        },
        .times = .{ .max_height = .px(240), .min_width = .px(110) },
    };
}
