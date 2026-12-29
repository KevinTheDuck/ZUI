//! A color picker, beside what it colors.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 310 };

// [example]
pub const Example = struct {
    fill: zui.Color = .hex("#4f7fe0"),

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.row(cx, .{ .style = .{ .padding = .px(24), .gap = .px(24), .flex_wrap = .wrap } }).children(.{
            kit.colorPicker(cx, .{ .label = "Fill", .bind = &self.fill, .alpha = true }),
            ui.div(cx, .{ .style = .{ .width = .px(96), .height = .px(96), .radius = .px(12), .background = .of(self.fill) } }),
        });
    }
};
// [/example]
