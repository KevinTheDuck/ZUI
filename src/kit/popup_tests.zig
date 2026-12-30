//! Menus and selects past the window's edge.

const std = @import("std");
const element = @import("element");
const app_mod = @import("app");
const kit = @import("root.zig");

const ui = element.ui;
const App = app_mod.App;
const Headless = app_mod.Headless;
const testing = std.testing;

const Page = struct {
    picked: u32 = 0,

    fn pick(self: *Page, cx: *App.EventCx, n: u32) void {
        self.picked = n;
        cx.notify();
    }
    pub fn render(self: *Page, cx: *App.RenderCx) *element.Element {
        return ui.div(cx, .{ .style = .{ .height = .px(100), .display = .flex, .flex_direction = .column, .justify_content = .end } }).child(
            kit.menuButton(cx, .{ .button = .{ .text = "Menu" }, .items = &.{
                .{ .text = "One", .on_click = .on(cx, self, pick, .{1}) },
                .{ .text = "Two", .on_click = .on(cx, self, pick, .{2}) },
                .{ .text = "More", .submenu = &.{.{ .text = "Three", .on_click = .on(cx, self, pick, .{3}) }} },
            } }),
        );
    }
};

fn screen(x: f32, y: f32, w: f32, h: f32) element.Popups.Screen {
    return .{ .area = .{ .x = x, .y = y, .w = w, .h = h }, .size = .{ w, h } };
}

test "a menu with no room in the window opens past its edge, and its items and submenus work there" {
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Page, .{});
    var h: Headless = .init(app, v, .{ 180, 100 });
    defer h.deinit();
    h.window.screen = screen(-300, -300, 1000, 1000);
    try h.settle();
    const popups = &h.window.frame.popups;
    try h.click(10, 90);
    try testing.expectEqual(@as(usize, 1), popups.shown().len);
    const menu = popups.shown()[0];
    try testing.expectEqual(null, menu.parent);
    // Under its button, all of it below the window; its shadow with it.
    try testing.expect(menu.box.y >= 100 and menu.box.h > 60);
    try testing.expect(menu.bounds.y < menu.box.y and menu.bounds.w > menu.box.w);
    try testing.expect(menu.scene.quads.items.len > 0 and menu.scene.shadows.items.len == 1);
    try testing.expectEqual(@as(usize, 0), h.window.scene.shadows.items.len);
    const row = menu.box.h / 3;
    // The submenu of the third, beside it: a popup of the popup.
    try h.move(menu.box.x + 20, menu.box.y + 2.5 * row);
    try testing.expectEqual(@as(usize, 2), popups.shown().len);
    const sub = popups.shown()[1];
    try testing.expectEqual(@as(?u32, 0), sub.parent);
    try testing.expect(sub.box.x > menu.box.x + menu.box.w);
    try h.click(sub.box.x + 20, sub.box.y + sub.box.h / 2);
    try testing.expectEqual(@as(u32, 3), v.get(app).?.picked);
    try testing.expectEqual(@as(usize, 0), popups.shown().len);

    // By keys, which stay with the window.
    try h.click(10, 90);
    try h.press("down");
    try h.press("enter");
    try testing.expectEqual(@as(u32, 2), v.get(app).?.picked);
    try testing.expectEqual(@as(usize, 0), popups.shown().len);
}

test "a menu goes when its window loses focus or moves, and at the screen's end flips into the window" {
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Page, .{});
    var h: Headless = .init(app, v, .{ 200, 100 });
    defer h.deinit();
    h.window.screen = screen(-300, -300, 1000, 1000);
    try h.settle();
    const popups = &h.window.frame.popups;
    for ([_]@import("core").event.Event{ .{ .focus_lost = 0 }, .{ .moved = 0 } }) |e| {
        try h.click(10, 90);
        try testing.expectEqual(@as(usize, 1), popups.shown().len);
        _ = try h.window.handle(e, 0);
        try h.settle();
        try testing.expectEqual(@as(usize, 0), popups.shown().len);
        try testing.expectEqual(@as(usize, 0), h.window.frame.overlay_hits.items.len);
    }
    // The screen ends with the window: above the button, past the window's top.
    h.window.screen = screen(-300, -300, 1000, 400);
    try h.click(10, 90);
    const box = popups.shown()[0].box;
    try testing.expect(box.y < 0 and box.y + box.h < 80);
    try h.press("escape");
    // Nowhere to go past the window: in it, as without popup windows.
    h.window.screen = null;
    try h.click(10, 90);
    try testing.expectEqual(@as(usize, 0), popups.shown().len);
    try testing.expectEqual(@as(usize, 1), h.window.frame.overlay_hits.items.len);
}

const Rows = struct {
    pub fn render(_: *Rows, cx: *App.RenderCx) *element.Element {
        const all = ui.div(cx, .{ .style = .{ .height = .px(100), .overflow_y = .auto } });
        for (0..5) |i| _ = all.child(kit.contextMenu(cx, .{ .key = .of(i), .style = .{ .height = .px(40) }, .items = &.{ .{ .text = "Open" }, .{ .text = "Delete" } } }));
        return all;
    }
};

test "a menu opened past the edge of the list it is in does not scroll the list" {
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Rows, .{});
    var h: Headless = .init(app, v, .{ 300, 200 });
    defer h.deinit();
    try h.settle();
    const at = h.window.frame.hits.items[1].bounds.y;
    try h.rightClick(20, 95);
    try testing.expectEqual(@as(usize, 1), h.window.frame.overlay_hits.items.len);
    try testing.expect(h.window.frame.hits.items[h.window.frame.overlay_hits.items[0]].bounds.y >= 95);
    try testing.expectEqual(at, h.window.frame.hits.items[1].bounds.y);
}

const Dated = struct {
    pub fn render(_: *Dated, cx: *App.RenderCx) *element.Element {
        return ui.col(cx, .{ .style = .{ .height = .px(340), .justify_content = .center } }).child(kit.dateField(cx, .{ .label = "Start" }));
    }
};

test "a calendar with room neither above nor below its field stays in the window" {
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Dated, .{});
    var h: Headless = .init(app, v, .{ 400, 340 });
    defer h.deinit();
    try h.settle();
    try h.clickOn(.button, "Open calendar");
    const frame = h.window.frame;
    const box = for (frame.overlay_hits.items) |i| break frame.hits.items[i].el.bounds else return error.NoCalendar;
    try testing.expect(box.w > 250 and box.h > 250);
    try testing.expect(box.y >= 0 and box.y + box.h <= 340);
}

/// A menu in a bar over a page that has the focus.
const Bar = struct {
    keeps: bool = true,

    fn pressed(self: *Bar, e: *element.MouseEvent) void {
        if (self.keeps) e.keepFocus();
    }
    pub fn render(self: *Bar, cx: *App.RenderCx) *element.Element {
        return ui.col(cx, .{}).children(.{
            ui.div(cx, .{ .style = .{ .height = .px(40) }, .on_mouse_down = .on0(cx, self, pressed) }).child(kit.menuButton(cx, .{ .button = .{ .text = "Menu" }, .items = &.{ .{ .text = "One" }, .{ .text = "Two" } } })),
            ui.div(cx, .{ .style = .{ .height = .px(60) }, .focus = .of("page") }),
        });
    }
};

test "a menu in a bar that keeps the focus gives it back to the page" {
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Bar, .{});
    var h: Headless = .init(app, v, .{ 200, 100 });
    defer h.deinit();
    try h.settle();
    const page: element.Element.Key = .of("page");
    for ([_]bool{ true, false }) |keeps| {
        v.get(app).?.keeps = keeps;
        for ([_][]const u8{ "enter", "escape" }) |key| {
            try h.click(100, 80);
            try testing.expectEqual(page, h.window.input.focused);
            try h.click(10, 10);
            try testing.expect(h.window.input.focused != page);
            try h.press(key);
            try testing.expectEqual(keeps, h.window.input.focused == page);
        }
    }
}
