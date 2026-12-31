//! A panel with checkboxes that a button opens.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 220 };

// [example]
pub const Example = struct {
    unread: bool = true,
    flagged: bool = false,

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.row(cx, .{ .style = .{ .padding = .px(24), .gap = .px(12), .flex_wrap = .wrap, .align_items = .center, .align_content = .start } }).children(.{
            kit.popover(cx, .{ .button = .{ .text = "Filter" }, .style = .{ .width = .px(200) } }, .{
                kit.checkbox(cx, .{ .text = "Unread", .bind = &self.unread }),
                kit.checkbox(cx, .{ .text = "Flagged", .bind = &self.flagged }),
            }),
            if (self.unread or self.flagged) "Some messages are hidden" else "All messages",
        });
    }
};
// [/example]
