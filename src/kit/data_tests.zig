//! Tables and trees in windows: by pointer and by keyboard.

const std = @import("std");
const app_mod = @import("app");
const element = @import("element");
const kit = @import("root.zig");

const App = app_mod.App;
const Headless = app_mod.Headless;
const ui = element.ui;
const testing = std.testing;

/// Finds the first line of the dump with `what` in it, and the middle of its box.
fn find(h: *Headless, what: []const u8) ![2]f32 {
    const d = try h.dumpAlloc(testing.allocator);
    defer testing.allocator.free(d);
    var lines = std.mem.splitScalar(u8, d, '\n');
    while (lines.next()) |line| {
        if (std.mem.find(u8, line, what) == null) continue;
        var parts = std.mem.splitBackwardsScalar(u8, line, ' ');
        const size = parts.next() orelse continue;
        const y = std.fmt.parseFloat(f32, parts.next() orelse continue) catch continue;
        const x = std.fmt.parseFloat(f32, parts.next() orelse continue) catch continue;
        const by = std.mem.findScalar(u8, size, 'x') orelse continue;
        const w = std.fmt.parseFloat(f32, size[0..by]) catch continue;
        const t = std.fmt.parseFloat(f32, size[by + 1 ..]) catch continue;
        return .{ x + w / 2, y + t / 2 };
    }
    std.debug.print("no {s} in:\n{s}\n", .{ what, d });
    return error.NotFound;
}

const Files = struct {
    /// The rows' ids in the order they show.
    rows: [50]u64 = undefined,
    table: kit.Table = .{},
    picked: kit.Selection = .{},
    sorted: ?kit.Sort = null,
    opened: ?usize = null,

    const columns = [_]kit.Column{
        .{ .text = "Name", .width = .px(120), .grow = 1 },
        .{ .text = "Size", .width = .px(80), .alignment = .end },
        .{ .text = "Kind", .width = .px(60), .sorts = false },
    };

    fn init() Files {
        var f: Files = .{};
        for (&f.rows, 0..) |*r, i| r.* = i + 100;
        return f;
    }
    pub fn deinit(self: *Files, app: *App) void {
        self.table.deinit(app);
        self.picked.deinit(app);
    }
    fn idOf(self: *Files, i: usize) u64 {
        return self.rows[i];
    }
    fn sort(self: *Files, cx: *App.EventCx, by: *kit.Sort) void {
        self.sorted = by.*;
        if (by.descending) std.mem.sort(u64, &self.rows, {}, std.sort.desc(u64)) else std.mem.sort(u64, &self.rows, {}, std.sort.asc(u64));
        cx.notify();
    }
    fn open(self: *Files, e: *kit.ListEvent) void {
        self.opened = e.index;
    }
    fn cell(self: *Files, cx: *App.RenderCx, c: kit.Cell) *element.Element {
        return ui.text(cx, .{}, ui.fmt(cx, "{d}.{d}", .{ self.rows[c.row], c.column }));
    }
    pub fn render(self: *Files, cx: *App.RenderCx) *element.Element {
        return ui.div(cx, .{}).child(kit.table(cx, .{
            .table = &self.table,
            .columns = &columns,
            .count = self.rows.len,
            .row_height = .px(20),
            .selection = &self.picked,
            .id = .of(self, idOf),
            .on_sort = .on(cx, self, sort, .{}),
            .on_activate = .on(cx, self, open, .{}),
            .label = "Files",
            .style = .{ .width = .px(302), .height = .px(202) },
        }, self, .{ .cell = cell }));
    }
};

test "a table: titles stay, sort, resize and move; rows are picked by id" {
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Files, .init());
    var h = Headless.init(app, v, .{ 400, 300 });
    defer h.deinit();
    try h.settle();
    const self = v.get(app).?;
    const t = &self.table;

    // The first grows over what the columns leave: 300 - 80 - 60.
    const name = try find(&h, "column_header \"Name\"");
    try testing.expectApproxEqAbs(@as(f32, 81), name[0], 1);
    // Scrolled, the titles stay.
    try h.wheel(100, 100, 5);
    try h.advance(1000);
    try testing.expect(t.list.scroll.offset[1] > 0);
    try testing.expectEqual(name, try find(&h, "column_header \"Name\""));
    try h.wheel(100, 100, -50);
    try h.advance(1000);

    // Sorting: up, then down; a title that does not sort is left alone.
    try h.click(name[0], name[1]);
    try testing.expectEqual(kit.Sort{ .column = 0 }, self.sorted.?);
    try h.click(name[0], name[1]);
    try testing.expectEqual(kit.Sort{ .column = 0, .descending = true }, self.sorted.?);
    const kind = try find(&h, "column_header \"Kind\"");
    try h.click(kind[0], kind[1]);
    try testing.expectEqual(@as(usize, 0), self.sorted.?.column);

    // Picking: one, a run of them, one more; and they stay picked as rows are sorted.
    try h.click(50, 43);
    try testing.expectEqualSlices(u64, &.{149}, self.picked.items());
    try h.pointer(50, 83, 1, .{ .shift = true }, .{ 50, 83 });
    try testing.expectEqual(@as(usize, 3), self.picked.count());
    try h.click(name[0], name[1]);
    try testing.expect(self.picked.has(147) and self.picked.has(149) and self.rows[0] == 100);

    // The edge after a title drags; twice on it puts the column back.
    const edge = 1 + 160;
    try h.pointer(edge, 15, 1, .{}, .{ edge + 30, 15 });
    try testing.expectEqual(@as(?f32, 190), t.widths.items[0]);
    try testing.expect(self.sorted.?.descending == false);
    try h.pointer(1 + 190, 15, 2, .{}, .{ 1 + 190, 15 });
    try testing.expectEqual(@as(?f32, null), t.widths.items[0]);

    // By keyboard: the title's width and place, and its sort.
    try h.click(name[0], name[1]);
    try h.press("shift-right alt-right");
    try testing.expectEqual(@as(?f32, 176), t.widths.items[0]);
    try testing.expectEqualSlices(u16, &.{ 1, 0, 2 }, t.order.items);
    try h.press("alt-left");
    try testing.expectEqualSlices(u16, &.{ 0, 1, 2 }, t.order.items);
}

test "a table's titles are dragged into another order, and its rows moved through by keys" {
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Files, .init());
    var h = Headless.init(app, v, .{ 400, 300 });
    defer h.deinit();
    try h.settle();
    const self = v.get(app).?;

    const kind = try find(&h, "column_header \"Kind\"");
    try h.pointer(kind[0], kind[1], 1, .{}, .{ 20, kind[1] });
    try testing.expectEqualSlices(u16, &.{ 2, 0, 1 }, self.table.order.items);
    try testing.expect(self.table.drop == null);

    try h.click(200, 43);
    try h.press("down shift-down shift-down");
    try testing.expectEqualSlices(u64, &.{ 101, 102, 103 }, self.picked.items());
    try h.press("primary-down space");
    try testing.expectEqual(@as(usize, 4), self.picked.count());
    try h.press("primary-a");
    try testing.expectEqual(@as(usize, 50), self.picked.count());
    try h.press("end enter");
    try testing.expectEqual(@as(?usize, 49), self.opened);
    try testing.expectEqualSlices(u64, &.{149}, self.picked.items());
    // The last row shows whole under the titles.
    const last = try find(&h, "\"149.0\"");
    try testing.expect(last[1] < 201 and last[1] > 180);
    // Going up a row at a time, none hides under the titles.
    for (0..49) |_| {
        try h.press("up");
        const id = self.picked.items()[0];
        var buf: [16]u8 = undefined;
        const at = try find(&h, try std.fmt.bufPrint(&buf, "\"{d}.0\"", .{id}));
        try testing.expect(at[1] > 33 + 9);
    }
}

const Folders = struct {
    tree: kit.Tree = .{},
    opened: ?u64 = null,
    toggles: u32 = 0,
    moved: ?[2]u64 = null,

    const Carried = struct { id: u64 };

    pub fn deinit(self: *Folders, app: *App) void {
        self.tree.deinit(app);
    }
    fn children(_: *Folders, id: ?u64) []const u64 {
        return switch (id orelse 0) {
            0 => &.{ 1, 2, 3 },
            1 => &.{ 10, 11 },
            10 => &.{100},
            else => &.{},
        };
    }
    fn branch(_: *Folders, id: u64) bool {
        return id < 100 and id != 11 and id != 3;
    }
    fn open(self: *Folders, n: *kit.Node) void {
        self.opened = n.id;
    }
    fn toggled(self: *Folders, _: *kit.TreeToggle) void {
        self.toggles += 1;
    }
    fn box(self: *Folders, cx: *App.RenderCx, n: kit.Node, content: *element.Element) *element.Element {
        return ui.div(cx, .{ .drag = .of(cx, Carried{ .id = n.id }), .drops = &.{.on(cx, self, dropped, .{n.id})} }).child(content);
    }
    fn dropped(self: *Folders, d: *const element.dragging.Drop(Carried), into: u64) void {
        self.moved = .{ d.item.id, into };
    }
    fn row(_: *Folders, cx: *App.RenderCx, n: kit.Node) *element.Element {
        return ui.text(cx, .{}, ui.fmt(cx, "n{d}", .{n.id}));
    }
    pub fn render(self: *Folders, cx: *App.RenderCx) *element.Element {
        return ui.div(cx, .{}).child(kit.tree(cx, .{
            .tree = &self.tree,
            .row_height = .px(20),
            .label = "Folders",
            .on_activate = .on(cx, self, open, .{}),
            .on_toggle = .on(cx, self, toggled, .{}),
            .style = .{ .width = .px(200), .height = .px(200) },
        }, self, .{ .children = children, .branch = branch, .row = row, .box = box }));
    }
};

test "a tree opens, closes and is walked by keys and pointer" {
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Folders, .{});
    var h = Headless.init(app, v, .{ 300, 300 });
    defer h.deinit();
    try h.settle();
    const self = v.get(app).?;
    const t = &self.tree;
    try testing.expectEqual(@as(usize, 3), t.rows.items.len);

    // Right opens, goes in, opens the next; then nothing more to open.
    try h.click(100, 10);
    try testing.expectEqual(@as(?u64, 1), t.active);
    try h.press("right right right right");
    try testing.expectEqual(@as(?u64, 100), t.active);
    try testing.expectEqual(@as(usize, 6), t.rows.items.len);
    try h.press("enter");
    try testing.expectEqual(@as(?u64, 100), self.opened);
    // Left goes out, then closes.
    try h.press("left left");
    try testing.expectEqual(@as(?u64, 10), t.active);
    try testing.expectEqual(@as(usize, 5), t.rows.items.len);
    // The arrow closes the top without picking it; what was active in it gives way to it.
    try h.click(12, 10);
    try testing.expectEqual(@as(usize, 3), t.rows.items.len);
    try testing.expectEqual(@as(?u64, 1), t.active);
    // An empty branch opens too, and a double click does it.
    const before = self.toggles;
    try h.pointer(100, 30, 1, .{}, .{ 100, 30 });
    try h.pointer(100, 30, 2, .{}, .{ 100, 30 });
    try testing.expect(t.isOpen(2));
    try testing.expectEqual(before + 1, self.toggles);
    try h.press("down");
    try testing.expectEqual(@as(?u64, 3), t.active);
    // Rows carry and take what the app's own box gives them.
    try h.pointer(100, 50, 1, .{}, .{ 100, 15 });
    try testing.expectEqual([2]u64{ 3, 1 }, self.moved.?);
}
