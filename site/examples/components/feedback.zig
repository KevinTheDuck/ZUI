//! Progress, a spinner, badges, a placeholder and a banner.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 290 };

// [example]
pub const Example = struct {
    offline: bool = true,

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(16) } }).children(.{
            kit.progress(cx, .{ .label = "Copying", .value = 0.6 }),
            ui.row(cx, .{ .style = .{ .gap = .px(12), .align_items = .center } }).children(.{
                kit.spinner(cx, .{}),
                kit.badge(cx, .{ .text = "Beta", .kind = .info }),
                kit.badge(cx, .{ .text = "Online", .kind = .success }),
                kit.badge(cx, .{ .text = "Failed", .kind = .danger }),
            }),
            ui.col(cx, .{ .style = .{ .gap = .px(8) } }).children(.{
                kit.skeleton(cx, .{ .width = .pct(70) }),
                kit.skeleton(cx, .{ .width = .pct(45) }),
            }),
            if (self.offline) kit.banner(cx, .{
                .kind = .warning,
                .text = "No connection",
                .description = "Changes are saved on this device.",
                .on_close = .on0(cx, self, hide),
            }) else null,
        });
    }

    fn hide(self: *Example, cx: *zui.EventCx) void {
        self.offline = false;
        cx.notify();
    }
};
// [/example]
