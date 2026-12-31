//! Popovers opened and closed by the pointer, keys and the app, and where focus goes.

const std = @import("std");
const element = @import("element");
const app_mod = @import("app");
const kit = @import("root.zig");

const ui = element.ui;
const App = app_mod.App;
const Headless = app_mod.Headless;
const testing = std.testing;

const Page = struct {
    wrap: bool = false,
    behind: u32 = 0,
    around: u32 = 0,
    own: ?bool = null,
    asked: ?bool = null,

    fn press(self: *Page) void {
        self.behind += 1;
    }
    fn pressAround(self: *Page) void {
        self.around += 1;
    }
    fn ask(self: *Page, e: *kit.Change(bool)) void {
        self.asked = e.value;
    }

    pub fn render(self: *Page, cx: *App.RenderCx) *element.Element {
        return ui.div(cx, .{ .focus = .of("page"), .style = .{ .display = .flex, .gap = .px(200), .height = .px(300), .align_items = .start }, .on_click = .on0(cx, self, pressAround) }).children(.{
            kit.popover(cx, .{ .button = .{ .text = "View" }, .value = self.own, .on_change = if (self.own != null) .on0(cx, self, ask) else null }, .{
                kit.checkbox(cx, .{ .text = "Wrap", .bind = &self.wrap }),
                "Some text",
            }),
            kit.button(cx, .{ .text = "Behind", .focus = .of("behind"), .on_click = .on0(cx, self, press) }),
        });
    }
};

const Open = struct {
    app: *App,
    page: *Page,
    h: Headless,

    fn init(self: *Open, page: Page) !void {
        self.app = try .create(testing.allocator, .{});
        const v = try self.app.view(Page, page);
        self.page = v.get(self.app).?;
        self.h = .init(self.app, v, .{ 600, 400 });
        try self.h.settle();
    }

    fn deinit(self: *Open) void {
        self.h.deinit();
        self.app.destroy();
    }

    /// With the pointer.
    fn click(self: *Open, role: Headless.Role, name: []const u8) !void {
        const b = ((try self.h.access()).find(role, name) orelse return error.NotThere).bounds;
        try self.h.click(b.x + b.w / 2, b.y + b.h / 2);
    }

    fn isOpen(self: *Open) !bool {
        return (try self.h.access()).find(.dialog, "View") != null;
    }
};

test "a popover opens from its button, and what is in it is used without closing it" {
    var o: Open = undefined;
    try o.init(.{});
    defer o.deinit();
    try testing.expect(!try o.isOpen());
    try o.click(.button, "View");
    try testing.expect(try o.isOpen());
    const around = o.page.around;
    try o.click(.checkbox, "Wrap");
    try testing.expect(o.page.wrap and try o.isOpen());
    // Its clicks don't reach what the button is in.
    try testing.expectEqual(around, o.page.around);
    try o.click(.button, "View");
    try testing.expect(!try o.isOpen());
}

test "focus goes into a popover, and back to where it was with Escape" {
    var o: Open = undefined;
    try o.init(.{});
    defer o.deinit();
    const input = &o.h.window.input;
    input.focus(.of("page"));
    try o.h.settle();
    try o.h.press("tab");
    const button = input.focused;
    try o.h.press("enter");
    try testing.expect(try o.isOpen());
    try testing.expect(input.focused != button);
    try o.h.press("tab");
    try o.h.press("space");
    try testing.expect(o.page.wrap);
    try o.h.press("escape");
    try testing.expect(!try o.isOpen());
    try testing.expectEqual(button, input.focused);
}

test "a press outside closes a popover, does what is pressed and keeps the focus there" {
    var o: Open = undefined;
    try o.init(.{});
    defer o.deinit();
    try o.click(.button, "View");
    try o.click(.button, "Behind");
    try testing.expect(!try o.isOpen());
    try testing.expectEqual(1, o.page.behind);
    try testing.expectEqual(element.Element.Key.of("behind"), o.h.window.input.focused);
}

test "an app that keeps the state decides whether a popover is open" {
    var o: Open = undefined;
    try o.init(.{ .own = true });
    defer o.deinit();
    try testing.expect(try o.isOpen());
    try o.h.press("escape");
    try testing.expectEqual(false, o.page.asked);
    try testing.expect(try o.isOpen());
}
