//! An image in a frame of a fixed ratio, and avatars.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 190 };

// [example]
pub const Example = struct {
    pub fn render(_: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.row(cx, .{ .style = .{ .padding = .px(24), .gap = .px(12), .flex_wrap = .wrap, .align_items = .center } }).children(.{
            kit.image(cx, .{
                .src = .{ .bytes = @embedFile("banner.jpg") },
                .alt = "The ZUI logo",
                .ratio = 16.0 / 9.0,
                .style = .{ .width = .px(240), .radius = .px(8) },
            }),
            kit.avatar(cx, .{ .name = "Ada Lovelace" }),
            kit.avatar(cx, .{ .name = "Alan Turing" }),
            kit.avatar(cx, .{ .name = "Grace Hopper", .size = .lg }),
        });
    }
};
// [/example]
