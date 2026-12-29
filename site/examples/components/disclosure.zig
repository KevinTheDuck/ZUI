//! A section of its own, and an accordion with one section open at a time.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 300 };

// [example]
pub const Example = struct {
    advanced: bool = false,

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(16) } }).children(.{
            kit.disclosure(cx, .{ .title = "Advanced", .bind = &self.advanced }, "Proxy, ports and logging"),
            kit.accordion(cx, .{ .one = true }, &.{
                .{ .title = "Shipping", .content = ui.text(cx, .{}, "Two to four working days"), .open = true },
                .{ .title = "Returns", .content = ui.text(cx, .{}, "Within 30 days") },
                .{ .title = "Warranty", .content = ui.text(cx, .{}, "Two years") },
            }),
        });
    }
};
// [/example]
