//! A menu bar whose items send actions.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 200 };

// [example]
const Zoom = struct { by: i16 };

pub const Example = struct {
    zoom: i16 = 100,

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .actions = &.{.on0(cx, self, change)} }).children(.{
            kit.menuBar(cx, .{ .menus = &.{
                .{ .text = "View", .items = &.{
                    .{ .text = "Zoom in", .action = .of(Zoom{ .by = 10 }) },
                    .{ .text = "Zoom out", .action = .of(Zoom{ .by = -10 }) },
                } },
                .{ .text = "Help", .items = &.{.{ .text = "About", .disabled = true }} },
            } }),
            ui.text(cx, .{ .style = .{ .padding = .px(24) } }, ui.fmt(cx, "Zoom: {d}%", .{self.zoom})),
        });
    }

    fn change(self: *Example, cx: *zui.EventCx, a: *const Zoom) void {
        self.zoom += a.by;
        cx.notify();
    }
};
// [/example]
