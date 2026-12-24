//! A table: columns with titles that stay in view, sorted by a click on one, made wider by
//! dragging the edge between two, put in another order by dragging one; and rows built as they
//! come into view, for any number of them, picked as a list's are.
//!
//!   files: kit.Table = .{},   // released with `deinit`
//!
//!   kit.table(cx, .{ .table = &self.files, .count = self.rows.len, .columns = &.{
//!       .{ .title = "Name", .width = 240, .grow = 1 },
//!       .{ .title = "Size", .width = 90, .@"align" = .end },
//!   }, .selection = &self.picked, .on_sort = .on(cx, self, sort, .{}) }, self, .{ .cell = fileCell })
//!
//!   fn fileCell(self: *Self, cx: *RenderCx, c: kit.Cell) *Element { ... c.row, c.column ... }
//!
//! Beside `.cell`, `.box` puts a row's cells in a box of the app's, to drag or drop on:
//! `fn (self, cx, row: usize, cells: *Element) *Element { return ui.div(cx, .{ .drag = ... }).child(cells); }`.
//!
//! The app sorts its own rows when told to. From the keyboard, Tab goes to the titles, arrows
//! between them, Enter sorts, Shift with Left and Right sets the width, Alt moves the column.

const std = @import("std");
const style = @import("style");
const element = @import("element");
const App = @import("app").App;
const kit = @import("root.zig");
const list_mod = @import("list.zig");
const Selection = @import("Selection.zig");
const state = @import("state.zig");

const ui = element.ui;
const Element = element.Element;
const Handler = element.Handler;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;

pub const Column = struct {
    title: []const u8,
    /// Until the user sets another.
    width: f32 = 120,
    min: f32 = 40,
    max: f32 = 2000,
    /// Its share of the width the columns leave, until the user sets its own.
    grow: f32 = 0,
    @"align": Align = .start,
    /// A click on its title sorts, when the table has `on_sort`.
    sorts: bool = true,
    resizes: bool = true,
    moves: bool = true,
    hidden: bool = false,

    pub const Align = enum { start, center, end };
};

/// A column to sort by was picked, by its index in `columns`.
pub const Sort = struct { column: usize, descending: bool = false };

/// What the cell function gets.
pub const Cell = struct {
    row: usize,
    /// The column's index in `columns`, wherever the user moved it.
    column: usize,
    active: bool = false,
    selected: bool = false,
};

/// What a table keeps: which column it is sorted by, the widths the user set and the order they
/// put the columns in, and its scroll and active row.
pub const Table = struct {
    list: list_mod.List = .{},
    /// What the app last sorted by; it may set the first.
    sort: ?Sort = null,
    /// By column, where the user set one.
    widths: std.ArrayList(?f32) = .empty,
    /// The columns' indices from the start of the table to its end.
    order: std.ArrayList(u16) = .empty,
    grab: ?Grab = null,
    drop: ?Drop = null,

    const Grab = struct { x: f32, width: f32 };
    const Drop = struct { column: u16, after: bool };

    pub fn deinit(self: *Table, app: *App) void {
        self.list.deinit(app);
        self.widths.deinit(app.gpa);
        self.order.deinit(app.gpa);
        self.widths = .empty;
        self.order = .empty;
    }

    fn fit(self: *Table, gpa: std.mem.Allocator, n: usize) error{OutOfMemory}!void {
        if (self.order.items.len == n and self.widths.items.len == n) return;
        try self.widths.ensureTotalCapacity(gpa, n);
        try self.order.resize(gpa, n);
        const old = self.widths.items.len;
        self.widths.items.len = n;
        for (old..@max(old, n)) |i| self.widths.items[i] = null;
        for (self.order.items, 0..) |*o, i| o.* = @intCast(i);
    }

    fn key(self: *const Table, i: usize) Element.Key {
        var h = std.hash.Wyhash.init(0x6b69742d746162);
        h.update(std.mem.asBytes(&@intFromPtr(self)));
        h.update(std.mem.asBytes(&i));
        return @fromBackingInt(h.final() & ~@as(u64, 1) | 2);
    }

    fn place(self: *const Table, column: usize) usize {
        return for (self.order.items, 0..) |c, i| {
            if (c == column) break i;
        } else 0;
    }

    /// Puts `column` beside `other`.
    fn move(self: *Table, column: u16, other: u16, after: bool) void {
        if (column == other) return;
        _ = self.order.orderedRemove(self.place(column));
        self.order.insertAssumeCapacity(self.place(other) + @intFromBool(after), column);
    }
};

pub const Options = struct {
    columns: []const Column,
    /// How many rows.
    count: usize,
    table: ?*Table = null,
    row_height: f32 = 32,
    /// Lets rows be picked, several at once, and keeps which are.
    selection: ?*Selection = null,
    /// Gives rows ids for `selection` that stay theirs as rows are sorted.
    id: ?list_mod.RowId = null,
    on_sort: ?Handler(Sort) = null,
    on_select: ?Handler(list_mod.Event) = null,
    on_activate: ?Handler(list_mod.Event) = null,
    /// Told of keys on the rows before the table acts on them.
    on_key_down: ?Handler(element.KeyEvent) = null,
    /// Every other row on a tint.
    striped: bool = false,
    /// Its accessible name. Copied.
    label: ?[]const u8 = null,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// What a dragged title carries.
const Title = struct { table: *const Table, column: u16 };

/// What the rows need, in the memory of the render that showed the table.
const Bound = struct {
    t: *Table,
    columns: []const Column,
    striped: bool,
    on_sort: ?Handler(Sort),
    ctx: *anyopaque,
    cell: *const fn (*anyopaque, *RenderCx, Cell) *Element,
    box: ?*const fn (*anyopaque, *RenderCx, usize, *Element) *Element,
    height: f32,

    fn width(b: *const Bound, i: usize) f32 {
        const c = b.columns[i];
        return std.math.clamp(b.t.widths.items[i] orelse c.width, c.min, @max(c.min, c.max));
    }

    /// How a cell of column `i` lies in its row.
    fn lie(b: *const Bound, i: usize) style.Style {
        return .{ .flex_basis = .px(b.width(i)), .flex_grow = if (b.t.widths.items[i] == null) b.columns[i].grow else 0 };
    }

    fn row(b: *Bound, cx: *RenderCx, r: list_mod.Row) *Element {
        const l = &kit.look(cx).data;
        if (r.head) return b.titles(cx);
        const el = ui.div(cx, .{ .class = if (b.striped and r.index % 2 == 1) &.{ &l.row, &l.striped } else &.{&l.row}, .style = .{ .height = .px(b.height) } });
        for (b.t.order.items) |i| {
            const c = b.columns[i];
            if (c.hidden) continue;
            el.add(ui.div(cx, .{
                .key = .of(i),
                .class = switch (c.@"align") {
                    .start => &.{&l.cell},
                    .center => &.{ &l.cell, &l.cell_center },
                    .end => &.{ &l.cell, &l.cell_end },
                },
                .style = b.lie(i),
                .a11y = .{ .role = .cell },
            }).child(b.cell(b.ctx, cx, .{ .row = r.index, .column = i, .active = r.active, .selected = r.selected })));
        }
        return if (b.box) |f| f(b.ctx, cx, r.index, el) else el;
    }

    fn titles(b: *Bound, cx: *RenderCx) *Element {
        const all = kit.look(cx);
        const l = &all.data;
        const t = b.t;
        const el = ui.div(cx, .{ .class = &.{&l.titles}, .a11y = .{ .role = .row } });
        for (t.order.items) |i| {
            const c = b.columns[i];
            if (c.hidden) continue;
            const sorts = c.sorts and b.on_sort != null;
            const sorted: ?bool = if (t.sort) |s| (if (s.column == i) s.descending else null) else null;
            const parts: [3]*const style.Style = .{ &l.title, switch (c.@"align") {
                .start => &.{},
                .center => &l.cell_center,
                .end => &l.cell_end,
            }, &l.title_sorts };
            el.add(ui.div(cx, .{
                .key = .of(i),
                .focus = t.key(i),
                .class = parts[0..if (sorts) 3 else 2],
                .style = b.lie(i),
                .a11y = .{
                    .role = .column_header,
                    .label = c.title,
                    .description = if (sorted) |d| (if (d) "Sorted, last first" else "Sorted") else null,
                },
                .on_click = if (sorts) .on(cx, b, sort, .{i}) else null,
                .on_key_down = .on(cx, b, titleKeys, .{i}),
                .drag = if (c.moves) .of(cx, Title{ .table = t, .column = i }) else null,
                .drops = &.{.on(cx, b, dropped, .{i})},
                .on_drag_over = .on(cx, b, draggedOver, .{i}),
                .on_drag_leave = .on(cx, b, draggedOff, .{}),
            }).children(.{
                ui.text(cx, .{ .style = .{ .overflow_x = .hidden, .text_overflow = .ellipsis, .min_width = .px(0) } }, c.title),
                if (sorted) |d| ui.icon(cx, .{ .class = &.{&l.title_arrow} }, if (d) all.down_icon else all.up_icon, 12) else null,
                if (c.resizes) ui.div(cx, .{
                    .class = &.{&l.grip},
                    .on_mouse_down_capture = .on(cx, b, grabbed, .{i}),
                    .on_mouse_move = .on(cx, b, pulled, .{i}),
                    .on_click = .on(cx, b, letGo, .{i}),
                }).child(ui.div(cx, .{ .class = &.{&l.grip_line} })) else null,
                if (t.drop) |d| (if (d.column == i) ui.div(cx, .{ .class = &.{if (d.after) &l.drop_after else &l.drop_before} }) else null) else null,
            }));
        }
        return el;
    }

    fn sort(b: *Bound, cx: *EventCx, i: u16) void {
        const again = if (b.t.sort) |s| s.column == i and !s.descending else false;
        var e: Sort = .{ .column = i, .descending = again };
        b.t.sort = e;
        cx.notify();
        b.on_sort.?.call(&e);
    }

    fn resize(b: *Bound, cx: *EventCx, i: u16, to: f32) void {
        const c = b.columns[i];
        const w = @round(std.math.clamp(to, c.min, @max(c.min, c.max)));
        if (b.t.widths.items[i] == w) return;
        b.t.widths.items[i] = w;
        cx.notify();
    }

    fn grabbed(b: *Bound, e: *element.MouseEvent, i: u16) void {
        if (e.button != .left) return;
        // Not a drag of the title, nor a press on it.
        e.stop();
        b.t.grab = .{ .x = e.x, .width = b.shown(i) };
    }

    /// The width column `i` was laid out with, what it grew by included.
    fn shown(b: *const Bound, i: u16) f32 {
        var sum: f32 = 0;
        var grow: f32 = 0;
        for (b.columns, 0..) |c, k| if (!c.hidden) {
            sum += b.width(k);
            if (b.t.widths.items[k] == null) grow += c.grow;
        };
        const own = if (b.t.widths.items[i] == null) b.columns[i].grow else 0;
        const left = b.t.list.scroll.client[0] - sum;
        return b.width(i) + if (left > 0 and own > 0) left * own / @max(1, grow) else 0;
    }

    fn pulled(b: *Bound, cx: *EventCx, e: *element.MouseEvent, i: u16) void {
        const g = b.t.grab orelse return;
        if (e.held != .left) {
            b.t.grab = null;
            return;
        }
        b.resize(cx, i, g.width + e.x - g.x);
    }

    /// Twice, it goes back to the column's own width.
    fn letGo(b: *Bound, cx: *EventCx, e: *element.MouseEvent, i: u16) void {
        e.stop();
        b.t.grab = null;
        if (e.clicks != 2) return;
        b.t.widths.items[i] = null;
        cx.notify();
    }

    fn titleKeys(b: *Bound, cx: *EventCx, e: *element.KeyEvent, i: u16) void {
        const by: i32 = switch (e.code) {
            .left => -1,
            .right => 1,
            else => return,
        };
        const mods: u8 = @bitCast(e.mods);
        if (mods == @as(u8, @bitCast(@TypeOf(e.mods){ .shift = true }))) {
            if (b.columns[i].resizes) b.resize(cx, i, b.shown(i) + @as(f32, @floatFromInt(by)) * 16);
        } else if (mods == @as(u8, @bitCast(@TypeOf(e.mods){ .alt = true }))) {
            if (b.columns[i].moves) if (b.beside(i, by)) |other| {
                b.t.move(i, other, by > 0);
                cx.notify();
            };
        } else return;
        e.stop();
    }

    /// The column shown next to `i`, on the side `by` goes.
    fn beside(b: *const Bound, i: u16, by: i32) ?u16 {
        var at: i32 = @as(i32, @intCast(b.t.place(i))) + by;
        while (at >= 0 and at < b.t.order.items.len) : (at += by) {
            const c = b.t.order.items[@intCast(at)];
            if (!b.columns[c].hidden) return c;
        }
        return null;
    }

    fn draggedOver(b: *Bound, cx: *EventCx, e: *element.dragging.DragEvent, i: u16) void {
        const what = e.as(Title) orelse return;
        if (what.table != b.t) return e.refuse();
        const to: Table.Drop = .{ .column = i, .after = e.local[0] > e.size[0] / 2 };
        if (std.meta.eql(b.t.drop, to)) return;
        b.t.drop = to;
        cx.notify();
    }

    fn draggedOff(b: *Bound, cx: *EventCx) void {
        if (b.t.drop == null) return;
        b.t.drop = null;
        cx.notify();
    }

    fn dropped(b: *Bound, cx: *EventCx, d: *const element.dragging.Drop(Title), i: u16) void {
        b.t.drop = null;
        b.t.move(d.item.column, i, d.local[0] > d.size[0] / 2);
        cx.notify();
    }
};

/// The table, building each cell in view as `methods.cell(ctx, cx, .{ .row, .column, ... })`.
pub fn table(cx: *RenderCx, opts: Options, ctx: anytype, comptime methods: anytype) *Element {
    const Ctx = @TypeOf(ctx);
    if (@typeInfo(Ctx) != .pointer) @compileError("kit.table takes a pointer, as the view's `self`, for its cells");
    const S = struct {
        fn cell(p: *anyopaque, c: *RenderCx, at: Cell) *Element {
            return methods.cell(@as(Ctx, @ptrCast(@alignCast(p))), c, at);
        }
        fn box(p: *anyopaque, c: *RenderCx, i: usize, cells: *Element) *Element {
            return methods.box(@as(Ctx, @ptrCast(@alignCast(p))), c, i, cells);
        }
    };
    return build(cx, opts, @ptrCast(@constCast(ctx)), S.cell, if (@hasField(@TypeOf(methods), "box")) S.box else null) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
}

fn build(
    cx: *RenderCx,
    opts: Options,
    ctx: *anyopaque,
    cell: *const fn (*anyopaque, *RenderCx, Cell) *Element,
    box: ?*const fn (*anyopaque, *RenderCx, usize, *Element) *Element,
) error{OutOfMemory}!*Element {
    const arena = cx.build.arena;
    const t = opts.table orelse cx.state(Table, opts.key);
    try t.fit(cx.app.gpa, opts.columns.len);
    const columns = try arena.dupe(Column, opts.columns);
    for (columns) |*c| c.title = try arena.dupe(u8, c.title);
    const b = try arena.create(Bound);
    b.* = .{ .t = t, .columns = columns, .striped = opts.striped, .on_sort = opts.on_sort, .ctx = ctx, .cell = cell, .box = box, .height = opts.row_height };
    var room: f32 = 0;
    for (columns, 0..) |c, i| if (!c.hidden) {
        room += b.width(i);
    };
    return list_mod.list(cx, .{
        .count = opts.count,
        .list = &t.list,
        .row_height = opts.row_height,
        .head = true,
        .room = room,
        .kind = .table,
        .selection = opts.selection,
        .id = opts.id,
        .on_select = opts.on_select,
        .on_activate = opts.on_activate,
        .on_key_down = opts.on_key_down,
        .label = opts.label,
        .key = opts.key,
        .class = state.classes(cx, &.{&kit.look(cx).data.table}, opts.class),
        .style = opts.style,
    }, b, Bound.row);
}
