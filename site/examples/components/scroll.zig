//! A log that stays at its end, and a button that goes back to its start.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 240 };

// [example]
pub const Example = struct {
    lines: usize = 40,
    scroll: zui.Scroll = .{},

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        const log = ui.col(cx, .{ .style = .{ .gap = .px(4), .padding = .px(12) } });
        for (0..self.lines) |i| log.add(ui.div(cx, .{ .key = .of(i) }).child(ui.fmt(cx, "Line {d}", .{i + 1})));
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(12) } }).children(.{
            ui.row(cx, .{ .style = .{ .gap = .px(8) } }).children(.{
                kit.button(cx, .{ .text = "Add a line", .on_click = .on0(cx, self, addLine) }),
                kit.button(cx, .{ .text = "To the start", .on_click = .on0(cx, self, toStart) }),
            }),
            kit.scrollView(cx, .{
                .scroll = &self.scroll,
                .stick_to_end = true,
                .style = .{ .height = .px(140), .radius = .px(8), .background = .surface },
            }, log),
        });
    }

    fn addLine(self: *Example, cx: *zui.EventCx) void {
        self.lines += 1;
        cx.notify();
    }

    fn toStart(self: *Example, cx: *zui.EventCx) void {
        self.scroll.to(0, 0);
        cx.notify();
    }
};
// [/example]
