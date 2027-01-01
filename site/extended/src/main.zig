//! An app with an extension, added as `build.zig` of an app does.

const std = @import("std");
const zui = @import("zui");
const template = @import("template");

const Page = struct {
    pub fn render(_: *Page, cx: *zui.RenderCx) *zui.Element {
        return template.view(cx, .{ .text = "Hello" });
    }
};

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Page, .{}), .{ .title = "Extended" });
}

test "the extension uses the app's ZUI" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    var h: zui.app.Headless = .init(app, try app.view(Page, .{}), .{ 200, 100 });
    defer h.deinit();
    try h.settle();
}
