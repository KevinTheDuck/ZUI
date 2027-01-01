//! Buttons of each variant, with an icon or a count, and one that toggles.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;
const icons = kit.icons;

pub const size: [2]u32 = .{ 480, 190 };

// [example]
pub const Example = struct {
    pinned: bool = false,
    saved: u32 = 0,

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(16) } }).children(.{
            ui.row(cx, .{ .style = .{ .gap = .px(8), .flex_wrap = .wrap } }).children(.{
                kit.button(cx, .{ .text = "Save", .variant = .primary, .on_click = .on0(cx, self, save) }),
                kit.button(cx, .{ .text = "Copy", .icon = &icons.copy }),
                kit.button(cx, .{ .text = "Inbox", .end = kit.badge(cx, .{ .text = "3", .kind = .info }) }),
                kit.button(cx, .{ .text = "Cancel", .variant = .ghost }),
                kit.button(cx, .{ .text = "Delete", .variant = .danger }),
                kit.button(cx, .{ .text = "Send", .disabled = true }),
                kit.button(cx, .{ .icon = &icons.bolt, .label = "Pin", .pressed = self.pinned, .on_click = .on0(cx, self, pin) }),
            }),
            ui.fmt(cx, "Saved {d} times", .{self.saved}),
        });
    }

    fn save(self: *Example, cx: *zui.EventCx) void {
        self.saved += 1;
        cx.notify();
    }

    fn pin(self: *Example, cx: *zui.EventCx) void {
        self.pinned = !self.pinned;
        cx.notify();
    }
};
// [/example]
