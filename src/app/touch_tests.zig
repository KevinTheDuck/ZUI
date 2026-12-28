//! Fingers on a touch screen and a touchpad, in a window.

const std = @import("std");
const element = @import("element");
const style = @import("style");
const core = @import("core");
const App = @import("App.zig");
const Headless = @import("Headless.zig");
const ui = element.ui;
const testing = std.testing;

const Card = struct { id: u32 };

const Page = struct {
    clicks: u32 = 0,
    doubles: u32 = 0,
    menus: u32 = 0,
    long: u32 = 0,
    zoom: f32 = 1,
    presses: u32 = 0,
    moves: u32 = 0,
    dropped: u32 = 0,
    scroll: element.Scroll = .{},

    const list: style.Style = .{ .width = .px(200), .height = .px(200), .overflow = .auto };
    const row: style.Style = .{ .height = .px(100) };
    const spot: style.Style = .{ .position = .absolute, .width = .px(100), .height = .px(100) };

    const first: style.Style = .{ .inset = .{ .left = .px(0), .top = .px(0) } };
    const middle: style.Style = .{ .inset = .{ .left = .px(100), .top = .px(0) } };
    const last: style.Style = .{ .inset = .{ .left = .px(200), .top = .px(0) } };

    fn click(self: *Page, e: *element.MouseEvent) void {
        self.clicks += 1;
        if (e.clicks == 2) self.doubles += 1;
    }
    fn menu(self: *Page, _: *element.MouseEvent) void {
        self.menus += 1;
    }
    fn hold(self: *Page, _: *element.MouseEvent) void {
        self.long += 1;
    }
    fn pinch(self: *Page, e: *element.PinchEvent) void {
        self.zoom *= e.scale;
    }
    fn press(self: *Page, _: *element.MouseEvent) void {
        self.presses += 1;
    }
    fn move(self: *Page, e: *element.MouseEvent) void {
        if (e.held == .left) self.moves += 1;
    }
    fn drop(self: *Page, d: *const element.dragging.Drop(Card)) void {
        self.dropped = d.item.id;
    }

    pub fn render(self: *Page, cx: *App.RenderCx) *element.Element {
        return ui.div(cx, .{}).children(.{
            ui.div(cx, .{ .key = .of("list"), .style = list, .scroll = &self.scroll, .on_click = .on0(cx, self, click), .on_context_menu = .on0(cx, self, menu) }).children(.{
                ui.div(cx, .{ .style = row, .on_long_press = .on0(cx, self, hold) }),
                ui.div(cx, .{ .style = row }),
                ui.div(cx, .{ .style = .{ .height = .px(4800) } }),
            }),
            ui.div(cx, .{ .style = .{ .position = .absolute, .inset = .{ .left = .px(200), .top = .px(0) }, .width = .px(400), .height = .px(100) } }).children(.{
                ui.div(cx, .{ .class = &.{ &spot, &first }, .style = .{ .touch_action = .pan_y }, .on_mouse_down = .on0(cx, self, press), .on_mouse_move = .on0(cx, self, move) }),
                ui.div(cx, .{ .class = &.{ &spot, &middle }, .drag = .of(cx, Card{ .id = 7 }), .on_click = .on0(cx, self, click), .on_pinch = .on0(cx, self, pinch) }),
                ui.div(cx, .{ .class = &.{ &spot, &last }, .drops = &.{.on(cx, self, drop, .{})} }),
            }),
        });
    }
};

test "a finger that taps clicks, twice for a double click, and leaves nothing hovered" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Page, .{});
    const page = view.get(app).?;
    var h: Headless = .init(app, view, .{ 800, 600 });
    defer h.deinit();
    try h.settle();
    try h.tap(50, 150);
    try testing.expectEqual(1, page.clicks);
    try h.advance(100);
    try h.tap(52, 151);
    try testing.expectEqual(2, page.clicks);
    try testing.expectEqual(1, page.doubles);
    try testing.expectEqual(0, h.window.input.hovered.items.len);
}

test "a finger scrolls what is under it, which goes on when let go and stops under the next" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Page, .{});
    const page = view.get(app).?;
    var h: Headless = .init(app, view, .{ 800, 600 });
    defer h.deinit();
    try h.settle();
    try h.swipe(.{ 50, 180 }, .{ 50, 60 }, 100);
    const let_go = page.scroll.offset[1];
    try testing.expect(let_go > 80 and let_go <= 120);
    try h.advance(100);
    try testing.expect(page.scroll.offset[1] > let_go + 40);
    try h.touch(.start, 50, 100);
    const stopped = page.scroll.offset[1];
    try h.advance(200);
    try testing.expectEqual(stopped, page.scroll.offset[1]);
    try h.touch(.end, 50, 100);
    try testing.expectEqual(0, page.clicks);
    // Let go of after resting, it stays.
    try h.touch(.start, 50, 100);
    try h.touch(.move, 50, 60);
    try h.touch(.move, 50, 40);
    const there = page.scroll.offset[1];
    try h.advance(300);
    try h.touch(.end, 50, 40);
    try h.advance(300);
    try testing.expectEqual(there, page.scroll.offset[1]);
    // It ends at the end.
    for (0..12) |_| {
        try h.swipe(.{ 50, 190 }, .{ 50, 10 }, 48);
        try h.advance(1500);
    }
    try testing.expectEqual(page.scroll.max[1], page.scroll.offset[1]);
    try testing.expect(!page.scroll.moving());
}

test "flicks one after another add up" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Page, .{});
    const page = view.get(app).?;
    var h: Headless = .init(app, view, .{ 800, 600 });
    defer h.deinit();
    try h.settle();
    try h.swipe(.{ 50, 180 }, .{ 50, 80 }, 96);
    const alone = page.scroll.fling.?.velocity[1];
    try h.advance(100);
    try h.swipe(.{ 50, 180 }, .{ 50, 80 }, 96);
    try testing.expect(page.scroll.fling.?.velocity[1] > alone * 1.3);
    // Not with one the other way, nor with a slow one.
    try h.advance(100);
    try h.swipe(.{ 50, 80 }, .{ 50, 180 }, 96);
    try testing.expectApproxEqRel(-alone, page.scroll.fling.?.velocity[1], 0.05);
    page.scroll.to(0, 1000);
    try h.swipe(.{ 50, 180 }, .{ 50, 80 }, 96);
    try h.advance(50);
    try h.swipe(.{ 50, 180 }, .{ 50, 20 }, 480);
    try testing.expect(page.scroll.fling.?.velocity[1] < alone);
}

test "a finger held is a long press, a menu or a lift, and never a click" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Page, .{});
    const page = view.get(app).?;
    var h: Headless = .init(app, view, .{ 800, 600 });
    defer h.deinit();
    try h.settle();
    try h.longPress(50, 50);
    try testing.expectEqual(1, page.long);
    try testing.expectEqual(0, page.menus);
    try h.longPress(50, 150);
    try testing.expectEqual(1, page.menus);
    try h.touch(.start, 350, 50);
    try h.advance(600);
    try h.touch(.move, 420, 50);
    try h.touch(.move, 450, 50);
    try h.touch(.end, 450, 50);
    try testing.expectEqual(7, page.dropped);
    try testing.expectEqual(0, page.clicks);
}

test "a box that asks for the finger along an axis has it as a press" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Page, .{});
    const page = view.get(app).?;
    var h: Headless = .init(app, view, .{ 800, 600 });
    defer h.deinit();
    try h.settle();
    try h.swipe(.{ 250, 20 }, .{ 250, 90 }, 64);
    try testing.expectEqual(0, page.presses);
    try h.swipe(.{ 210, 50 }, .{ 290, 50 }, 64);
    try testing.expectEqual(1, page.presses);
    try testing.expect(page.moves > 1);
    // Taken by the system, a press is let go of.
    try h.touch(.start, 210, 50);
    try h.touch(.move, 250, 50);
    try h.touch(.cancel, 250, 50);
    try testing.expectEqual(null, h.window.input.pressed);
}

test "a finger's first move tells whether it is for something here or for a page around" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Page, .{});
    var h: Headless = .init(app, view, .{ 800, 600 });
    defer h.deinit();
    try h.settle();
    const first = struct {
        fn move(hh: *Headless, from: [2]f32, by: [2]f32) !bool {
            try hh.touch(.start, from[0], from[1]);
            const fx = try hh.window.handle(.{ .touch = .{ .window = 0, .finger = 1, .x = from[0] + by[0], .y = from[1] + by[1], .phase = .move } }, hh.now_ms);
            try hh.touch(.cancel, from[0], from[1]);
            return fx.taken;
        }
    }.move;
    // The list scrolls on, and not back from its start.
    try testing.expect(try first(&h, .{ 50, 150 }, .{ 0, -3 }));
    try testing.expect(!try first(&h, .{ 50, 150 }, .{ 0, 3 }));
    try testing.expect(!try first(&h, .{ 50, 150 }, .{ 3, 0 }));
    // The box has asked for one axis.
    try testing.expect(try first(&h, .{ 250, 50 }, .{ 3, 1 }));
    try testing.expect(!try first(&h, .{ 250, 50 }, .{ 1, 3 }));
    // What was lifted is dragged.
    try h.touch(.start, 350, 50);
    try h.advance(600);
    try testing.expect((try h.window.handle(.{ .touch = .{ .window = 0, .finger = 1, .x = 352, .y = 50, .phase = .move } }, h.now_ms)).taken);
    try h.touch(.cancel, 352, 50);
}

test "two fingers pinch where it is heard" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Page, .{});
    const page = view.get(app).?;
    var h: Headless = .init(app, view, .{ 800, 600 });
    defer h.deinit();
    try h.settle();
    const Step = struct { u64, core.event.Touch.Phase, f32 };
    for ([_]Step{ .{ 1, .start, 340 }, .{ 2, .start, 360 }, .{ 1, .move, 330 }, .{ 2, .move, 370 }, .{ 2, .end, 370 }, .{ 1, .move, 310 }, .{ 1, .end, 310 } }) |s|
        _ = try h.window.handle(.{ .touch = .{ .window = 0, .finger = s[0], .phase = s[1], .x = s[2], .y = 50 } }, h.now_ms);
    try testing.expectApproxEqAbs(2, page.zoom, 0.001);
    try testing.expectEqual(0, page.clicks);
    try h.tap(350, 50);
    try testing.expectEqual(1, page.clicks);
}

test "a touchpad scrolls at once and goes on when its fingers lift" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Page, .{});
    const page = view.get(app).?;
    var h: Headless = .init(app, view, .{ 800, 600 });
    defer h.deinit();
    try h.settle();
    for (1..9) |i| {
        _ = try h.window.handle(.{ .mouse_wheel = .{ .window = 0, .x = 50, .y = 50, .dx = 0, .dy = 10, .touchpad = true, .mods = .{} } }, h.now_ms);
        try h.settle();
        try testing.expectEqual(@as(f32, @floatFromInt(i * 10)), page.scroll.offset[1]);
        try h.advance(10);
    }
    _ = try h.window.handle(.{ .scroll_released = .{ .window = 0, .x = 50, .y = 50, .mods = .{} } }, h.now_ms);
    try h.advance(200);
    try testing.expect(page.scroll.offset[1] > 150);
    try h.advance(2000);
    try testing.expect(!page.scroll.moving());
}

test "what a finger taps shows pressed for a moment, however short the tap, and what it scrolls does not" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Page, .{});
    var h: Headless = .init(app, view, .{ 800, 600 });
    defer h.deinit();
    try h.settle();
    try testing.expect(!pressedAt(&h, 50, 150));
    try h.tap(50, 150);
    try testing.expect(pressedAt(&h, 50, 150));
    try testing.expect(!pressedAt(&h, 350, 50));
    try h.advance(200);
    try testing.expect(!pressedAt(&h, 50, 150));
    // The next finger ends it at once.
    try h.tap(50, 150);
    try h.touch(.start, 350, 50);
    try testing.expect(!pressedAt(&h, 50, 150));
    try h.touch(.end, 350, 50);
    try testing.expect(pressedAt(&h, 350, 50));
    try h.advance(200);
    // One that showed for long enough ends with the finger.
    try h.touch(.start, 50, 150);
    try h.advance(300);
    try testing.expect(pressedAt(&h, 50, 150));
    try h.touch(.end, 50, 150);
    try testing.expect(!pressedAt(&h, 50, 150));
    try h.swipe(.{ 50, 180 }, .{ 50, 60 }, 60);
    try testing.expect(!pressedAt(&h, 50, 100));
}

fn pressedAt(h: *Headless, x: f32, y: f32) bool {
    const frame = &h.window.frame;
    const s = h.window.input.states();
    return s.f(s.ctx, frame.hits.items[frame.hitTest(x, y).?].el).active;
}
