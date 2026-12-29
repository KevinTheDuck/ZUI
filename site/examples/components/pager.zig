//! A pager of twelve pages.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 130 };

// [example]
pub const Example = struct {
    page: usize = 4,

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(16), .align_items = .center } }).children(.{
            ui.fmt(cx, "Page {d} of 12", .{self.page}),
            kit.pager(cx, .{ .pages = 12, .bind = &self.page }),
        });
    }
};
// [/example]
