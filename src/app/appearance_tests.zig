//! Light and dark: what the app follows, and what windows start from.

const std = @import("std");
const core = @import("core");
const element = @import("element");
const App = @import("App.zig");
const Headless = @import("Headless.zig");
const ui = element.ui;
const testing = std.testing;

const Said = struct {
    dark: bool = false,
    twice: u32 = 0,
    renders: u32 = 0,

    pub fn render(self: *Said, cx: *App.RenderCx) *element.Element {
        self.renders += 1;
        self.dark = cx.app.appearance(cx) == .dark;
        return ui.div(cx, .{ .style = .{ .height = .px(40), .background = .surface }, .on_double_click = .on0(cx, self, count) }).child("said");
    }

    fn count(self: *Said, _: *App.EventCx) void {
        self.twice += 1;
    }
};

test "an app follows the system's light and dark until it picks one, and its text with it" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Said, .{});
    var h: Headless = .init(app, v, .{ 100, 100 });
    defer h.deinit();
    try h.settle();
    const said = v.get(app).?;
    try testing.expect(textColor(&h).eql8(.hex("#1b1b1f")));

    app.setSystemTheme(.dark);
    try h.settle();
    try testing.expect(said.dark);
    try testing.expect(textColor(&h).eql8(.hex("#e8e8ea")));

    app.setScheme(.light);
    try h.settle();
    try testing.expect(!said.dark);
    try testing.expect(textColor(&h).eql8(.hex("#1b1b1f")));
    // Its own choice: what the system does no longer matters.
    const renders = said.renders;
    app.setSystemTheme(.light);
    app.setSystemTheme(.dark);
    try h.settle();
    try testing.expectEqual(renders, said.renders);
    try testing.expect(app.shown.named.get(.background).eql8(.hex("#f7f7f8")));

    // One that does not say has light apps.
    app.setScheme(.system);
    app.setSystemTheme(.unknown);
    try h.settle();
    try testing.expect(!said.dark);
}

fn textColor(h: *Headless) core.Color {
    return h.window.frame.hits.items[0].el.computed.color;
}

test "a double click is told once, after two clicks in a row" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Said, .{});
    var h: Headless = .init(app, v, .{ 100, 100 });
    defer h.deinit();
    try h.settle();
    const said = v.get(app).?;
    try h.click(10, 10);
    try testing.expectEqual(0, said.twice);
    try h.doubleClick(10, 10);
    try testing.expectEqual(1, said.twice);
    // By finger too.
    try h.tap(10, 10);
    try h.tap(10, 10);
    try testing.expectEqual(2, said.twice);
}
