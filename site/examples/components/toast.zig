//! Toasts, one of them with an action.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 260 };

// [example]
pub const Example = struct {
    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.row(cx, .{ .style = .{ .padding = .px(24), .gap = .px(8) } }).children(.{
            kit.button(cx, .{ .text = "Save", .on_click = .on0(cx, self, save) }),
            kit.button(cx, .{ .text = "Archive", .on_click = .on0(cx, self, archive) }),
            // Once, in the root view.
            kit.toaster(cx, .{}),
        });
    }

    fn save(_: *Example, cx: *zui.EventCx) void {
        kit.toast(cx, .{ .text = "Saved", .kind = .success });
    }

    fn archive(self: *Example, cx: *zui.EventCx) void {
        kit.toast(cx, .{ .text = "Archived", .action = .{ .text = "Undo", .on_click = .on0(cx, self, undo) } });
    }

    fn undo(_: *Example, cx: *zui.EventCx) void {
        kit.toast(cx, .{ .text = "Restored" });
    }
};
// [/example]
