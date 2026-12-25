//! A node as the system holds it: an object that answers for as long as the node is there, and
//! says it is gone after. Each pattern the node has is one more interface of the same object.

const std = @import("std");
const input = @import("input");
const Grid = @import("../../Grid.zig");
const Tree = @import("../../Tree.zig");
const Text = @import("../../Text.zig");
const Bridge = @import("Bridge.zig");
const Range = @import("Range.zig");
const com = @import("com.zig");
const meaning = @import("meaning.zig");
const Node = Tree.Node;
const Face = com.Face;
const Method = com.Method;
const Error = com.Error;

const Element = @This();

faces: [faces_len]Face,
refs: std.atomic.Value(u32) = .init(1),
link: *Bridge.Link,
window: u32,
node: u64,

pub const Interface = enum { simple, fragment, root, invoke, toggle, expand, value, range_value, item, selection, scroll_item, text, grid, grid_item, table, table_item };
const faces_len = std.enums.values(Interface).len;

fn iid(i: Interface) com.Guid {
    return switch (i) {
        .simple => comptime com.Guid.of("d6dd68d1-86fd-4332-8666-9abedea2d24c"),
        .fragment => comptime com.Guid.of("f7063da8-8359-439c-9297-bbc5299a7d87"),
        .root => comptime com.Guid.of("620ce2a5-ab8f-40a9-86cb-de3c75599b58"),
        .invoke => comptime com.Guid.of("54fcb24b-e18e-47a2-b4d3-eccbe77599a2"),
        .toggle => comptime com.Guid.of("56d00bd0-c4f4-433c-a836-1a52a57e0892"),
        .expand => comptime com.Guid.of("d847d3a5-cab0-4a98-8c32-ecb45c59ad24"),
        .value => comptime com.Guid.of("c7935180-6fb3-4201-b174-7df73adbf64a"),
        .range_value => comptime com.Guid.of("36dc7aef-33e6-4691-afe1-2be7274b3d33"),
        .item => comptime com.Guid.of("2acad808-b2d4-452d-a407-91ff1ad167b2"),
        .selection => comptime com.Guid.of("fb8b03af-3bdf-48d4-bd36-1a65793be168"),
        .scroll_item => comptime com.Guid.of("2360c714-4bf1-4b26-ba65-9b21316127eb"),
        .text => comptime com.Guid.of("0dc5e6ed-3e16-4bf1-8f9a-a979878bc195"),
        .grid => comptime com.Guid.of("b17d6187-0907-464b-a168-0ef17a1572b1"),
        .grid_item => comptime com.Guid.of("d02541f1-fb81-4d64-ae32-f520f8a6dbd1"),
        .table => comptime com.Guid.of("9c860395-97b3-490a-b52a-858cc22af166"),
        .table_item => comptime com.Guid.of("b9734fa6-771f-4d78-9c90-2517999349cd"),
    };
}
/// `text` is the second version of it, which starts as the first does.
const first_text: com.Guid = .of("3589c92c-63f3-4367-99bb-ada653b77cf2");

fn tableOf(i: Interface) [*]const Method {
    return switch (i) {
        .simple => &tables.simple,
        .fragment => &tables.fragment,
        .root => &tables.root,
        .invoke => &tables.invoke,
        .toggle => &tables.toggle,
        .expand => &tables.expand,
        .value => &tables.value,
        .range_value => &tables.range_value,
        .item => &tables.item,
        .selection => &tables.selection,
        .scroll_item => &tables.scroll_item,
        .text => &tables.text,
        .grid => &tables.grid,
        .grid_item => &tables.grid_item,
        .table => &tables.table,
        .table_item => &tables.table_item,
    };
}

const tables = struct {
    const simple = base(.simple) ++ [_]Method{ get(.simple, i32, options), of(&patternOf), of(&propertyOf), get(.simple, ?*Face, host) };
    const fragment = base(.fragment) ++ [_]Method{ of(&navigate), get(.fragment, ?*com.Array, runtimeId), get(.fragment, com.Rect, rect), get(.fragment, ?*com.Array, nothing), do(.fragment, setFocus), get(.fragment, ?*Face, rootOf) };
    const root = base(.root) ++ [_]Method{ of(&fromPoint), get(.root, ?*Face, focused) };
    const invoke = base(.invoke) ++ [_]Method{do(.invoke, click)};
    const toggle = base(.toggle) ++ [_]Method{ do(.toggle, click), get(.toggle, i32, toggleState) };
    const expand = base(.expand) ++ [_]Method{ do(.expand, open), do(.expand, shut), get(.expand, i32, expandState) };
    const value = base(.value) ++ [_]Method{ of(&setText), get(.value, com.Bstr, valueText), get(.value, i32, textFixed) };
    const range_value = base(.range_value) ++ [_]Method{ of(&setNumber), get(.range_value, f64, number), get(.range_value, i32, numberFixed), get(.range_value, f64, most), get(.range_value, f64, least), get(.range_value, f64, largeStep), get(.range_value, f64, smallStep) };
    const item = base(.item) ++ [_]Method{ do(.item, select), do(.item, select), do(.item, unselect), get(.item, i32, isSelected), get(.item, ?*Face, container) };
    const selection = base(.selection) ++ [_]Method{ get(.selection, ?*com.Array, selected), get(.selection, i32, manySelected), get(.selection, i32, mustSelect) };
    const scroll_item = base(.scroll_item) ++ [_]Method{do(.scroll_item, show)};
    const text = base(.text) ++ [_]Method{ get(.text, ?*com.Array, textSelection), get(.text, ?*com.Array, visibleText), of(&rangeOfChild), of(&rangeAt), get(.text, ?*Face, allText), get(.text, i32, oneSelection), of(&rangeOfChild), of(&caretRange) };
    const grid = base(.grid) ++ [_]Method{ of(&cellAt), get(.grid, i32, rowCount), get(.grid, i32, columnCount) };
    const grid_item = base(.grid_item) ++ [_]Method{ get(.grid_item, i32, row), get(.grid_item, i32, column), get(.grid_item, i32, one), get(.grid_item, i32, one), get(.grid_item, ?*Face, gridOf) };
    const table = base(.table) ++ [_]Method{ get(.table, ?*com.Array, noHeaders), get(.table, ?*com.Array, headers), get(.table, i32, byRow) };
    const table_item = base(.table_item) ++ [_]Method{ get(.table_item, ?*com.Array, noHeaders), get(.table_item, ?*com.Array, header) };
};

fn of(f: anytype) Method {
    return @ptrCast(f);
}

fn base(comptime i: Interface) [3]Method {
    const S = struct {
        fn query(this: *Face, id: *const com.Guid, out: *?*Face) callconv(.winapi) i32 {
            const el = elementOf(i, this);
            out.* = null;
            const which: Interface = if (id.eql(com.unknown)) .simple else if (id.eql(first_text)) .text else for (std.enums.values(Interface)) |x| {
                if (id.eql(iid(x))) break x;
            } else return com.no_interface;
            if (which == .root and el.node != Tree.window_id) return com.no_interface;
            out.* = el.hold(which);
            return com.ok;
        }
        fn add(this: *Face) callconv(.winapi) u32 {
            return elementOf(i, this).refs.fetchAdd(1, .monotonic) + 1;
        }
        fn drop(this: *Face) callconv(.winapi) u32 {
            return elementOf(i, this).letGo();
        }
    };
    return .{ of(&S.query), of(&S.add), of(&S.drop) };
}

/// The method that answers with what `f` returns.
fn get(comptime i: Interface, comptime T: type, comptime f: fn (At) Error!T) Method {
    return of(&struct {
        fn call(this: *Face, out: *T) callconv(.winapi) i32 {
            out.* = std.mem.zeroes(T);
            out.* = f(at(i, this) catch |err| return com.code(err)) catch |err| return com.code(err);
            return com.ok;
        }
    }.call);
}

/// The method that does `f`.
fn do(comptime i: Interface, comptime f: fn (At) Error!void) Method {
    return of(&struct {
        fn call(this: *Face) callconv(.winapi) i32 {
            f(at(i, this) catch |err| return com.code(err)) catch |err| return com.code(err);
            return com.ok;
        }
    }.call);
}

pub fn create(app: *Bridge, window: u32, node: u64) error{OutOfMemory}!*Element {
    const el = try com.gpa.create(Element);
    _ = app.link.refs.fetchAdd(1, .monotonic);
    el.* = .{ .faces = undefined, .link = app.link, .window = window, .node = node };
    for (std.enums.values(Interface), &el.faces) |i, *f| f.table = tableOf(i);
    return el;
}

/// Its interface, without a reference of its own.
pub fn face(el: *Element, i: Interface) *Face {
    return &el.faces[@backingInt(i)];
}

fn hold(el: *Element, i: Interface) *Face {
    _ = el.refs.fetchAdd(1, .monotonic);
    return el.face(i);
}

pub fn release(el: *Element) void {
    _ = el.letGo();
}

fn letGo(el: *Element) u32 {
    const left = el.refs.fetchSub(1, .acq_rel) - 1;
    if (left == 0) {
        el.link.release();
        com.gpa.destroy(el);
    }
    return left;
}

fn elementOf(i: Interface, this: *Face) *Element {
    const first = @as([*]Face, @ptrCast(this)) - @backingInt(i);
    return @fieldParentPtr("faces", first[0..faces_len]);
}

/// The node an element is of, as it is now.
pub const At = struct {
    app: *Bridge,
    w: *Bridge.Window,
    n: *const Node,

    pub fn find(link: *const Bridge.Link, window: u32, node: u64) error{Gone}!At {
        const app = link.app orelse return error.Gone;
        const w = app.look(window) orelse return error.Gone;
        return .{ .app = app, .w = w, .n = w.tree.get(node) orelse return error.Gone };
    }

    pub fn ask(s: At, what: input.Act) Error!void {
        if (s.n.disabled and what != .show) return error.Disabled;
        if (s.n.link) |l| return s.app.ask(.{ .window = s.w.id, .node = l[0], .what = if (what == .click) .{ .link = l[1] } else what });
        try s.app.ask(.{ .window = s.w.id, .node = s.n.stands_for orelse s.n.id, .what = what });
    }

    /// Node `id` of its window, with a reference for whoever is given it.
    pub fn element(s: At, id: u64, i: Interface) Error!*Face {
        return (try create(s.app, s.w.id, id)).face(i);
    }

    fn elements(s: At, ids: []const u64) Error!?*com.Array {
        const list = try com.gpa.alloc(*Face, ids.len);
        defer com.gpa.free(list);
        for (ids, list) |id, *f| f.* = try s.element(id, .simple);
        return try com.array(*Face, list);
    }

    pub fn onScreen(s: At, x: f32, y: f32, w: f32, h: f32) com.Rect {
        const from = Bridge.originOf(s.w);
        const k = s.w.place.scale;
        return .{ .left = from[0] + x * k, .top = from[1] + y * k, .width = w * k, .height = h * k };
    }

    pub fn inWindow(s: At, x: f64, y: f64) [2]f32 {
        const from = Bridge.originOf(s.w);
        return .{ (@as(f32, @floatCast(x)) - from[0]) / s.w.place.scale, (@as(f32, @floatCast(y)) - from[1]) / s.w.place.scale };
    }
};

fn at(i: Interface, this: *Face) error{Gone}!At {
    const el = elementOf(i, this);
    return .find(el.link, el.window, el.node);
}

fn scratch() std.heap.ArenaAllocator {
    return .init(com.gpa);
}

fn options(_: At) Error!i32 {
    // ServerSideProvider and UseComThreading, which calls it on the thread that made it.
    return 0x2 | 0x20;
}

fn patternOf(this: *Face, id: i32, out: *?*Face) callconv(.winapi) i32 {
    out.* = null;
    const s = at(.simple, this) catch |err| return com.code(err);
    const p: meaning.Pattern = @fromBackingInt(id);
    if (!meaning.has(&s.w.tree, s.n, p)) return com.ok;
    out.* = elementOf(.simple, this).hold(switch (p) {
        .invoke => .invoke,
        .selection => .selection,
        .value => .value,
        .range_value => .range_value,
        .expand_collapse => .expand,
        .grid => .grid,
        .grid_item => .grid_item,
        .selection_item => .item,
        .table => .table,
        .table_item => .table_item,
        .text, .text2 => .text,
        .toggle => .toggle,
        .scroll_item => .scroll_item,
        _ => unreachable,
    });
    return com.ok;
}

fn propertyOf(this: *Face, id: i32, out: *com.Variant) callconv(.winapi) i32 {
    out.* = .{};
    const s = at(.simple, this) catch |err| return com.code(err);
    var arena = scratch();
    defer arena.deinit();
    const v = meaning.property(arena.allocator(), &s.w.tree, s.n, s.w.active, @fromBackingInt(id)) catch |err| return com.code(err);
    out.* = com.Variant.of(v) catch |err| return com.code(err);
    return com.ok;
}

/// The window's own, which knows its title, frame and buttons.
fn host(s: At) Error!?*Face {
    if (s.n.role != .window) return null;
    var out: ?*Face = null;
    if (s.w.handle) |h| _ = com.UiaHostProviderFromHwnd(h, &out);
    return out;
}

const Way = enum(i32) { parent, next, previous, first, last, _ };

fn navigate(this: *Face, way: Way, out: *?*Face) callconv(.winapi) i32 {
    out.* = null;
    const s = at(.fragment, this) catch |err| return com.code(err);
    out.* = step(s, way) catch |err| return com.code(err);
    return com.ok;
}

fn step(s: At, way: Way) Error!?*Face {
    const tree = &s.w.tree;
    var arena = scratch();
    defer arena.deinit();
    const id = switch (way) {
        .first, .last => blk: {
            const kids = try meaning.parts(arena.allocator(), tree, s.n);
            if (kids.len == 0) return null;
            break :blk if (way == .first) kids[0] else kids[kids.len - 1];
        },
        .parent, .next, .previous => blk: {
            // The system knows what is around the window.
            if (s.n.role == .window) return null;
            const parent = tree.get(s.n.parent) orelse return null;
            if (way == .parent) break :blk parent.id;
            const kids = try meaning.parts(arena.allocator(), tree, parent);
            const i = std.mem.indexOfScalar(u64, kids, s.n.id) orelse return null;
            if (way == .next) break :blk if (i + 1 < kids.len) kids[i + 1] else return null;
            break :blk if (i > 0) kids[i - 1] else return null;
        },
        _ => return null,
    };
    return try s.element(id, .fragment);
}

fn runtimeId(s: At) Error!?*com.Array {
    if (s.n.role == .window) return null;
    // UiaAppendRuntimeId: under the window's.
    return try com.array(i32, &.{ 3, @bitCast(@as(u32, @truncate(s.n.id))), @bitCast(@as(u32, @truncate(s.n.id >> 32))) });
}

fn rect(s: At) Error!com.Rect {
    const b = s.n.bounds;
    return s.onScreen(b.x, b.y, b.w, b.h);
}

fn nothing(_: At) Error!?*com.Array {
    return null;
}

fn setFocus(s: At) Error!void {
    if (s.n.role == .window) return;
    if (!s.n.can.focus) return error.Refused;
    try s.ask(.focus);
}

fn rootOf(s: At) Error!?*Face {
    return try s.element(Tree.window_id, .root);
}

fn fromPoint(this: *Face, x: f64, y: f64, out: *?*Face) callconv(.winapi) i32 {
    out.* = null;
    const s = at(.root, this) catch |err| return com.code(err);
    const p = s.inWindow(x, y);
    const n = meaning.nodeAt(&s.w.tree, s.n, p[0], p[1]) orelse return com.ok;
    out.* = s.element(n.id, .fragment) catch |err| return com.code(err);
    return com.ok;
}

fn focused(s: At) Error!?*Face {
    const id = s.w.tree.reading();
    return if (id == Tree.window_id) null else try s.element(id, .fragment);
}

fn click(s: At) Error!void {
    try s.ask(.click);
}

fn toggleState(s: At) Error!i32 {
    return switch (s.n.toggled orelse return error.Refused) {
        .off => 0,
        .on => 1,
        .mixed => 2,
    };
}

fn open(s: At) Error!void {
    if (s.n.expanded == false) try s.ask(.click);
}

fn shut(s: At) Error!void {
    if (s.n.expanded == true) try s.ask(.click);
}

fn expandState(s: At) Error!i32 {
    // LeafNode for what no longer opens.
    return if (s.n.expanded) |is| @intFromBool(is) else 3;
}

fn setText(this: *Face, to: ?[*:0]const u16) callconv(.winapi) i32 {
    const s = at(.value, this) catch |err| return com.code(err);
    if (!s.n.can.set_text) return com.code(if (s.n.disabled) error.Disabled else error.Refused);
    const bytes = std.unicode.utf16LeToUtf8Alloc(com.gpa, if (to) |t| std.mem.span(t) else &.{}) catch |err| return com.code(if (err == error.OutOfMemory) error.OutOfMemory else error.Refused);
    defer com.gpa.free(bytes);
    s.ask(.{ .set_text = bytes }) catch |err| return com.code(err);
    return com.ok;
}

fn valueText(s: At) Error!com.Bstr {
    return com.bstr(s.n.value);
}

fn textFixed(s: At) Error!i32 {
    return @intFromBool(meaning.fixed(s.n));
}

fn setNumber(this: *Face, to: f64) callconv(.winapi) i32 {
    const s = at(.range_value, this) catch |err| return com.code(err);
    const r = s.n.range orelse return com.code(error.Refused);
    if (!s.n.can.step) return com.code(if (s.n.disabled) error.Disabled else error.Refused);
    // Controls move by their own steps: one toward what was asked.
    if (to != r.value) s.ask(if (to > r.value) .more else .less) catch |err| return com.code(err);
    return com.ok;
}

fn number(s: At) Error!f64 {
    return if (s.n.range) |r| r.value else 0;
}

fn numberFixed(s: At) Error!i32 {
    return @intFromBool(!s.n.can.step);
}

fn most(s: At) Error!f64 {
    return if (s.n.range) |r| r.max else 0;
}

fn least(s: At) Error!f64 {
    return if (s.n.range) |r| r.min else 0;
}

fn smallStep(s: At) Error!f64 {
    return if (s.n.range) |r| r.step orelse 0 else 0;
}

fn largeStep(s: At) Error!f64 {
    return smallStep(s);
}

fn select(s: At) Error!void {
    if (s.n.selected == true) return;
    try s.ask(.click);
}

fn unselect(s: At) Error!void {
    if (s.n.selected != true) return;
    const c = meaning.containerOf(&s.w.tree, s.n) orelse return error.Refused;
    // One of one is not let go of.
    if (try mustSelect(.{ .app = s.app, .w = s.w, .n = c }) != 0) return error.Refused;
    try s.ask(.click);
}

fn isSelected(s: At) Error!i32 {
    return @intFromBool(s.n.selected == true);
}

fn container(s: At) Error!?*Face {
    const c = meaning.containerOf(&s.w.tree, s.n) orelse return null;
    return try s.element(c.id, .simple);
}

fn selected(s: At) Error!?*com.Array {
    var arena = scratch();
    defer arena.deinit();
    return s.elements(try meaning.picked(arena.allocator(), &s.w.tree, s.n));
}

fn manySelected(s: At) Error!i32 {
    var arena = scratch();
    defer arena.deinit();
    return @intFromBool((try meaning.picked(arena.allocator(), &s.w.tree, s.n)).len > 1);
}

fn mustSelect(s: At) Error!i32 {
    return @intFromBool(s.n.is(.tab_list) or s.n.is(.radio_group));
}

fn show(s: At) Error!void {
    try s.ask(.show);
}

fn textOf(s: At, a: std.mem.Allocator) Error!Text {
    if (s.n.selection == null) return error.Refused;
    return .of(a, &s.w.tree, s.n);
}

/// `from` and `to` in bytes of the text shown.
fn rangeOf(s: At, from: u32, to: u32) Error!*Face {
    return (try Range.create(s.app.link, s.w.id, s.n.id, from, to)).face();
}

fn ends(s: At) [2]u32 {
    const sel = s.n.selection orelse return .{ 0, 0 };
    const a = s.w.tree.byteAt(sel.anchor) orelse 0;
    const b = s.w.tree.byteAt(sel.focus) orelse 0;
    return .{ @min(a, b), @max(a, b) };
}

fn textSelection(s: At) Error!?*com.Array {
    const e = ends(s);
    return try com.array(*Face, &.{try rangeOf(s, e[0], e[1])});
}

fn visibleText(s: At) Error!?*com.Array {
    return try com.array(*Face, &.{(try allText(s)).?});
}

fn allText(s: At) Error!?*Face {
    var arena = scratch();
    defer arena.deinit();
    const t = try textOf(s, arena.allocator());
    return try rangeOf(s, t.base, t.base + @as(u32, @intCast(t.s.len)));
}

fn oneSelection(_: At) Error!i32 {
    return 1;
}

/// An input holds no elements.
fn rangeOfChild(_: *Face, _: ?*Face, out: *?*Face) callconv(.winapi) i32 {
    out.* = null;
    return com.code(error.Refused);
}

fn rangeAt(this: *Face, p: com.Point, out: *?*Face) callconv(.winapi) i32 {
    out.* = null;
    const s = at(.text, this) catch |err| return com.code(err);
    const xy = s.inWindow(p.x, p.y);
    const byte = Range.nearest(&s.w.tree, s.n, xy[0], xy[1]);
    out.* = rangeOf(s, byte, byte) catch |err| return com.code(err);
    return com.ok;
}

fn caretRange(this: *Face, active: *i32, out: *?*Face) callconv(.winapi) i32 {
    out.* = null;
    active.* = 0;
    const s = at(.text, this) catch |err| return com.code(err);
    const sel = s.n.selection orelse return com.code(error.Refused);
    const caret = s.w.tree.byteAt(sel.focus) orelse 0;
    active.* = @intFromBool(s.w.active and s.w.tree.focus == s.n.id);
    out.* = rangeOf(s, caret, caret) catch |err| return com.code(err);
    return com.ok;
}

fn gridHere(s: At, a: std.mem.Allocator) Error!Grid {
    const t = if (s.n.is(.table) or s.n.is(.grid)) s.n else Grid.tableOf(&s.w.tree, s.n) orelse return error.Refused;
    return .of(a, &s.w.tree, t);
}

fn cellAt(this: *Face, r: i32, c: i32, out: *?*Face) callconv(.winapi) i32 {
    out.* = null;
    const s = at(.grid, this) catch |err| return com.code(err);
    out.* = cellIn(s, r, c) catch |err| return com.code(err);
    return com.ok;
}

fn cellIn(s: At, r: i32, c: i32) Error!?*Face {
    if (r < 0 or c < 0) return error.Refused;
    var arena = scratch();
    defer arena.deinit();
    const g = try gridHere(s, arena.allocator());
    const id = try g.item(arena.allocator(), &s.w.tree, @intCast(r), @intCast(c)) orelse return null;
    return try s.element(id, .simple);
}

fn rowCount(s: At) Error!i32 {
    var arena = scratch();
    defer arena.deinit();
    return @intCast((try gridHere(s, arena.allocator())).row_count);
}

fn columnCount(s: At) Error!i32 {
    var arena = scratch();
    defer arena.deinit();
    return @intCast((try gridHere(s, arena.allocator())).column_count);
}

fn placeInGrid(s: At) Error![2]u32 {
    var arena = scratch();
    defer arena.deinit();
    return try (try gridHere(s, arena.allocator())).find(arena.allocator(), &s.w.tree, s.n.id) orelse error.Refused;
}

fn row(s: At) Error!i32 {
    return @intCast((try placeInGrid(s))[0]);
}

fn column(s: At) Error!i32 {
    return @intCast((try placeInGrid(s))[1]);
}

fn one(_: At) Error!i32 {
    return 1;
}

fn gridOf(s: At) Error!?*Face {
    return try s.element((Grid.tableOf(&s.w.tree, s.n) orelse return null).id, .simple);
}

fn noHeaders(s: At) Error!?*com.Array {
    return s.elements(&.{});
}

fn headers(s: At) Error!?*com.Array {
    var arena = scratch();
    defer arena.deinit();
    return s.elements((try gridHere(s, arena.allocator())).headers);
}

fn header(s: At) Error!?*com.Array {
    var arena = scratch();
    defer arena.deinit();
    const g = try gridHere(s, arena.allocator());
    const p = try placeInGrid(s);
    return s.elements(if (p[1] < g.headers.len) g.headers[p[1]..][0..1] else &.{});
}

fn byRow(_: At) Error!i32 {
    return 0;
}

const testing = std.testing;

fn call(comptime Args: type, f: *Face, comptime method: usize, args: Args) i32 {
    const T = @typeInfo(Args).@"struct".field_types;
    return switch (T.len) {
        0 => @as(*const fn (*Face) callconv(.winapi) i32, @ptrCast(f.table[method]))(f),
        1 => @as(*const fn (*Face, T[0]) callconv(.winapi) i32, @ptrCast(f.table[method]))(f, args[0]),
        2 => @as(*const fn (*Face, T[0], T[1]) callconv(.winapi) i32, @ptrCast(f.table[method]))(f, args[0], args[1]),
        3 => @as(*const fn (*Face, T[0], T[1], T[2]) callconv(.winapi) i32, @ptrCast(f.table[method]))(f, args[0], args[1], args[2]),
        else => comptime unreachable,
    };
}

fn letGoOf(f: *Face) void {
    _ = @as(*const fn (*Face) callconv(.winapi) u32, @ptrCast(f.table[2]))(f);
}

fn expectText(want: []const u8, s: com.Bstr) !void {
    defer com.SysFreeString(s);
    const got = try std.unicode.utf16LeToUtf8Alloc(testing.allocator, std.mem.span(s.?));
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

/// The pattern `id` of a node, as the system gets it.
fn patternFor(el: *Element, id: meaning.Pattern) !*Face {
    var out: ?*Face = null;
    try testing.expectEqual(com.ok, call(struct { i32, *?*Face }, el.face(.simple), 4, .{ @backingInt(id), &out }));
    return out orelse error.NoPattern;
}

fn nodes(b: *Bridge) !*Bridge.Window {
    const w = try b.window(7);
    w.next.deinit();
    w.next = try .of(&.{
        .{ .id = 1, .role = .window, .bounds = .{ .x = 0, .y = 0, .w = 200, .h = 100 } },
        .{ .id = 2, .role = .{ .element = .button }, .parent = 1, .name = "Save", .can = .{ .click = true, .focus = true }, .bounds = .{ .x = 10, .y = 10, .w = 50, .h = 20 } },
        .{ .id = 3, .role = .{ .element = .text_input }, .parent = 1, .can = .{ .set_text = true, .focus = true }, .selection = .{ .anchor = .{ .run = 4, .index = 4 }, .focus = .{ .run = 4, .index = 4 } }, .bounds = .{ .x = 10, .y = 40, .w = 100, .h = 20 } },
        .{ .id = 4, .role = .{ .text_run = .{ .start = 0, .lengths = &@as([7]u8, @splat(1)), .words = &.{ 0, 4 }, .at = &.{ 0, 10, 20, 30, 40, 50, 60 }, .widths = &@as([7]f32, @splat(10)) } }, .parent = 3, .value = "one two", .bounds = .{ .x = 10, .y = 40, .w = 70, .h = 20 } },
        .{ .id = 5, .role = .{ .element = .button }, .parent = 1, .name = "Off", .disabled = true, .can = .{ .click = true } },
    });
    try b.changed(w, .{ .at = .{ 100, 200 }, .scale = 2 }, true);
    return w;
}

fn same(_: *anyopaque, _: u32) void {}

test "the system goes through elements, and does things to them" {
    var here: u8 = 0;
    var b: Bridge = try .open(testing.allocator, "", .{ .ctx = &here, .show = same });
    defer b.deinit();
    _ = try nodes(&b);
    const top = try create(&b, 7, Tree.window_id);
    defer top.release();

    var out: ?*Face = null;
    try testing.expectEqual(com.ok, call(struct { Way, *?*Face }, top.face(.fragment), 3, .{ .first, &out }));
    const button = elementOf(.fragment, out.?);
    defer button.release();
    try testing.expectEqual(2, button.node);
    try testing.expectEqual(com.ok, call(struct { Way, *?*Face }, button.face(.fragment), 3, .{ .previous, &out }));
    try testing.expectEqual(null, out);

    var name: com.Variant = .{};
    try testing.expectEqual(com.ok, call(struct { i32, *com.Variant }, button.face(.simple), 5, .{ 30005, &name }));
    try testing.expectEqual(com.Kind.text, name.kind);
    try expectText("Save", name.as.text);
    var r: com.Rect = .{};
    try testing.expectEqual(com.ok, call(struct { *com.Rect }, button.face(.fragment), 5, .{&r}));
    try testing.expectEqual(com.Rect{ .left = 120, .top = 220, .width = 100, .height = 40 }, r);

    const press = try patternFor(button, .invoke);
    defer letGoOf(press);
    try testing.expectEqual(com.ok, call(struct {}, press, 3, .{}));
    const asked = b.take().?;
    defer b.done(asked);
    try testing.expectEqual(2, asked.node);
    try testing.expect(asked.what == .click);
    try testing.expectError(error.NoPattern, patternFor(button, .toggle));

    const off = try create(&b, 7, 5);
    defer off.release();
    const dead = try patternFor(off, .invoke);
    defer letGoOf(dead);
    try testing.expectEqual(com.code(error.Disabled), call(struct {}, dead, 3, .{}));
    try testing.expectEqual(null, b.take());

    // Held past its window, it answers that it is gone.
    b.closed(7);
    try testing.expectEqual(com.code(error.Gone), call(struct { i32, *com.Variant }, button.face(.simple), 5, .{ 30005, &name }));
}

test "an input's text is read, moved through, selected and set" {
    var here: u8 = 0;
    var b: Bridge = try .open(testing.allocator, "", .{ .ctx = &here, .show = same });
    defer b.deinit();
    _ = try nodes(&b);
    const input_ = try create(&b, 7, 3);
    defer input_.release();
    const text = try patternFor(input_, .text);
    defer letGoOf(text);

    var active: i32 = 0;
    var got: ?*Face = null;
    try testing.expectEqual(com.ok, call(struct { *i32, *?*Face }, text, 10, .{ &active, &got }));
    const r = got.?;
    defer letGoOf(r);
    const Case = struct {
        fn read(f: *Face) com.Bstr {
            var s: com.Bstr = null;
            _ = call(struct { i32, *com.Bstr }, f, 12, .{ -1, &s });
            return s;
        }
    };
    try expectText("", Case.read(r));
    try testing.expectEqual(com.ok, call(struct { i32 }, r, 6, .{2}));
    try expectText("two", Case.read(r));

    var where: ?*com.Array = null;
    try testing.expectEqual(com.ok, call(struct { *?*com.Array }, r, 10, .{&where}));
    defer _ = com.SafeArrayDestroy(where.?);
    for ([_]f64{ 200, 280, 60, 40 }, 0..) |want, i| {
        var v: f64 = 0;
        _ = com.SafeArrayGetElement(where.?, &@as(i32, @intCast(i)), &v);
        try testing.expectEqual(want, v);
    }

    var moved: i32 = 0;
    try testing.expectEqual(com.ok, call(struct { i32, i32, *i32 }, r, 13, .{ 2, -1, &moved }));
    try testing.expectEqual(-1, moved);
    try expectText("one ", Case.read(r));
    try testing.expectEqual(com.ok, call(struct { i32, i32, *i32 }, r, 13, .{ 2, 5, &moved }));
    try testing.expectEqual(1, moved);
    try expectText("two", Case.read(r));
    try testing.expectEqual(com.ok, call(struct {}, r, 16, .{}));
    const picked = b.take().?;
    defer b.done(picked);
    try testing.expectEqual([2]u32{ 4, 7 }, picked.what.select);

    const value = try patternFor(input_, .value);
    defer letGoOf(value);
    const new = try com.bstr("né");
    defer com.SysFreeString(new);
    try testing.expectEqual(com.ok, call(struct { com.Bstr }, value, 3, .{new}));
    const set = b.take().?;
    defer b.done(set);
    try testing.expectEqualStrings("né", set.what.set_text);
}

test "a message is handed to the system to be said" {
    var here: u8 = 0;
    var b: Bridge = try .open(testing.allocator, "", .{ .ctx = &here, .show = same });
    defer b.deinit();
    const w = try nodes(&b);
    const el = try create(&b, 7, 2);
    defer el.release();
    try testing.expectEqual(com.ok, try Bridge.announce(el.face(.simple), &w.tree, w.tree.get(2).?));
}
