//! How what holds other parts together looks: disclosures, breadcrumbs, toolbars, sheets.

const style = @import("style");
const Look = @import("../Look.zig");

const Style = style.Style;
const ColorRef = style.ColorRef;

const Structure = @This();

/// Around several disclosures.
accordion: Style,
/// What a disclosure in one adds after another.
accordion_next: Style,
disclosure: Style,
disclosure_header: Style,
/// The arrow before its title, and what it adds while open.
disclosure_arrow: Style,
disclosure_arrow_open: Style,
disclosure_content: Style,
breadcrumbs: Style,
crumb: Style,
/// The page shown now, at the end.
crumb_current: Style,
crumb_separator: Style,
toolbar: Style,
toolbar_separator: Style,
title_bar: Style,
window_buttons: Style,
window_button: Style,
/// What the button that closes adds.
window_button_close: Style,
/// What fills the window behind a sheet, by the side it comes from.
sheet_backdrop: Sides,
sheet: Style,
sheet_side: Sides,
/// A dock, a pane of it, and the box under the pane's tabs.
dock: Style,
dock_pane: Style,
dock_view: Style,
/// The row of a pane's tabs, and a tab in it.
dock_tabs: Style,
dock_tab: Style,
/// Where a dragged tab goes: the part of the pane it would take, or beside another tab.
dock_drop: Style,
dock_before: Style,
dock_after: Style,

pub const Side = enum { left, right, top, bottom };
pub const Sides = struct { left: Style, right: Style, top: Style, bottom: Style };

pub fn make(comptime p: Look.Palette) Structure {
    const r = p.radius;
    const beside: Style = .{ .position = .absolute, .width = .px(2), .inset = .{ .top = .px(4), .bottom = .px(4) }, .radius = .px(1), .background = .color(p.accent), .pointer_events = false };
    var before = beside;
    before.inset.left = .px(-1);
    var after = beside;
    after.inset.right = .px(-1);
    return .{
        .dock = .{ .name = "kit-dock", .display = .flex, .flex_direction = .column, .width = .pct(100), .height = .pct(100), .min_width = .px(0), .min_height = .px(0) },
        .dock_pane = .{ .name = "kit-dock-pane", .display = .flex, .flex_direction = .column, .flex_grow = 1, .flex_basis = .px(0), .min_width = .px(0), .min_height = .px(0) },
        .dock_view = .{ .position = .relative, .display = .flex, .flex_direction = .column, .flex_grow = 1, .flex_basis = .px(0), .min_width = .px(0), .min_height = .px(0) },
        .dock_tabs = .{ .min_height = .px(33) },
        .dock_tab = .{ .position = .relative, .height = .px(32), .font_size = .px(13), .padding = .{ .left = .px(10), .right = .px(10) }, .dragging = &.{ .opacity = 0.5 } },
        .dock_drop = .{ .position = .absolute, .inset = .px(0), .z = 1, .pointer_events = false, .background = .color(ColorRef.mixed(p.accent, 22, .transparent)), .border = .all(.px(1), ColorRef.mixed(p.accent, 70, .transparent)), .radius = .px(4) },
        .dock_before = before,
        .dock_after = after,
        .accordion = .{
            .name = "kit-accordion",
            .display = .flex,
            .flex_direction = .column,
            .flex_shrink = 0,
            .border = .all(.px(1), p.border),
            .radius = .all(r.plus(.px(2))),
            .overflow_x = .hidden,
            .overflow_y = .hidden,
        },
        .accordion_next = .{ .border = .{ .width = .{ .top = .px(1) }, .color = .all(p.border) } },
        .disclosure = .{ .name = "kit-disclosure", .display = .flex, .flex_direction = .column, .flex_shrink = 0, .min_width = .px(0) },
        .disclosure_header = .{
            .display = .flex,
            .align_items = .center,
            .gap = .px(8),
            .min_height = .px(38),
            .padding = .xy(.px(12), .px(6)),
            .color = p.text,
            .font_size = .px(14),
            .font_weight = 500,
            .user_select = false,
            .cursor = .pointer,
            .hover = &.{ .background = .color(ColorRef.mixed(p.text, 5, .transparent)) },
            .focus_visible = &.{ .outline = .{ .width = .px(2), .color = p.focus, .offset = .px(-2) } },
            .disabled = Look.disabled,
        },
        .disclosure_arrow = .{ .flex_shrink = 0, .color = p.muted, .transition = &.{.{ .props = .{ .transform = true }, .ms = 140, .ease = .{ .easing = .ease_out } }} },
        .disclosure_arrow_open = .{ .transform = .rotate(90) },
        .disclosure_content = .{
            .display = .flex,
            .flex_direction = .column,
            .gap = .px(10),
            .padding = .{ .left = .px(36), .right = .px(14), .top = .px(2), .bottom = .px(14) },
            .color = p.text,
            .font_size = .px(14),
            .animation = &.{.{ .keyframes = &.{ .{ .at = 0, .style = .{ .opacity = 0 } }, .{ .at = 1, .style = .{ .opacity = 1 } } }, .ms = 140 }},
        },
        .breadcrumbs = .{ .name = "kit-breadcrumbs", .display = .flex, .align_items = .center, .gap = .px(2), .min_width = .px(0), .font_size = .px(14), .color = p.muted },
        .crumb = .{
            .display = .flex,
            .align_items = .center,
            .gap = .px(6),
            .min_width = .px(0),
            .height = .px(26),
            .padding = .xy(.px(6), .px(0)),
            .radius = .all(r.plus(.px(-2))),
            .white_space = .nowrap,
            .user_select = false,
            .cursor = .pointer,
            .hover = &.{ .color = p.text, .background = .color(ColorRef.mixed(p.text, 8, .transparent)) },
            .focus_visible = Look.focusRing(p),
            .disabled = &.{ .cursor = .default, .background = .color(.transparent) },
            .can_drop = &.{ .color = p.text },
            .drag_over = &.{ .background = .color(ColorRef.mixed(p.accent, 28, .transparent)) },
        },
        .crumb_current = .{ .color = p.text, .font_weight = 500, .cursor = .default, .hover = &.{ .background = .color(.transparent) } },
        .crumb_separator = .{ .flex_shrink = 0, .opacity = 0.6 },
        .toolbar = .{ .name = "kit-toolbar", .display = .flex, .align_items = .center, .gap = .px(4), .flex_shrink = 0, .min_width = .px(0) },
        .toolbar_separator = .{ .width = .px(1), .height = .px(18), .flex_shrink = 0, .margin = .xy(.px(4), .px(0)), .background = .color(p.border) },
        .title_bar = .{ .name = "kit-title-bar", .display = .flex, .align_items = .center, .gap = .px(4), .flex_shrink = 0, .height = .px(40), .padding = .{ .left = .px(12) }, .font_size = .px(13), .color = p.text, .user_select = false, .touch_action = .none },
        .window_buttons = .{ .name = "kit-window-buttons", .display = .flex, .align_self = .stretch, .flex_shrink = 0, .margin = .{ .left = .px(4) } },
        .window_button = .{
            .display = .flex,
            .align_items = .center,
            .justify_content = .center,
            .width = .px(44),
            .color = p.muted,
            .hover = &.{ .color = p.text, .background = .color(ColorRef.mixed(p.text, 8, .transparent)) },
            .active = &.{ .background = .color(ColorRef.mixed(p.text, 14, .transparent)) },
        },
        .window_button_close = .{ .hover = &.{ .color = .white, .background = .color(.hex("#d13438")) }, .active = &.{ .background = .color(.hex("#b02a2e")) } },
        .sheet_backdrop = .{
            .left = .{ .justify_content = .start, .align_items = .stretch, .padding = .px(0) },
            .right = .{ .justify_content = .end, .align_items = .stretch, .padding = .px(0) },
            .top = .{ .justify_content = .start, .align_items = .stretch, .flex_direction = .column, .padding = .px(0) },
            .bottom = .{ .justify_content = .end, .align_items = .stretch, .flex_direction = .column, .padding = .px(0) },
        },
        .sheet = .{ .name = "kit-sheet", .radius = .px(0), .border = .{ .width = .px(0) } },
        .sheet_side = .{
            .left = from(.{ .width = .px(360), .border = .{ .width = .{ .right = .px(1) }, .color = .all(p.border) } }, .translate(.pct(-100), .zero)),
            .right = from(.{ .width = .px(360), .border = .{ .width = .{ .left = .px(1) }, .color = .all(p.border) } }, .translate(.pct(100), .zero)),
            .top = from(.{ .width = .auto, .border = .{ .width = .{ .bottom = .px(1) }, .color = .all(p.border) } }, .translate(.zero, .pct(-100))),
            .bottom = from(.{ .width = .auto, .border = .{ .width = .{ .top = .px(1) }, .color = .all(p.border) } }, .translate(.zero, .pct(100))),
        },
    };
}

/// It slides in from `out`.
fn from(comptime base: Style, comptime out: style.Transform) Style {
    var s = base;
    s.animation = &.{.{ .keyframes = &.{ .{ .at = 0, .style = .{ .transform = out } }, .{ .at = 1, .style = .{ .transform = .identity } } }, .ms = 220, .ease = .{ .easing = .ease_out } }};
    return s;
}
