//! A dock in a window: tabs dragged between panes and split off, by pointer and keyboard.

const std = @import("std");
const app_mod = @import("app");
const element = @import("element");
const kit = @import("root.zig");

const App = app_mod.App;
const Headless = app_mod.Headless;
const ui = element.ui;
const testing = std.testing;

const Panel = enum { files, search, editor, terminal, problems };

const Bench = struct {
    dock: kit.Dock(Panel) = .{},
    changes: u32 = 0,

    pub fn deinit(self: *Bench, app: *App) void {
        self.dock.deinit(app);
    }
    fn tab(_: *Bench, p: Panel) kit.DockTab {
        return .{ .text = @tagName(p) };
    }
    fn view(_: *Bench, cx: *App.RenderCx, p: Panel) *element.Element {
        const count = cx.state(Count, .none);
        count.n += 1;
        return ui.text(cx, .{}, ui.fmt(cx, "[{t} {d}]", .{ p, count.n }));
    }
    fn changed(self: *Bench) void {
        self.changes += 1;
    }
    pub fn render(self: *Bench, cx: *App.RenderCx) *element.Element {
        return kit.dock(cx, Panel, .{ .dock = &self.dock, .on_change = .on(cx, self, changed, .{}), .style = .{ .width = .px(801), .height = .px(401) } }, self, .{ .tab = tab, .view = view });
    }
    const Count = struct { n: u32 = 0 };
};

test "a dock keeps the height it is given among what scrolls" {
    const Page = struct {
        bench: Bench = .{},

        pub fn deinit(self: *@This(), app: *App) void {
            self.bench.deinit(app);
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            return kit.scrollView(cx, .{ .style = .{ .height = .px(400) } }, kit.dock(cx, Panel, .{ .dock = &self.bench.dock, .key = .of("dock"), .style = .{ .height = .px(200) } }, &self.bench, .{ .tab = Bench.tab, .view = Bench.view }));
        }
    };
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Page, .{});
    try v.get(app).?.bench.dock.set(app, start);
    var h: Headless = .init(app, v, .{ 600, 400 });
    defer h.deinit();
    try h.settle();
    const shown = try h.dumpAlloc(testing.allocator);
    defer testing.allocator.free(shown);
    try testing.expect(std.mem.find(u8, shown, "600x200") != null);
}

/// The layout in short: tabs by their first letters, the shown one large; `|` beside, `/` over.
fn short(d: *const kit.Dock(Panel), buf: []u8) ![]const u8 {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var w: std.Io.Writer = .fixed(buf);
    try say(&w, try d.layout(arena.allocator()));
    return w.buffered();
}

fn say(w: *std.Io.Writer, l: kit.DockLayout(Panel)) !void {
    switch (l) {
        .pane => |p| for (p.tabs, 0..) |t, i| try w.writeByte(if (i == p.active) std.ascii.toUpper(@tagName(t)[0]) else @tagName(t)[0]),
        .row, .column => |s| {
            try w.writeByte('(');
            try say(w, s.first.*);
            try w.writeByte(if (l == .row) '|' else '/');
            try say(w, s.second.*);
            try w.writeByte(')');
        },
    }
}

fn expectLayout(want: []const u8, d: *const kit.Dock(Panel)) !void {
    var buf: [64]u8 = undefined;
    try testing.expectEqualStrings(want, try short(d, &buf));
}

const start: kit.DockLayout(Panel) = .{ .row = .{
    .share = 0.25,
    .first = &.{ .pane = .{ .tabs = &.{ .files, .search } } },
    .second = &.{ .pane = .{ .tabs = &.{.editor} } },
} };

fn tabAt(h: *Headless, p: Panel) ![2]f32 {
    for (h.window.frame.hits.items) |x| if (x.el.a11y) |a| if (a.role == .tab and std.mem.eql(u8, a.label.?, @tagName(p)))
        return .{ x.bounds.x + 14, x.bounds.y + x.bounds.h / 2 };
    return error.NoTab;
}

fn drag(h: *Headless, p: Panel, to: [2]f32) !void {
    const from = try tabAt(h, p);
    try h.hold(from[0], from[1]);
    try h.move((from[0] + to[0]) / 2, (from[1] + to[1]) / 2);
    try h.move(to[0], to[1]);
    try h.release(to[0], to[1]);
}

test "tabs are dragged between panes, along a row and to the sides" {
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Bench, .{});
    const d = &v.get(app).?.dock;
    try d.set(app, start);
    var h: Headless = .init(app, v, .{ 820, 420 });
    defer h.deinit();
    try h.settle();
    try expectLayout("(Fs|E)", d);
    try h.click((try tabAt(&h, .search))[0], (try tabAt(&h, .search))[1]);
    try expectLayout("(fS|E)", d);
    try testing.expectEqual(@as(?Panel, .search), d.active());

    // Over the middle of a pane it joins its tabs, and what it keeps goes with it.
    try drag(&h, .search, .{ 500, 200 });
    try expectLayout("(F|eS)", d);
    const out = try h.dumpAlloc(testing.allocator);
    defer testing.allocator.free(out);
    try testing.expect(std.mem.find(u8, out, "[search ") != null and std.mem.find(u8, out, "[search 1]") == null);
    // Before another, in the row.
    const editor = try tabAt(&h, .editor);
    try drag(&h, .search, .{ editor[0] - 8, editor[1] });
    try expectLayout("(F|Se)", d);
    // To the bottom, it splits; a lone tab dropped on itself stays.
    try drag(&h, .editor, .{ 500, 390 });
    try expectLayout("(F|(S/E))", d);
    try drag(&h, .editor, .{ 500, 390 });
    try expectLayout("(F|(S/E))", d);
    // The last tab leaving a pane gives its room to the one beside.
    try drag(&h, .files, .{ 500, 100 });
    try expectLayout("(sF/E)", d);
    try testing.expect(d.drop == null);
    try testing.expect(v.get(app).?.changes >= 5);
}

test "a dock by keyboard: tabs move, split, go to the next pane and close" {
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Bench, .{});
    const d = &v.get(app).?.dock;
    try d.set(app, start);
    try d.openBeside(app, .terminal, .editor, .bottom);
    try d.open(app, .problems);
    var h: Headless = .init(app, v, .{ 820, 420 });
    defer h.deinit();
    try h.settle();
    try expectLayout("(Fs|(E/tP))", d);

    const at = try tabAt(&h, .files);
    try h.click(at[0], at[1]);
    try h.press("alt-right");
    try expectLayout("(sF|(E/tP))", d);
    try h.press("alt-left alt-left");
    try expectLayout("(Fs|(E/tP))", d);
    try h.press("alt-shift-right");
    try expectLayout("(S|(eF/tP))", d);
    // Focus went with it.
    try h.press("alt-shift-down");
    try expectLayout("(S|(E/tpF))", d);
    try h.press("alt-shift-right");
    try expectLayout("(S|(E/(tP|F)))", d);
    try h.press("delete");
    try expectLayout("(S|(E/tP))", d);
    d.close(app, .search);
    try expectLayout("(E/tP)", d);
    for ([_]Panel{ .editor, .terminal, .problems }) |p| d.close(app, p);
    try expectLayout("", d);
    v.notify(app);
    try h.settle();
    try d.open(app, .search);
    try expectLayout("S", d);
}

test "a dock's layout is written as JSON and read back" {
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    var d: kit.Dock(Panel) = .{};
    defer d.deinit(app);
    try d.set(app, start);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const text = try std.json.Stringify.valueAlloc(arena.allocator(), try d.layout(arena.allocator()), .{});
    d.close(app, .editor);
    try expectLayout("Fs", &d);
    try d.set(app, try std.json.parseFromSliceLeaky(kit.DockLayout(Panel), arena.allocator(), text, .{}));
    try expectLayout("(Fs|E)", &d);
}
