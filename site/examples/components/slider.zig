//! A slider, and one with steps that shows its value.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 130 };

// [example]
pub const Example = struct {
    volume: f32 = 40,
    zoom: f32 = 100,

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        const zoom = ui.fmt(cx, "{d:.0}%", .{self.zoom});
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(24) } }).children(.{
            kit.slider(cx, .{ .label = "Volume", .bind = &self.volume, .style = .{ .width = .pct(100) } }),
            ui.row(cx, .{ .style = .{ .gap = .px(12), .align_items = .center } }).children(.{
                kit.slider(cx, .{ .label = "Zoom", .bind = &self.zoom, .min = 50, .max = 200, .step = 10, .value_text = zoom, .style = .{ .flex_grow = 1 } }),
                ui.text(cx, .{ .style = .{ .width = .px(48), .text_align = .end } }, zoom),
            }),
        });
    }
};
// [/example]
