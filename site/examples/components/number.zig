//! Number fields of an integer and of a fraction with a unit.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 130 };

// [example]
pub const Example = struct {
    copies: u16 = 1,
    margin: f32 = 2.5,

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.row(cx, .{ .style = .{ .padding = .px(24), .gap = .px(16) } }).children(.{
            kit.numberField(cx, u16, .{ .label = "Copies", .bind = &self.copies, .min = 1, .max = 99, .style = .{ .flex_grow = 1 } }),
            kit.numberField(cx, f32, .{ .label = "Margin", .bind = &self.margin, .min = 0, .step = 0.5, .unit = "cm", .style = .{ .flex_grow = 1 } }),
        });
    }
};
// [/example]
