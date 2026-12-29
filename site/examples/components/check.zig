//! Checkboxes, one of which stands for the others, and a switch.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 190 };

// [example]
pub const Example = struct {
    mail: bool = true,
    chat: bool = false,
    sound: bool = true,

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        const all = self.mail and self.chat;
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(16) } }).children(.{
            kit.checkbox(cx, .{
                .text = "All notifications",
                .value = all,
                .mixed = self.mail != self.chat,
                .on_change = .on(cx, self, setAll, .{}),
            }),
            ui.col(cx, .{ .style = .{ .gap = .px(10), .padding = .{ .left = .px(24) } } }).children(.{
                kit.checkbox(cx, .{ .text = "Mail", .bind = &self.mail }),
                kit.checkbox(cx, .{ .text = "Chat", .bind = &self.chat }),
            }),
            kit.toggleSwitch(cx, .{ .text = "Play a sound", .bind = &self.sound }),
        });
    }

    fn setAll(self: *Example, cx: *zui.EventCx, e: *kit.Change(bool)) void {
        self.mail = e.value;
        self.chat = e.value;
        cx.notify();
    }
};
// [/example]
