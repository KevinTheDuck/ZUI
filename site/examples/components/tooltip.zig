//! Tooltips above and beside buttons.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;
const icons = kit.icons;

pub const size: [2]u32 = .{ 480, 130 };

// [example]
pub const Example = struct {
    pub fn render(_: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.row(cx, .{ .style = .{ .padding = .px(48), .gap = .px(12) } }).children(.{
            kit.tooltip(cx, .{ .text = "Rename", .shortcut = "F2" }, kit.button(cx, .{ .icon = &icons.pencil, .label = "Rename" })),
            kit.tooltip(cx, .{ .text = "Copy the link", .side = .right }, kit.button(cx, .{ .icon = &icons.copy, .label = "Copy" })),
        });
    }
};
// [/example]
