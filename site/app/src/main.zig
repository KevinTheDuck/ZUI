const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

// [view]
pub const Counter = struct {
    count: zui.Signal(u32) = .init(0),

    pub fn render(self: *Counter, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .class = &.{&page} }).children(.{
            ui.fmt(cx, "Clicked {d} times", .{self.count.get(cx)}),
            kit.button(cx, .{ .text = "Click me", .on_click = .on0(cx, self, click) }),
        });
    }

    const page: zui.Style = .{
        .height = .pct(100),
        .align_items = .center,
        .justify_content = .center,
        .gap = .px(16),
        .font_size = .px(24),
    };

    fn click(self: *Counter, cx: *zui.EventCx) void {
        self.count.set(cx, self.count.peek() + 1);
    }
};
// [/view]

// [main]
pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Counter, .{}), .{ .title = "Counter", .size = .{ 480, 320 } });
}
// [/main]

// [test]
test "a click counts" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Counter, .{});
    var h: zui.app.Headless = .init(app, view, .{ 480, 320 });
    defer h.deinit();
    try h.settle();

    try h.clickOn(.button, "Click me");
    try h.clickOn(.button, "Click me");
    try std.testing.expectEqual(2, view.get(app).?.count.peek());
}
// [/test]
