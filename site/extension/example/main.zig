const std = @import("std");
const zui = @import("zui");
const template = @import("template");

const Page = struct {
    const page: zui.Style = .{ .height = .pct(100), .align_items = .center, .justify_content = .center };

    pub fn render(_: *Page, cx: *zui.RenderCx) *zui.Element {
        return zui.ui.col(cx, .{ .class = &.{&page} }).child(template.view(cx, .{ .text = "Hello" }));
    }
};

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Page, .{}), .{ .title = "Template", .size = .{ 480, 320 } });
}
