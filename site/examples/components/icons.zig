//! All the icons, with their names.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;
const icons = kit.icons;

pub const size: [2]u32 = .{ 600, 700 };

// [example]
const tile: zui.Style = .{ .width = .px(92), .padding = .xy(.px(2), .px(10)), .gap = .px(8), .align_items = .center, .font_size = .px(11) };

pub const Example = struct {
    pub fn render(_: *Example, cx: *zui.RenderCx) *zui.Element {
        const grid = ui.row(cx, .{ .style = .{ .padding = .px(16), .flex_wrap = .wrap } });
        for (std.enums.values(icons.Name)) |name| grid.add(ui.col(cx, .{ .key = .of(name), .class = &.{&tile} }).children(.{
            ui.icon(cx, .{}, icons.get(name), .px(24)),
            @tagName(name),
        }));
        return grid;
    }
};
// [/example]
