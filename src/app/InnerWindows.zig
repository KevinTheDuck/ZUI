//! The windows an app opens where the system has one for it, as a page has its canvas: they are
//! drawn in that one, over its view. Each has a title bar to move it by, unless it draws its own.

const std = @import("std");
const core = @import("core");
const reactive = @import("reactive");
const scene = @import("scene");
const style = @import("style");
const element = @import("element");
const input = @import("input");
const App = @import("App.zig");
const Window = @import("Window.zig");
const run = @import("run.zig");

const InnerWindows = @This();
const ui = element.ui;
const Element = element.Element;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;

app: *App,
outer: *Window,
/// The front one last.
items: std.ArrayList(*Inner) = .empty,
opened: u32 = 0,

const bar_height = 34;
/// How much of a window moved past an edge stays in.
const kept = 80;

pub const Inner = struct {
    in: *InnerWindows,
    root: core.Id,
    opts: run.Options,
    title: []const u8,
    at: [2]f32,
    /// Of the whole box, title bar and borders included.
    size: [2]f32,
    /// The room of its view.
    inside: reactive.Signal([2]f32),
    maximized: reactive.Signal(bool),
    hidden: bool = false,
    /// It goes before the next frame.
    closed: bool = false,
    /// What had the focus before it opened.
    restore: Element.Key,
    pull: ?Pull = null,

    /// It is moved, or by its `edges` resized: -1 for the left or top one, 1 for the other.
    const Pull = struct { edges: ?[2]i2, from: [2]f32, at: [2]f32, size: [2]f32 };

    fn key(self: *const Inner) Element.Key {
        return Element.Key.of("window").with(@backingInt(self.root));
    }

    pub fn act(self: *Inner, action: input.Input.WindowAction) void {
        switch (action) {
            .close => self.closed = self.closed or run.allowClose(self.in.app, self.in.outer, self.opts),
            .toggle_maximize => self.maximized.set(self.in.app, !self.maximized.peek()),
            .minimize => {},
        }
        self.in.changed();
    }

    pub fn setTitle(self: *Inner, title: []const u8) error{OutOfMemory}!void {
        const own = try self.in.app.gpa.dupe(u8, title);
        self.in.app.gpa.free(self.title);
        self.title = own;
        self.in.changed();
    }

    pub fn resize(self: *Inner, to: [2]u32) void {
        self.size = outside(self.opts, to);
        self.in.changed();
    }

    pub fn move(self: *Inner, to: [2]i32) void {
        self.at = .{ @floatFromInt(to[0]), @floatFromInt(to[1]) };
        self.in.changed();
    }

    pub fn show(self: *Inner, on: bool) void {
        self.hidden = !on;
        if (on) self.raise();
        self.in.changed();
    }

    fn raise(self: *Inner) void {
        const all = self.in.items.items;
        const i = std.mem.indexOfScalar(*Inner, all, self) orelse return;
        if (i + 1 == all.len) return;
        std.mem.rotate(*Inner, all[i..], 1);
        self.in.changed();
    }

    /// Where it shows in a window of `room`: all of its bar's height in, and some of its width.
    fn bounds(self: *const Inner, room: [2]f32) scene.Bounds {
        if (self.maximized.peek()) return .{ .x = 0, .y = 0, .w = room[0], .h = room[1] };
        const w = @min(self.size[0], room[0]);
        const h = @min(self.size[1], room[1]);
        return .{
            .x = std.math.clamp(self.at[0], @min(0, kept - w), @max(0, room[0] - kept)),
            .y = std.math.clamp(self.at[1], 0, @max(0, room[1] - bar_height)),
            .w = w,
            .h = h,
        };
    }

    fn pulled(self: *Inner, e: *element.MouseEvent, edges: ?[2]i2) void {
        e.stop();
        e.keepSelection();
        const b = self.bounds(self.in.outer.size);
        self.pull = .{ .edges = edges, .from = .{ e.x, e.y }, .at = .{ b.x, b.y }, .size = .{ b.w, b.h } };
    }

    fn pressed(self: *Inner, e: *element.MouseEvent) void {
        self.pull = null;
        if (e.button != .left or self.maximized.peek()) return;
        if (self.in.outer.frame.windowRegion(e.x, e.y) == .drag) self.pulled(e, null);
    }

    fn moved(self: *Inner, e: *element.MouseEvent) void {
        const p = self.pull orelse return;
        if (e.held != .left) {
            self.pull = null;
            return;
        }
        const d: [2]f32 = .{ e.x - p.from[0], e.y - p.from[1] };
        if (p.edges) |edges| {
            const least = if (self.opts.min_size) |s| outside(self.opts, s) else [2]f32{ 160, 2 * bar_height };
            const most = if (self.opts.max_size) |s| outside(self.opts, s) else self.in.outer.size;
            for (0..2) |i| if (edges[i] != 0) {
                const by = d[i] * @as(f32, @floatFromInt(edges[i]));
                self.size[i] = std.math.clamp(p.size[i] + by, least[i], @max(least[i], most[i]));
                self.at[i] = if (edges[i] < 0) p.at[i] + p.size[i] - self.size[i] else p.at[i];
            };
        } else {
            self.at = .{ p.at[0] + d[0], p.at[1] + d[1] };
            const b = self.bounds(self.in.outer.size);
            self.at = .{ b.x, b.y };
        }
        self.in.changed();
    }

    fn doubled(self: *Inner, e: *element.MouseEvent) void {
        if (self.in.outer.frame.windowRegion(e.x, e.y) == .drag) self.act(.toggle_maximize);
    }

    fn close(self: *Inner) void {
        self.act(.close);
    }

    fn toggle(self: *Inner) void {
        self.act(.toggle_maximize);
    }

    fn laidOut(self: *Inner, e: *element.ResizeEvent) void {
        self.inside.set(self.in.app, e.size);
    }

    fn destroy(self: *Inner) void {
        const app = self.in.app;
        self.inside.deinit(&app.graph);
        self.maximized.deinit(&app.graph);
        app.gpa.free(self.title);
        app.gpa.destroy(self);
    }
};

/// The box for a view of `size`.
fn outside(opts: run.Options, size: [2]u32) [2]f32 {
    const bar: f32 = if (opts.decorated) bar_height else 0;
    return .{ @as(f32, @floatFromInt(size[0])) + 2, @as(f32, @floatFromInt(size[1])) + 2 + bar };
}

/// Opens the window `o` asks for, and takes its title.
pub fn open(self: *InnerWindows, o: App.Opening) error{OutOfMemory}!void {
    const gpa = self.app.gpa;
    const title = try gpa.dupe(u8, o.title);
    errdefer gpa.free(title);
    const w = try gpa.create(Inner);
    errdefer gpa.destroy(w);
    const size = outside(o.opts, o.opts.size);
    const room = self.outer.size;
    // Each a little beside the last, as systems place them.
    const beside: f32 = @floatFromInt(24 * (self.opened % 6));
    w.* = .{
        .in = self,
        .root = o.root,
        .opts = o.opts,
        .title = title,
        .size = size,
        .at = switch (o.opts.position) {
            .auto => .{ @max(0, (room[0] - size[0]) / 2) + beside, @max(0, (room[1] - size[1]) / 2) + beside },
            .center => .{ (room[0] - size[0]) / 2, (room[1] - size[1]) / 2 },
            .at => |p| .{ @floatFromInt(p[0]), @floatFromInt(p[1]) },
        },
        .inside = .init(.{ @floatFromInt(o.opts.size[0]), @floatFromInt(o.opts.size[1]) }),
        .maximized = .init(o.opts.state != .normal),
        .restore = self.outer.input.focused,
    };
    try self.items.append(gpa, w);
    self.opened += 1;
    self.outer.input.focus(w.key());
    self.changed();
}

/// Lets go of those that closed.
pub fn sweep(self: *InnerWindows) void {
    var i: usize = 0;
    while (i < self.items.items.len) {
        const w = self.items.items[i];
        if (!w.closed) {
            i += 1;
            continue;
        }
        _ = self.items.orderedRemove(i);
        if (i == self.items.items.len) self.outer.input.refocus(w.restore);
        self.end(w);
    }
}

fn end(self: *InnerWindows, w: *Inner) void {
    run.finishClose(self.app, w.root, w.opts, true);
    w.destroy();
}

/// Whether each lets the app quit.
pub fn allowQuit(self: *const InnerWindows) bool {
    for (self.items.items) |w| if (!run.allowClose(self.app, self.outer, w.opts)) return false;
    return true;
}

/// The one whose view is `root`.
pub fn of(self: *const InnerWindows, root: core.Id) ?*Inner {
    for (self.items.items) |w| if (w.root == root) return w;
    return null;
}

/// The one at a point of the last frame.
pub fn at(self: *const InnerWindows, x: f32, y: f32) ?*Inner {
    const hits = self.outer.frame.hits.items;
    var i = self.outer.frame.hitTest(x, y) orelse return null;
    while (i != element.Frame.no_parent) : (i = hits[i].parent) {
        for (self.items.items) |w| if (hits[i].el.focus == w.key()) return w;
    }
    return null;
}

fn changed(self: *InnerWindows) void {
    if (self.outer.inner) |v| v.notify(self.app);
}

pub fn deinit(self: *InnerWindows, app: *App) void {
    while (self.items.pop()) |w| self.end(w);
    self.items.deinit(app.gpa);
}

pub fn render(self: *InnerWindows, cx: *RenderCx) *Element {
    const room = cx.windowSize();
    const all = ui.div(cx, .{ .style = .{ .position = .absolute, .width = .px(0), .height = .px(0) } });
    for (self.items.items) |w| if (!w.hidden) all.add(box(cx, w, room));
    return all;
}

fn box(cx: *RenderCx, w: *Inner, room: [2]f32) *Element {
    const most = w.maximized.get(cx);
    const b = w.bounds(room);
    const win = ui.div(cx, .{
        .key = w.key(),
        .focus = w.key(),
        .overlay = .{ .anchor = .window },
        .a11y = .{ .role = .dialog, .label = w.title },
        .class = if (most) &.{&look.window} else &.{ &look.window, &look.floating },
        .style = .{ .inset = .{ .left = .px(b.x), .top = .px(b.y) }, .width = .px(b.w), .height = .px(b.h) },
        .on_mouse_down_capture = .on0(cx, w, Inner.raise),
        .on_mouse_down = .on(cx, w, Inner.pressed, .{}),
        .on_mouse_move = .on(cx, w, Inner.moved, .{}),
        .on_double_click = .on(cx, w, Inner.doubled, .{}),
    });
    const body = ui.div(cx, .{ .class = if (most) &.{&look.body} else &.{ &look.body, &look.rounded } });
    if (w.opts.decorated) body.add(ui.div(cx, .{ .class = &.{&look.bar}, .window_region = .drag }).children(.{
        ui.text(cx, .{ .class = &.{&look.title} }, w.title),
        button(cx, if (most) "Restore" else "Maximize", if (most) &icons.restore else &icons.maximize, .on0(cx, w, Inner.toggle)),
        button(cx, "Close", &icons.close, .on0(cx, w, Inner.close)),
    }));
    body.add(ui.div(cx, .{
        .class = &.{&look.content},
        .style = if (w.opts.background) |c| .{ .background = .color(.of(c)) } else null,
        .on_resize = .on(cx, w, Inner.laidOut, .{}),
    }).child(ui.viewElement(cx, .none, @backingInt(w.root))));
    win.add(body);
    if (!most) for (grips) |edges| win.add(grip(cx, w, edges));
    return win;
}

fn button(cx: *RenderCx, label: []const u8, icon: *const scene.Icon, on_click: element.Handler(element.MouseEvent)) *Element {
    return ui.div(cx, .{ .key = .of(label), .class = &.{&look.button}, .a11y = .{ .role = .button, .label = label }, .on_click = on_click })
        .child(ui.icon(cx, .{}, icon, .px(14)));
}

const grips = [_][2]i2{ .{ 0, -1 }, .{ 0, 1 }, .{ -1, 0 }, .{ 1, 0 }, .{ -1, -1 }, .{ 1, -1 }, .{ -1, 1 }, .{ 1, 1 } };

const Grip = struct {
    w: *Inner,
    edges: [2]i2,

    fn pressed(self: *Grip, e: *element.MouseEvent) void {
        if (e.button == .left) self.w.pulled(e, self.edges);
    }
};

/// What an edge or a corner is resized by, half of it outside.
fn grip(cx: *RenderCx, w: *Inner, edges: [2]i2) *Element {
    const g = cx.build.arena.create(Grip) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
    g.* = .{ .w = w, .edges = edges };
    const thick: style.Len = .px(w.opts.resize_border);
    var s: style.Style = .{ .position = .absolute, .touch_action = .none, .cursor = if (edges[0] == 0) .row_resize else if (edges[1] == 0) .col_resize else if (edges[0] == edges[1]) .nwse_resize else .nesw_resize };
    const out: style.Len = .px(-w.opts.resize_border / 2);
    if (edges[0] <= 0) s.inset.left = out;
    if (edges[0] >= 0) s.inset.right = out;
    if (edges[1] <= 0) s.inset.top = out;
    if (edges[1] >= 0) s.inset.bottom = out;
    if (edges[0] != 0) s.width = thick;
    if (edges[1] != 0) s.height = thick;
    return ui.div(cx, .{ .key = Element.Key.of("grip").with(@as(u4, @bitCast(edges))), .style = s, .on_mouse_down = .on(cx, g, Grip.pressed, .{}) });
}

const look = struct {
    const window: style.Style = .{ .display = .flex, .flex_direction = .column, .background = .background, .color = .text };
    const body: style.Style = .{ .display = .flex, .flex_direction = .column, .flex_grow = 1, .min_height = .px(0), .overflow = .hidden };
    const rounded: style.Style = .{ .radius = .px(7) };
    const floating: style.Style = .{ .border = .all(.px(1), .border), .radius = .px(8), .shadow = .{ .list = &.{.{ .y = .px(12), .blur = .px(32), .color = .hex("#00000040") }} } };
    const bar: style.Style = .{ .display = .flex, .align_items = .center, .flex_shrink = 0, .height = .px(bar_height), .gap = .px(2), .padding = .{ .left = .px(12), .right = .px(4) }, .background = .surface, .border = .{ .width = .{ .bottom = .px(1) }, .color = .all(.border) }, .font_size = .px(13), .touch_action = .none };
    const title: style.Style = .{ .flex_grow = 1, .flex_basis = .px(0), .min_width = .px(0), .overflow = .hidden, .white_space = .nowrap, .text_overflow = .ellipsis };
    const button: style.Style = .{ .display = .flex, .align_items = .center, .justify_content = .center, .width = .px(28), .height = .px(26), .radius = .px(5), .color = .muted, .hover = &.{ .background = .border, .color = .text } };
    /// Its view fills it, and is scrolled when larger, as in a window of the system's.
    const content: style.Style = .{ .display = .grid, .grid_template_columns = &.{.{ .minmax = .{ .min = .{ .len = .px(0) }, .max = .{ .fr = 1 } } }}, .grid_template_rows = &.{.{ .fr = 1 }}, .flex_grow = 1, .flex_basis = .px(0), .min_height = .px(0), .overflow = .auto };
};

const icons = struct {
    const close: scene.Icon = .{ .parts = &.{.{ .d = "M6 6l12 12M18 6L6 18", .stroke = 1.7 }} };
    const maximize: scene.Icon = .{ .parts = &.{.{ .d = "M6 6h12v12h-12z", .stroke = 1.7 }} };
    const restore: scene.Icon = .{ .parts = &.{.{ .d = "M5 9h10v10h-10zM9 9V5h10v10h-4", .stroke = 1.7 }} };
};

const testing = std.testing;
const Headless = @import("Headless.zig");

const Note = struct {
    size: [2]f32 = .{ 0, 0 },
    text: @import("text").Field = .{},
    closed: *u32,

    pub fn deinit(self: *Note, app: *App) void {
        self.text.deinit(app.gpa);
        self.closed.* += 1;
    }

    fn rename(_: *Note, cx: *EventCx) !void {
        try cx.setWindowTitle("Renamed");
    }

    fn done(_: *Note, cx: *EventCx) void {
        cx.closeWindow();
    }

    pub fn render(self: *Note, cx: *RenderCx) *Element {
        self.size = cx.windowSize();
        return ui.div(cx, .{ .style = .{ .height = .pct(100), .display = .flex, .flex_direction = .column } }).children(.{
            ui.div(cx, .{ .window_region = .drag, .style = .{ .height = .px(20) } }),
            ui.input(cx, .{ .a11y = .{ .label = "Text" }, .style = .{ .height = .px(20) } }, &self.text),
            ui.div(cx, .{ .a11y = .{ .role = .button, .label = "Rename" }, .on_click = .on0(cx, self, rename), .style = .{ .height = .px(20) } }),
            ui.div(cx, .{ .a11y = .{ .role = .button, .label = "Done" }, .on_click = .on0(cx, self, done), .style = .{ .height = .px(20) } }),
        });
    }
};

const Desk = struct {
    closed: u32 = 0,
    clicks: u32 = 0,

    fn click(self: *Desk) void {
        self.clicks += 1;
    }

    pub fn render(self: *Desk, cx: *RenderCx) *Element {
        return ui.div(cx, .{ .style = .{ .height = .pct(100) } })
            .child(ui.div(cx, .{ .a11y = .{ .role = .button, .label = "Count" }, .on_click = .on0(cx, self, click), .style = .{ .height = .pct(100) } }));
    }
};

const Fixture = struct {
    app: *App,
    desk: *Desk,
    h: Headless,

    fn init(f: *Fixture) !void {
        const app = try App.create(testing.allocator, .{ .default_font = .{ .bytes = .{ .name = "Outfit", .data = @import("bundled_fonts").outfit } } });
        errdefer app.destroy();
        const v = try app.view(Desk, .{});
        f.* = .{ .app = app, .desk = v.get(app).?, .h = .init(app, v, .{ 600, 400 }) };
        try f.h.settle();
    }

    fn deinit(f: *Fixture) void {
        f.h.deinit();
        f.app.destroy();
    }

    fn open(f: *Fixture, opts: run.Options) !*Inner {
        _ = try f.app.openWindow(Note, .{ .closed = &f.desk.closed }, opts);
        const o = f.app.opening.pop().?;
        defer f.app.gpa.free(o.title);
        try f.h.window.openInner(o);
        try f.h.settle();
        return f.h.window.innerWindows().?.items.getLast();
    }

    fn note(f: *Fixture, w: *Inner) *Note {
        const v: App.View(Note) = .{ .id = w.root };
        return v.get(f.app).?;
    }
};

test "a window in a window is moved, resized and maximized, and what is behind it is covered" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const w = try f.open(.{ .title = "Note", .size = .{ 200, 100 }, .position = .{ .at = .{ 100, 50 } } });
    try testing.expectEqual([2]f32{ 200, 100 }, f.note(w).size);
    try f.h.click(200, 180);
    try testing.expectEqual(0, f.desk.clicks);
    try f.h.click(50, 50);
    try testing.expectEqual(1, f.desk.clicks);

    try f.h.pointer(150, 65, 1, .{}, .{ 170, 95 });
    try testing.expectEqual([2]f32{ 120, 80 }, w.at);
    // The corner at the bottom right.
    try f.h.pointer(120 + w.size[0] - 2, 80 + w.size[1] - 2, 1, .{}, .{ 120 + w.size[0] + 28, 80 + w.size[1] + 8 });
    try testing.expectEqual([2]f32{ 230, 110 }, f.note(w).size);
    // The left edge moves with the pointer, not the right one; and it stops at the least size.
    try f.h.pointer(121, 130, 1, .{}, .{ 101, 130 });
    try testing.expectEqual([2]f32{ 250, 110 }, f.note(w).size);
    try testing.expectEqual([2]f32{ 100, 80 }, w.at);
    try f.h.pointer(101, 130, 1, .{}, .{ 500, 130 });
    try testing.expectEqual(160, w.size[0]);
    // Its bar stays in reach.
    try f.h.pointer(w.at[0] + 20, w.at[1] + 15, 1, .{}, .{ -400, -300 });
    try testing.expectEqual([2]f32{ kept - 160, 0 }, w.at);

    try f.h.clickOn(.button, "Maximize");
    try testing.expectEqual([2]f32{ 600, 400 - bar_height }, f.note(w).size);
    try f.h.clickOn(.button, "Restore");
    try testing.expectEqual([2]f32{ 158, 110 }, f.note(w).size);
}

test "handlers in a window in a window act on that one, and the focus returns when it closes" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    try f.h.press("tab");
    const before = f.h.window.input.focused;
    try testing.expect(before != .none);
    const first = try f.open(.{ .title = "First", .size = .{ 200, 100 }, .position = .{ .at = .{ 10, 10 } } });
    try testing.expect(f.h.window.input.focused == first.key());
    try f.h.clickOn(.text_input, "Text");
    try f.h.textInput("hello");
    try testing.expectEqualStrings("hello", f.note(first).text.text());
    const second = try f.open(.{ .title = "Second", .size = .{ 200, 100 }, .position = .{ .at = .{ 60, 60 } } });
    try testing.expect(f.h.window.innerWindows().?.items.getLast() == second);
    // A press brings it to the front.
    try f.h.click(40, 25);
    try testing.expect(f.h.window.innerWindows().?.items.getLast() == first);

    // Of the one behind, which comes first.
    try f.h.clickOn(.button, "Rename");
    try testing.expectEqualStrings("Renamed", second.title);
    try testing.expectEqualStrings("First", first.title);
    try testing.expectEqual(null, f.h.window.pending.title);
    try f.h.clickOn(.button, "Done");
    try testing.expectEqual(1, f.desk.closed);
    try testing.expectEqual(null, f.h.window.pending.window_action);
    try f.h.clickOn(.button, "Close");
    try testing.expectEqual(2, f.desk.closed);
    try testing.expectEqual(0, f.h.window.innerWindows().?.items.items.len);
    try f.h.clickOn(.button, "Count");
    try testing.expectEqual(1, f.desk.clicks);
}

test "one without a title bar is moved by its own, and can refuse to close" {
    var f: Fixture = undefined;
    try f.init();
    defer f.deinit();
    const S = struct {
        fn no(_: *App, _: *const Window) bool {
            return false;
        }
    };
    const w = try f.open(.{ .size = .{ 200, 100 }, .decorated = false, .position = .{ .at = .{ 100, 50 } }, .on_close_requested = S.no });
    try testing.expectEqual([2]f32{ 200, 100 }, f.note(w).size);
    try f.h.pointer(150, 62, 1, .{}, .{ 160, 72 });
    try testing.expectEqual([2]f32{ 110, 60 }, w.at);
    try f.h.clickOn(.button, "Done");
    try testing.expectEqual(0, f.desk.closed);
    try testing.expect(!f.h.window.innerWindows().?.allowQuit());
}
