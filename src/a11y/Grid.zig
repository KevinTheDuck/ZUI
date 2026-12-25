//! A table of the tree by its rows and columns. Rows that are not built have no nodes but are
//! counted, and the row of column headers is not one of them.

const std = @import("std");
const Tree = @import("Tree.zig");
const Node = Tree.Node;
const Allocator = std.mem.Allocator;

const Grid = @This();

/// The rows that are built.
rows: []const u64,
headers: []const u64,
row_count: u32,
column_count: u32,

/// The table `n` is in.
pub fn tableOf(tree: *const Tree, n: *const Node) ?*const Node {
    var at = tree.get(n.parent);
    while (at) |p| : (at = tree.get(p.parent)) if (isTable(p)) return p;
    return null;
}

pub fn isTable(n: *const Node) bool {
    return n.is(.table) or n.is(.grid);
}

pub fn of(a: Allocator, tree: *const Tree, table: *const Node) error{OutOfMemory}!Grid {
    var rows: std.ArrayList(u64) = .empty;
    var headers: std.ArrayList(u64) = .empty;
    try gather(a, tree, table, &headers, isHeader);
    try gather(a, tree, table, &rows, isRow);
    var g: Grid = .{ .rows = &.{}, .headers = headers.items, .row_count = 0, .column_count = @intCast(headers.items.len) };
    var kept: usize = 0;
    for (rows.items) |id| {
        const r = tree.get(id).?;
        const width = (try cells(a, tree, r)).len;
        // The headers' own row.
        if (width == 0 and headers.items.len > 0) continue;
        g.column_count = @max(g.column_count, @as(u32, @intCast(width)));
        g.row_count = @max(g.row_count, r.count);
        rows.items[kept] = id;
        kept += 1;
    }
    g.rows = rows.items[0..kept];
    g.row_count = @max(g.row_count, @as(u32, @intCast(kept)));
    return g;
}

fn isHeader(n: *const Node) bool {
    return n.is(.column_header);
}

fn isRow(n: *const Node) bool {
    return n.is(.row);
}

fn isCell(n: *const Node) bool {
    return n.is(.cell);
}

fn cells(a: Allocator, tree: *const Tree, r: *const Node) error{OutOfMemory}![]const u64 {
    var out: std.ArrayList(u64) = .empty;
    try gather(a, tree, r, &out, isCell);
    return out.items;
}

/// The nearest nodes in `n` that `wants` takes.
pub fn gather(a: Allocator, tree: *const Tree, n: *const Node, out: *std.ArrayList(u64), wants: *const fn (*const Node) bool) error{OutOfMemory}!void {
    for (n.children) |id| {
        const c = tree.get(id) orelse continue;
        if (wants(c)) try out.append(a, id) else try gather(a, tree, c, out, wants);
    }
}

/// The number, from 0, of the row at `i` of `rows`.
pub fn indexOfRow(g: Grid, tree: *const Tree, i: usize) u32 {
    const r = tree.get(g.rows[i]).?;
    return if (r.count > 0 and r.position > 0) r.position - 1 else @intCast(i);
}

/// Row number `row`, when it is built.
pub fn rowAt(g: Grid, tree: *const Tree, row: u32) ?*const Node {
    for (g.rows, 0..) |id, i| if (g.indexOfRow(tree, i) == row) return tree.get(id);
    return null;
}

pub fn item(g: Grid, a: Allocator, tree: *const Tree, row: u32, column: u32) error{OutOfMemory}!?u64 {
    const in = try cells(a, tree, g.rowAt(tree, row) orelse return null);
    return if (column < in.len) in[column] else null;
}

/// The row and column of cell `id`, from 0.
pub fn find(g: Grid, a: Allocator, tree: *const Tree, id: u64) error{OutOfMemory}!?[2]u32 {
    for (g.rows, 0..) |r, i| for (try cells(a, tree, tree.get(r).?), 0..) |c, column| if (c == id) return .{ g.indexOfRow(tree, i), @intCast(column) };
    return null;
}

const testing = std.testing;

test "a table is read by row and column, though only some rows are built" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var t: Tree = try .of(&.{
        .{ .id = 1, .role = .window },
        .{ .id = 2, .role = .{ .element = .grid }, .parent = 1 },
        .{ .id = 3, .role = .{ .element = .row }, .parent = 2 },
        .{ .id = 4, .role = .{ .element = .column_header }, .parent = 3, .name = "Name" },
        .{ .id = 5, .role = .{ .element = .column_header }, .parent = 3, .name = "Size" },
        .{ .id = 6, .role = .{ .element = .group }, .parent = 2 },
        .{ .id = 7, .role = .{ .element = .row }, .parent = 6, .position = 41, .count = 900 },
        .{ .id = 8, .role = .{ .element = .cell }, .parent = 7 },
        .{ .id = 9, .role = .{ .element = .cell }, .parent = 7 },
    });
    defer t.deinit();
    const g: Grid = try .of(a, &t, t.get(2).?);
    try testing.expectEqual(900, g.row_count);
    try testing.expectEqual(2, g.column_count);
    try testing.expectEqualSlices(u64, &.{ 4, 5 }, g.headers);
    try testing.expectEqual(9, (try g.item(a, &t, 40, 1)).?);
    try testing.expectEqual(null, try g.item(a, &t, 0, 0));
    try testing.expectEqual([2]u32{ 40, 0 }, (try g.find(a, &t, 8)).?);
    try testing.expectEqual(2, tableOf(&t, t.get(9).?).?.id);
}
