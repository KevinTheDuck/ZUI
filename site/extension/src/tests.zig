const std = @import("std");
const zui = @import("zui");
const root = @import("root.zig");

const Page = struct {
    pub fn render(_: *Page, cx: *zui.RenderCx) *zui.Element {
        return root.view(cx, .{ .text = "Hello" });
    }
};

test "the text shows" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    var h: zui.app.Headless = .init(app, try app.view(Page, .{}), .{ 200, 100 });
    defer h.deinit();
    try h.settle();
    const shown = try h.dumpAlloc(std.testing.allocator);
    defer std.testing.allocator.free(shown);
    try std.testing.expect(std.mem.find(u8, shown, "Hello") != null);
}
