//! Drag and drop through whole windows.

const std = @import("std");
const element = @import("element");
const style = @import("style");
const text = @import("text");
const App = @import("App.zig");
const Headless = @import("Headless.zig");

const ui = element.ui;
const testing = std.testing;
const Drop = element.dragging.Drop;
const Files = element.dragging.Files;

const Card = struct { id: u32 };

/// Two columns side by side, 100 wide each, of cards 40 tall.
const Board = struct {
    column_of: [3]u8 = .{ 0, 0, 1 },
    full: bool = false,
    clicks: u32 = 0,
    over: u32 = 0,
    left: u32 = 0,
    ended: ?bool = null,
    dropped_at: [2]f32 = .{ 0, 0 },
    preview: bool = false,

    const column: style.Style = .{ .width = .px(100), .height = .px(200), .background = style.Style.bg(.hex("#111111")), .can_drop = &.{ .background = style.Style.bg(.hex("#222222")) }, .drag_over = &.{ .background = style.Style.bg(.hex("#333333")) } };
    const card: style.Style = .{ .height = .px(40), .background = style.Style.bg(.hex("#ff0000")), .dragging = &.{ .background = style.Style.bg(.hex("#00ff00")) } };

    fn place(self: *Board, cx: *App.EventCx, drop: *const Drop(Card), to: u8) void {
        self.column_of[drop.item.id] = to;
        self.dropped_at = drop.local;
        cx.notify();
    }
    fn hover(self: *Board, e: *element.dragging.DragEvent, to: u8) void {
        self.over += 1;
        if (self.full and to == 1 and e.as(Card) != null) e.refuse();
    }
    fn leave(self: *Board) void {
        self.left += 1;
    }
    fn click(self: *Board) void {
        self.clicks += 1;
    }
    fn end(self: *Board, e: *element.dragging.DragEndEvent) void {
        self.ended = e.dropped;
    }

    pub fn render(self: *Board, cx: *App.RenderCx) *element.Element {
        const root = ui.div(cx, .{ .style = .{ .display = .flex, .flex_direction = .row } });
        for (0..2) |c| {
            const col = ui.div(cx, .{
                .key = .of(c),
                .class = &.{&column},
                .drops = &.{.on(cx, self, place, .{@as(u8, @intCast(c))})},
                .on_drag_over = .on(cx, self, hover, .{@as(u8, @intCast(c))}),
                .on_drag_leave = .on0(cx, self, leave),
            });
            for (self.column_of, 0..) |in, i| if (in == c) {
                _ = col.child(ui.div(cx, .{
                    .key = .of(i),
                    .class = &.{&card},
                    .drag = .of(cx, Card{ .id = @intCast(i) }),
                    .drag_ghost = !self.preview,
                    .on_drag_end = .on(cx, self, end, .{}),
                    .on_click = .on0(cx, self, click),
                }).child("card"));
            };
            _ = root.child(col);
        }
        const shown = if (self.preview) cx.dragged(Card) else null;
        if (shown) |c|
            _ = root.child(ui.div(cx, .{ .overlay = .{ .anchor = .pointer, .gap = 8 }, .style = .{ .width = .px(30), .height = .px(10) } }).child(ui.fmt(cx, "#{d}", .{c.id})));
        return root;
    }
};

const Fixture = struct {
    app: *App,
    board: App.View(Board),
    h: Headless,

    fn init(board: Board) !Fixture {
        const app: *App = try .create(testing.allocator, .{});
        const v = try app.view(Board, board);
        var f: Fixture = .{ .app = app, .board = v, .h = .init(app, v, .{ 300, 200 }) };
        try f.h.settle();
        return f;
    }
    fn deinit(f: *Fixture) void {
        f.h.deinit();
        f.app.destroy();
    }
    fn state(f: *Fixture) *Board {
        return f.board.get(f.app).?;
    }
    fn dump(f: *Fixture, needle: []const u8) !bool {
        const out = try f.h.dumpAlloc(testing.allocator);
        defer testing.allocator.free(out);
        return std.mem.indexOf(u8, out, needle) != null;
    }
    /// How many boxes with this background were painted, and the last one's place.
    fn painted(f: *Fixture, r: f32, g: f32, b: f32) struct { n: u32, at: [2]f32 } {
        var n: u32 = 0;
        var at: [2]f32 = .{ 0, 0 };
        for (f.h.window.scene.quads.items) |q| {
            const c = q.background;
            if (@abs(c.r - r) > 0.01 or @abs(c.g - g) > 0.01 or @abs(c.b - b) > 0.01) continue;
            n += 1;
            at = .{ q.bounds.x, q.bounds.y };
        }
        return .{ .n = n, .at = at };
    }
};

test "a card dragged to another column drops there with its value, and is not clicked" {
    var f: Fixture = try .init(.{});
    defer f.deinit();
    try f.h.hold(10, 50);
    // A hand that shakes is not a drag.
    try f.h.move(12, 51);
    try testing.expect(!f.h.window.input.dragging.active);
    try f.h.move(150, 120);
    try testing.expect(f.h.window.input.dragging.active);
    try f.h.release(150, 120);
    const b = f.state();
    try testing.expectEqual([3]u8{ 0, 1, 1 }, b.column_of);
    try testing.expectEqual([2]f32{ 50, 120 }, b.dropped_at);
    try testing.expectEqual(true, b.ended);
    try testing.expectEqual(@as(u32, 0), b.clicks);
    try testing.expect(b.over > 0 and b.left > 0);
    // What it was pressed on takes clicks as before.
    try f.h.click(10, 10);
    try testing.expectEqual(@as(u32, 1), b.clicks);
}

test "a drag let go outside, canceled by Escape or by the window losing focus drops nowhere" {
    var f: Fixture = try .init(.{});
    defer f.deinit();
    const b = f.state();
    try f.h.hold(10, 50);
    try f.h.move(250, 50);
    try f.h.release(250, 50);
    try testing.expectEqual(false, b.ended);

    for (0..2) |i| {
        b.ended = null;
        try f.h.hold(10, 50);
        try f.h.move(150, 50);
        if (i == 0) try f.h.press("escape") else {
            _ = try f.h.window.handle(.{ .focus_lost = 0 }, f.h.now_ms);
            try f.h.settle();
        }
        try testing.expectEqual(false, b.ended);
        try testing.expect(!f.h.window.input.dragging.active);
        try f.h.release(150, 50);
    }
    try testing.expectEqual([3]u8{ 0, 0, 1 }, b.column_of);
    try testing.expectEqual(@as(u32, 0), b.clicks);
}

test "boxes that take a drag, the one under it and the one it came from are styled so" {
    var f: Fixture = try .init(.{});
    defer f.deinit();
    const level = struct {
        fn of(hex: f32) f32 {
            return hex / 255.0;
        }
    }.of;
    try testing.expectEqual(@as(u32, 2), f.painted(level(0x11), level(0x11), level(0x11)).n);
    try f.h.hold(10, 50);
    try f.h.move(150, 120);
    try testing.expectEqual(@as(u32, 0), f.painted(level(0x11), level(0x11), level(0x11)).n);
    try testing.expectEqual([2]f32{ 0, 0 }, f.painted(level(0x22), level(0x22), level(0x22)).at);
    try testing.expectEqual([2]f32{ 100, 0 }, f.painted(level(0x33), level(0x33), level(0x33)).at);
    // In its place it is green; the copy at the pointer keeps its own red, painted last.
    try testing.expectEqual([2]f32{ 0, 40 }, f.painted(0, 1, 0).at);
    try testing.expectEqual(@as(u32, 3), f.painted(1, 0, 0).n);
    const q = f.h.window.scene.quads.items[f.h.window.scene.quads.items.len - 1];
    const t = f.h.window.input.dragging.ghost(1).?.transform;
    try testing.expectEqual([2]f32{ 140, 110 }, t.apply(q.bounds.x, q.bounds.y));
    // The copy is not there to the pointer.
    try testing.expectEqual(f.h.window.frame.hits.items.len, 1 + 2 + 3 * 2);
    try f.h.release(150, 120);
    try testing.expectEqual(@as(u32, 2), f.painted(level(0x11), level(0x11), level(0x11)).n);
    try testing.expectEqual(@as(u32, 3), f.painted(1, 0, 0).n);
}

test "a box may refuse what it could take" {
    var f: Fixture = try .init(.{ .full = true });
    defer f.deinit();
    try f.h.hold(10, 50);
    try f.h.move(150, 120);
    try testing.expectEqual(@import("core").event.Cursor.not_allowed, (try f.h.window.handle(.{ .mouse_moved = .{ .window = 0, .x = 151, .y = 120, .mods = .{} } }, 0)).cursor);
    try f.h.release(150, 120);
    try testing.expectEqual([3]u8{ 0, 0, 1 }, f.state().column_of);
    try testing.expectEqual(false, f.state().ended);
}

test "a preview of one's own goes with the pointer and does not get in its way" {
    var f: Fixture = try .init(.{ .preview = true });
    defer f.deinit();
    try testing.expect(!try f.dump("#1"));
    try f.h.hold(10, 50);
    try f.h.move(150, 120);
    try testing.expect(try f.dump("text \"#1\" 150 128"));
    try f.h.move(160, 130);
    try testing.expect(try f.dump("text \"#1\" 160 138"));
    try testing.expectEqual(@as(u32, 2), f.painted(1, 0, 0).n);
    try f.h.release(160, 130);
    try testing.expect(!try f.dump("#1"));
    try testing.expectEqual([3]u8{ 0, 1, 1 }, f.state().column_of);
}

const Folder = struct {
    into: ?u32 = null,

    fn take(self: *Folder, drop: *const Drop(Card), folder: u32) void {
        self.into = folder * 10 + drop.item.id;
    }
    pub fn render(self: *Folder, cx: *App.RenderCx) *element.Element {
        // 0 holds 1; both can be dragged and take the other.
        return ui.div(cx, .{ .key = .of(0), .style = .{ .width = .px(100), .height = .px(100) }, .drag = .of(cx, Card{ .id = 0 }), .drops = &.{.on(cx, self, take, .{0})} })
            .child(ui.div(cx, .{ .key = .of(1), .style = .{ .width = .px(100), .height = .px(50) }, .drag = .of(cx, Card{ .id = 1 }), .drops = &.{.on(cx, self, take, .{1})} }));
    }
};

test "the innermost box takes a drop, and none takes itself or what it is in" {
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Folder, .{});
    var h: Headless = .init(app, v, .{ 200, 200 });
    defer h.deinit();
    try h.settle();
    // The inner one, within itself: the outer takes it.
    try h.hold(10, 10);
    try h.move(40, 40);
    try h.release(40, 40);
    try testing.expectEqual(@as(?u32, 1), v.get(app).?.into);
    v.get(app).?.into = null;
    // The outer one, over the inner one in it.
    try h.hold(10, 80);
    try h.move(40, 20);
    try h.release(40, 20);
    try testing.expectEqual(null, v.get(app).?.into);
}

const Long = struct {
    dropped: ?f32 = null,

    fn take(self: *Long, drop: *const Drop(Card)) void {
        self.dropped = drop.local[1];
    }
    pub fn render(self: *Long, cx: *App.RenderCx) *element.Element {
        const list = ui.div(cx, .{ .style = .{ .height = .px(1000) }, .drops = &.{.on(cx, self, take, .{})} })
            .child(ui.div(cx, .{ .style = .{ .height = .px(30) }, .drag = .of(cx, Card{ .id = 0 }) }));
        return ui.div(cx, .{ .style = .{ .width = .px(100), .height = .px(200), .overflow_y = .auto } }).child(list);
    }
};

test "a drag held near the edge of a box that scrolls scrolls it, but not at once where it began" {
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Long, .{});
    var h: Headless = .init(app, v, .{ 100, 300 });
    defer h.deinit();
    try h.settle();
    try h.hold(10, 10);
    try h.move(10, 100);
    try testing.expectEqual(null, h.window.input.dragging.deadline());
    try h.move(10, 195);
    for (0..200) |_| try h.advance(16);
    // As far as it goes: 1000 tall in 200.
    try h.release(10, 195);
    try testing.expectEqual(@as(?f32, 995), v.get(app).?.dropped);
}

const Inbox = struct {
    names: std.ArrayList(u8) = .empty,
    note: text.Field = .{},

    pub fn deinit(self: *Inbox, app: *App) void {
        self.names.deinit(app.gpa);
        self.note.deinit(app.gpa);
    }
    fn add(self: *Inbox, cx: *App.EventCx, drop: *const Drop(Files)) void {
        for (drop.item.paths) |p| self.names.print(cx.app.gpa, "{s};", .{p}) catch return;
    }
    pub fn render(self: *Inbox, cx: *App.RenderCx) *element.Element {
        return ui.div(cx, .{}).children(.{
            ui.div(cx, .{ .style = .{ .width = .px(100), .height = .px(50), .drag_over = &.{ .height = .px(60) } }, .drops = &.{.on(cx, self, add, .{})} }),
            ui.input(cx, .{ .style = .{ .width = .px(100), .height = .px(30) } }, &self.note),
        });
    }
};

test "files dropped from another app come together, and an input takes text" {
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Inbox, .{});
    var h: Headless = .init(app, v, .{ 200, 200 });
    defer h.deinit();
    try h.settle();
    const inbox = v.get(app).?;
    const shown = struct {
        fn height(w: *Headless) f32 {
            return w.window.frame.hits.items[1].bounds.h;
        }
    }.height;
    _ = try h.window.handle(.{ .drop_moved = .{ .window = 0, .x = 10, .y = 10, .mods = .{} } }, 0);
    try h.settle();
    try testing.expectEqual(@as(f32, 60), shown(&h));
    _ = try h.window.handle(.{ .drop_left = 0 }, 0);
    try h.settle();
    try testing.expectEqual(@as(f32, 50), shown(&h));
    try h.dropFiles(10, 10, &.{ "/a b.txt", "/c.png" });
    try testing.expectEqualStrings("/a b.txt;/c.png;", inbox.names.items);
    // No box takes files there.
    try h.dropFiles(150, 150, &.{"/d"});
    try testing.expectEqualStrings("/a b.txt;/c.png;", inbox.names.items);
    try h.dropText(10, 60, "dropped");
    try testing.expectEqualStrings("dropped", inbox.note.text());
}

test "a box dragged out of the window goes to other apps, and drops as itself when it comes back" {
    const Shelf = struct {
        taken: ?u32 = null,
        files: u32 = 0,
        ended: ?bool = null,

        fn take(self: *@This(), cx: *App.EventCx, d: *const Drop(Card)) void {
            self.taken = d.item.id;
            cx.notify();
        }
        fn add(self: *@This(), cx: *App.EventCx, d: *const Drop(Files)) void {
            self.files += @intCast(d.item.paths.len);
            cx.notify();
        }
        fn end(self: *@This(), e: *element.dragging.DragEndEvent) void {
            self.ended = e.dropped;
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            const box: style.Style = comptime .{ .height = .px(40) };
            // Of the frame: the drag has its own copy.
            const path = std.fmt.allocPrint(cx.build.arena, "/tmp/{s}", .{"a.txt"}) catch "";
            return ui.div(cx, .{}).children(.{
                ui.div(cx, .{ .key = .of("card"), .cls = &box, .drag = .of(cx, Card{ .id = 7 }), .drag_out = .{ .files = &.{path} }, .on_drag_end = .on(cx, self, end, .{}) }).child("card"),
                ui.div(cx, .{ .key = .of("file"), .cls = &box, .drag_out = .{ .text = "note" }, .on_drag_end = .on(cx, self, end, .{}) }).child("file"),
                ui.div(cx, .{ .key = .of("shelf"), .cls = &box, .drops = &.{ .on(cx, self, take, .{}), .on(cx, self, add, .{}) } }).child("shelf"),
            });
        }
    };
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Shelf, .{});
    var h: Headless = .init(app, v, .{ 300, 200 });
    defer h.deinit();
    try h.settle();
    const s = v.get(app).?;

    try h.hold(10, 10);
    try h.move(60, 100);
    try testing.expectEqual(null, h.draggedOut());
    try h.move(-5, 100);
    try testing.expectEqualStrings("/tmp/a.txt", h.draggedOut().?.files[0]);
    // The system lifts the button itself, and the window may lose focus.
    _ = try h.window.handle(.{ .mouse_up = .{ .window = 0, .x = -5, .y = 100, .button = .left, .clicks = 1, .mods = .{} } }, h.now_ms);
    _ = try h.window.handle(.{ .focus_lost = 0 }, h.now_ms);
    try h.settle();
    try testing.expect(h.draggedOut() != null and s.ended == null);
    try h.dropOutside(true);
    try testing.expectEqual(true, s.ended);
    try testing.expectEqual(null, h.draggedOut());

    // Out, back over the window, out again, and dropped on the shelf: the card, not its file.
    try h.hold(10, 10);
    try h.move(-5, 100);
    const over: @import("core").event.Event = .{ .drop_moved = .{ .window = 0, .x = 20, .y = 100, .mods = .{} } };
    _ = try h.window.handle(over, h.now_ms);
    try h.settle();
    try testing.expect(h.window.input.dragging.target != 0);
    _ = try h.window.handle(.{ .drop_left = 0 }, h.now_ms);
    try h.settle();
    try testing.expect(h.window.input.dragging.target == 0 and h.draggedOut() != null);
    try h.dropFiles(20, 100, &.{"/tmp/a.txt"});
    try testing.expectEqual(@as(?u32, 7), s.taken);
    try testing.expectEqual(@as(u32, 0), s.files);
    // The system says so after; it is over by then.
    s.ended = null;
    try h.dropOutside(true);
    try testing.expectEqual(null, s.ended);

    // One with nothing for this window comes back as other apps would see it.
    try h.hold(10, 50);
    try h.move(400, 50);
    try testing.expectEqualStrings("note", h.draggedOut().?.text);
    try h.dropFiles(20, 100, &.{ "/tmp/b", "/tmp/c" });
    try testing.expectEqual(@as(u32, 2), s.files);

    // Let go over nothing.
    try h.hold(10, 50);
    try h.move(400, 50);
    try h.dropOutside(false);
    try testing.expectEqual(false, s.ended);
    try h.click(10, 10);
    try testing.expect(!h.window.input.dragging.active);
}
