//! Long presses, pans, pinches, selecting text from the keyboard and pasting with the middle
//! button, in a window.

const std = @import("std");
const element = @import("element");
const text = @import("text");
const style = @import("style");
const core = @import("core");
const App = @import("App.zig");
const Headless = @import("Headless.zig");
const ui = element.ui;
const testing = std.testing;

const Counts = struct { clicks: u32 = 0, long: u32 = 0, pans: u32 = 0, last: ?element.PanEvent = null, zoom: f32 = 1, inner: u32 = 0, at: [2]f32 = .{ 0, 0 } };

const Map = struct {
    n: Counts = .{},
    scroll: element.Scroll = .{},
    pannable: bool = true,

    const box: style.Style = .{ .width = .px(200), .height = .px(100), .overflow = .auto };
    const tall: style.Style = .{ .width = .px(200), .height = .px(400) };
    const pin: style.Style = .{ .width = .px(40), .height = .px(20) };

    fn click(self: *Map, _: *element.MouseEvent) void {
        self.n.clicks += 1;
    }
    fn long(self: *Map, e: *element.MouseEvent) void {
        self.n.long += 1;
        self.n.at = e.local;
    }
    fn pan(self: *Map, e: *element.PanEvent) void {
        self.n.pans += 1;
        self.n.last = e.*;
    }
    fn pinch(self: *Map, e: *element.PinchEvent) void {
        self.n.zoom *= e.scale;
    }
    fn innerDown(self: *Map, e: *element.MouseEvent) void {
        self.n.inner += 1;
        e.keepSelection();
    }
    pub fn render(self: *Map, cx: *App.RenderCx) *element.Element {
        return ui.div(cx, .{
            .style = box,
            .scroll = &self.scroll,
            .on_click = .on0(cx, self, click),
            .on_long_press = .on0(cx, self, long),
            .on_pan = if (self.pannable) .on0(cx, self, pan) else null,
            .on_pinch = .on0(cx, self, pinch),
        }).child(ui.div(cx, .{ .style = tall }).children(.{
            ui.div(cx, .{ .style = pin, .on_mouse_down = .on0(cx, self, innerDown) }),
            "some words on the map",
        }));
    }
};

test "a press held in place is a long press and no click; one let go or moved is not" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Map, .{ .pannable = false });
    const m = view.get(app).?;
    var h: Headless = .init(app, view, .{ 300, 200 });
    defer h.deinit();
    try h.settle();

    try h.click(100, 60);
    try testing.expectEqual(@as(u32, 1), m.n.clicks);
    try h.hold(100, 60);
    try h.advance(400);
    try testing.expectEqual(@as(u32, 0), m.n.long);
    try h.advance(150);
    try testing.expectEqual(@as(u32, 1), m.n.long);
    try testing.expectEqual([2]f32{ 100, 60 }, m.n.at);
    try h.advance(1000);
    try h.release(100, 60);
    try testing.expectEqual(@as(u32, 1), m.n.long);
    try testing.expectEqual(@as(u32, 1), m.n.clicks);

    try h.hold(100, 60);
    try h.move(110, 60);
    try h.advance(1000);
    try h.release(110, 60);
    try testing.expectEqual(@as(u32, 1), m.n.long);
    // Without a pan to take it, a drag within the box clicks, as in a browser.
    try testing.expectEqual(@as(u32, 2), m.n.clicks);
}

test "a pan follows the pointer past the box's edge, selects no text and does not click" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Map, .{});
    const m = view.get(app).?;
    var h: Headless = .init(app, view, .{ 300, 200 });
    defer h.deinit();
    try h.settle();

    try h.hold(60, 30);
    try h.move(62, 30);
    try testing.expectEqual(@as(u32, 0), m.n.pans);
    try h.move(80, 30);
    try testing.expectEqual(element.GesturePhase.start, m.n.last.?.phase);
    try testing.expectEqual([2]f32{ 20, 0 }, m.n.last.?.delta);
    try h.move(290, 190);
    try testing.expectEqual([2]f32{ 230, 160 }, m.n.last.?.total);
    try h.advance(600);
    try h.release(290, 190);
    try testing.expectEqual(element.GesturePhase.end, m.n.last.?.phase);
    try testing.expectEqual([2]f32{ 0, 0 }, m.n.last.?.velocity);
    try testing.expectEqual(@as(u32, 0), m.n.clicks);
    try testing.expectEqual(@as(u32, 0), m.n.long);
    try testing.expect(!h.window.input.text_selection.active());
    const pans = m.n.pans;

    // A press that does not go far clicks, and a box inside can keep its own.
    try h.click(60, 60);
    try testing.expectEqual(@as(u32, 1), m.n.clicks);
    try h.pointer(10, 10, 1, .{}, .{ 60, 60 });
    try testing.expectEqual(@as(u32, 1), m.n.inner);
    try testing.expectEqual(pans, m.n.pans);

    // Losing the window ends one.
    try h.hold(60, 30);
    try h.move(80, 30);
    _ = try h.window.handle(.{ .focus_lost = 0 }, h.now_ms);
    try testing.expectEqual(element.GesturePhase.cancel, m.n.last.?.phase);
}

const Dial = struct {
    turned: f32 = 0,
    last: f32 = 0,
    ups: u32 = 0,
    entered: u32 = 0,
    left: u32 = 0,
    holds: bool = true,

    fn down(self: *Dial, cx: *App.EventCx) void {
        if (self.holds) cx.holdPointer();
    }
    fn moved(self: *Dial, e: *element.MouseEvent) void {
        if (e.held == null) return;
        self.turned += e.delta[0];
        self.last = e.local[0];
    }
    fn up(self: *Dial) void {
        self.ups += 1;
    }
    fn enter(self: *Dial) void {
        self.entered += 1;
    }
    fn leave(self: *Dial) void {
        self.left += 1;
    }
    pub fn render(self: *Dial, cx: *App.RenderCx) *element.Element {
        return ui.div(cx, .{}).child(ui.div(cx, .{
            .style = .{ .width = .px(100), .height = .px(100) },
            .on_mouse_down = .on0(cx, self, down),
            .on_mouse_move = .on0(cx, self, moved),
            .on_mouse_up = .on0(cx, self, up),
            .on_mouse_enter = .on0(cx, self, enter),
            .on_mouse_leave = .on0(cx, self, leave),
        }));
    }
};

test "what was pressed gets the moves and the release, wherever they are" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Dial, .{ .holds = false });
    const d = view.get(app).?;
    var h: Headless = .init(app, view, .{ 300, 200 });
    defer h.deinit();
    try h.settle();
    try h.hold(50, 50);
    try h.move(250, 150);
    try h.release(250, 150);
    try testing.expectEqual(200, d.turned);
    try testing.expectEqual(1, d.ups);

    // Pressed elsewhere, what it is released over is told.
    try h.hold(250, 150);
    try h.release(50, 50);
    try testing.expectEqual(2, d.ups);
    // Once is enough for both.
    try h.click(50, 50);
    try testing.expectEqual(3, d.ups);
}

test "a held pointer moves without an edge and is back where it was once the button is up" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Dial, .{});
    const d = view.get(app).?;
    var h: Headless = .init(app, view, .{ 300, 200 });
    defer h.deinit();
    try h.settle();

    const give = struct {
        fn give(to: *Headless, e: core.event.Event) !bool {
            _ = try to.window.handle(e, to.now_ms);
            return to.window.input.holding;
        }
    }.give;
    const move = struct {
        fn move(x: f32) core.event.Event {
            return .{ .mouse_moved = .{ .window = 0, .x = x, .y = 50, .mods = .{} } };
        }
    }.move;
    const button: core.event.Button = .{ .window = 0, .x = 50, .y = 50, .button = .middle, .clicks = 1, .mods = .{} };
    var lifted = button;
    lifted.x = -900;

    try testing.expect(!try give(&h, move(50)));
    try testing.expect(try give(&h, .{ .mouse_down = button }));
    for ([_]f32{ -200, -900 }) |x| try testing.expect(try give(&h, move(x)));
    try testing.expectEqual([2]f32{ -950, -900 }, [2]f32{ d.turned, d.last });
    try testing.expect(!try give(&h, .{ .mouse_up = lifted }));
    try testing.expectEqual([3]u32{ 1, 1, 0 }, [3]u32{ d.ups, d.entered, d.left });
    // The way back is no move.
    try testing.expect(!try give(&h, move(52)));
    try testing.expectEqual(@as(?[2]f32, .{ 52, 50 }), h.window.input.moved_to);

    // Losing the focus lets go of it too.
    try testing.expect(try give(&h, .{ .mouse_down = button }));
    try testing.expect(!try give(&h, .{ .focus_lost = 0 }));

    d.holds = false;
    try testing.expect(!try give(&h, .{ .mouse_down = button }));
    _ = try give(&h, move(-900));
    try testing.expectEqual(@as(u32, 1), d.left);
}

test "a pinch and the wheel with Ctrl zoom the box that asks, which does not scroll" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Map, .{});
    const m = view.get(app).?;
    var h: Headless = .init(app, view, .{ 300, 200 });
    defer h.deinit();
    try h.settle();

    try h.pinch(50, 50, 1.5);
    try h.pinch(50, 50, 2);
    try testing.expectApproxEqAbs(3, m.n.zoom, 0.001);
    const mods: core.event.Mods = if (@import("builtin").os.tag == .macos) .{ .super = true } else .{ .ctrl = true };
    _ = try h.window.handle(.{ .mouse_wheel = .{ .window = 0, .x = 50, .y = 50, .dx = 0, .dy = 120, .mods = mods } }, h.now_ms);
    try h.advance(300);
    try testing.expect(m.n.zoom < 2.6 and m.n.zoom > 2.4);
    try testing.expectEqual(@as(f32, 0), m.scroll.offset[1]);
    try h.wheel(50, 50, 1);
    try h.advance(300);
    try testing.expectEqual(@as(f32, 120), m.scroll.offset[1]);
}

const Page = struct {
    name: text.Field = .{},
    secret: text.Field = .{},
    scroll: element.Scroll = .{},
    taken: u32 = 0,

    const Mine = struct {};
    const page: style.Style = .{ .width = .px(300), .height = .px(90), .overflow = .auto, .font_size = .px(16), .line_height = .{ .len = .px(20) } };
    const field: style.Style = .{ .width = .px(200), .height = .px(20) };

    pub fn deinit(self: *Page, app: *App) void {
        self.name.deinit(app);
        self.secret.deinit(app);
    }
    fn mine(self: *Page, _: *const Mine) void {
        self.taken += 1;
    }
    pub fn render(self: *Page, cx: *App.RenderCx) *element.Element {
        return ui.div(cx, .{ .key_context = "Page", .actions = &.{.on0(cx, self, mine)} }).children(.{
            ui.input(cx, .{ .style = field }, &self.name),
            ui.input(cx, .{ .style = field, .secret = true }, &self.secret),
            ui.div(cx, .{ .style = page, .scroll = &self.scroll }).children(.{
                ui.div(cx, .{}).child("first words here"),
                ui.div(cx, .{}).child("second line"),
                ui.div(cx, .{}).child("third"),
                ui.div(cx, .{}).child("fourth"),
                ui.div(cx, .{}).child("fifth"),
                ui.div(cx, .{}).child("sixth"),
            }),
        });
    }
};

fn expectSelected(h: *Headless, want: []const u8) !void {
    const got = try h.window.input.selectedText(&h.window.frame, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

test "Shift and the arrows select text outside inputs from where it was clicked, and scroll to it" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Page, .{});
    var h: Headless = .init(app, view, .{ 300, 200 });
    defer h.deinit();
    try h.settle();

    try h.press("shift-right");
    try expectSelected(&h, "");
    try h.click(1, 50);
    try h.press("shift-right shift-right");
    try expectSelected(&h, "fi");
    try h.press("shift-left");
    try expectSelected(&h, "f");
    const word = if (@import("builtin").os.tag == .macos) "shift-alt-right" else "ctrl-shift-right";
    try h.press(word);
    try expectSelected(&h, "first");
    try h.press("shift-end");
    try expectSelected(&h, "first words here");
    try h.press(word);
    try expectSelected(&h, "first words here\nsecond");
    // Down keeps near the x it began at, through shorter lines.
    try h.click(1, 50);
    try h.press("shift-end shift-down shift-down");
    try expectSelected(&h, "first words here\nsecond line\nthird");
    try h.press("shift-up shift-up");
    try expectSelected(&h, "first words here");
    try h.press("shift-down shift-down shift-down shift-down shift-down");
    try testing.expect(view.get(app).?.scroll.offset[1] >= 29);
    try h.press("shift-down shift-up shift-up shift-up shift-up shift-up shift-up shift-up shift-up");
    try expectSelected(&h, "");
    try testing.expectEqual(@as(f32, 0), view.get(app).?.scroll.offset[1]);

    // The app's own keys come first.
    try app.keymap.bind("shift-right", .of(Page.Mine{}), "Page");
    try h.press("shift-end shift-right");
    try testing.expectEqual(@as(u32, 1), view.get(app).?.taken);
    try expectSelected(&h, "first words here");
}

test "what is selected is the primary selection, which the middle button pastes in an input" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const primary = &app.own_clipboard.selected;
    const view = try app.view(Page, .{});
    const p = view.get(app).?;
    var h: Headless = .init(app, view, .{ 300, 200 });
    defer h.deinit();
    try h.settle();

    try h.pointer(1, 50, 2, .{}, .{ 1, 50 });
    try testing.expectEqualStrings("first", primary.items);

    try h.middleClick(100, 10);
    try testing.expectEqualStrings("first", p.name.text());

    // From the keyboard it is given once the keys come up.
    try h.press("shift-left shift-left");
    try testing.expectEqualStrings("first", primary.items);
    try h.keyUp("shift-left");
    try testing.expectEqualStrings("st", primary.items);

    // A password is not given away.
    try p.secret.set(app, "hidden");
    try h.pointer(2, 30, 2, .{}, .{ 2, 30 });
    try testing.expectEqualStrings("st", primary.items);
}
