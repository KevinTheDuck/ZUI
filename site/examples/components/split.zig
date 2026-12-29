//! Two panes, the second of which is split again.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 560, 240 };

// [example]
const pane: zui.Style = .{ .padding = .px(12) };

pub const Example = struct {
    sidebar: f32 = 160,
    top: f32 = 0.6,

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return kit.splitPane(
            cx,
            .{ .bind = &self.sidebar, .min = .px(80), .max = .px(320), .label = "Sidebar", .style = .{ .height = .pct(100) } },
            ui.text(cx, .{ .class = &.{&pane} }, "Files"),
            kit.splitPane(
                cx,
                .{ .bind = &self.top, .share = true, .vertical = true, .min = .px(40), .min_end = .px(40), .label = "Editor", .style = .{ .height = .pct(100) } },
                ui.text(cx, .{ .class = &.{&pane} }, "Editor"),
                ui.text(cx, .{ .class = &.{&pane} }, "Terminal"),
            ),
        );
    }
};
// [/example]
