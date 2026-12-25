//! A stretch of an input's text as the system holds it: what a screen reader moves by character,
//! word and line, reads and selects.

const std = @import("std");
const Tree = @import("../../Tree.zig");
const Text = @import("../../Text.zig");
const Bridge = @import("Bridge.zig");
const Element = @import("Element.zig");
const com = @import("com.zig");
const Node = Tree.Node;
const Face = com.Face;
const Error = com.Error;

const Range = @This();

first: Face = .{ .table = &table },
refs: std.atomic.Value(u32) = .init(1),
link: *Bridge.Link,
window: u32,
node: u64,
/// In bytes of the text shown.
from: u32,
to: u32,

const iid: com.Guid = .of("5347ad7b-c355-46f8-aff5-909033582f63");
/// Answered by nothing else, so a range given back is known to be one of these.
const ours: com.Guid = .of("5a554931-7a0e-4d0c-9d2b-6d1f0c2be1a7");

const table = [_]com.Method{
    @ptrCast(&query),
    @ptrCast(&add),
    @ptrCast(&drop),
    @ptrCast(&clone),
    @ptrCast(&compare),
    @ptrCast(&compareEnds),
    @ptrCast(&expand),
    @ptrCast(&findAttribute),
    @ptrCast(&findText),
    @ptrCast(&attribute),
    @ptrCast(&rects),
    @ptrCast(&enclosing),
    @ptrCast(&getText),
    @ptrCast(&move),
    @ptrCast(&moveEnd),
    @ptrCast(&moveEndTo),
    @ptrCast(&select),
    @ptrCast(&refuse),
    @ptrCast(&refuse),
    @ptrCast(&scroll),
    @ptrCast(&children),
};

const Unit = enum(i32) { char, format, word, line, paragraph, page, document, _ };
const End = enum(i32) { from, to, _ };

pub fn create(link: *Bridge.Link, window: u32, node: u64, from: u32, to: u32) error{OutOfMemory}!*Range {
    const r = try com.gpa.create(Range);
    _ = link.refs.fetchAdd(1, .monotonic);
    r.* = .{ .link = link, .window = window, .node = node, .from = from, .to = @max(from, to) };
    return r;
}

pub fn face(r: *Range) *Face {
    return &r.first;
}

fn of(this: *Face) *Range {
    return @fieldParentPtr("first", this);
}

fn query(this: *Face, id: *const com.Guid, out: *?*Face) callconv(.winapi) i32 {
    out.* = null;
    if (!id.eql(com.unknown) and !id.eql(iid) and !id.eql(ours)) return com.no_interface;
    _ = add(this);
    out.* = this;
    return com.ok;
}

fn add(this: *Face) callconv(.winapi) u32 {
    return of(this).refs.fetchAdd(1, .monotonic) + 1;
}

fn drop(this: *Face) callconv(.winapi) u32 {
    const r = of(this);
    const left = r.refs.fetchSub(1, .acq_rel) - 1;
    if (left == 0) {
        r.link.release();
        com.gpa.destroy(r);
    }
    return left;
}

/// Another range given by the system, or null if it is not one of this input. `drop` it.
fn other(r: *const Range, f: ?*Face) ?*Range {
    const that = f orelse return null;
    var out: ?*Face = null;
    const ask: *const fn (*Face, *const com.Guid, *?*Face) callconv(.winapi) i32 = @ptrCast(that.table[0]);
    if (ask(that, &ours, &out) != com.ok) return null;
    const o = of(out.?);
    if (o.window == r.window and o.node == r.node) return o;
    _ = drop(out.?);
    return null;
}

/// The range's input and its text as they are now, and the range within it.
const Here = struct {
    arena: std.heap.ArenaAllocator,
    s: Element.At,
    t: Text,
    from: u32,
    to: u32,

    fn end(h: *const Here) u32 {
        return @intCast(h.t.s.len);
    }

    /// The bytes of the unit byte `at` is in.
    fn around(h: *const Here, unit: Unit, at: u32) [2]u32 {
        return h.t.around(&h.s.w.tree, h.s.n, switch (unit) {
            .char => .char,
            .word => .word,
            .line => .line,
            .paragraph => .paragraph,
            else => return .{ 0, h.end() },
        }, at);
    }

    /// Moves `at` over `count` units, back for less than none; how many it could.
    fn walk(h: *const Here, unit: Unit, at: *u32, count: i32, last: bool) i32 {
        var n: i32 = 0;
        while (n < count) : (n += 1) {
            const next = h.around(unit, at.*)[1];
            if (next <= at.* or (next == h.end() and !last)) break;
            at.* = next;
        }
        while (n > count) : (n -= 1) {
            if (at.* == 0) break;
            at.* = h.around(unit, at.* - 1)[0];
        }
        return n;
    }
};

fn here(r: *const Range) Error!Here {
    const s: Element.At = try .find(r.link, r.window, r.node);
    if (s.n.selection == null) return error.Refused;
    var arena: std.heap.ArenaAllocator = .init(com.gpa);
    errdefer arena.deinit();
    const t: Text = try .of(arena.allocator(), &s.w.tree, s.n);
    const end: u32 = @intCast(t.s.len);
    // The text may have been edited since.
    return .{ .arena = arena, .s = s, .t = t, .from = @min(r.from -| t.base, end), .to = @min(r.to -| t.base, end) };
}

fn clone(this: *Face, out: *?*Face) callconv(.winapi) i32 {
    out.* = null;
    const r = of(this);
    out.* = (create(r.link, r.window, r.node, r.from, r.to) catch |err| return com.code(err)).face();
    return com.ok;
}

fn compare(this: *Face, with: ?*Face, out: *i32) callconv(.winapi) i32 {
    out.* = 0;
    const r = of(this);
    const o = r.other(with) orelse return com.ok;
    defer _ = drop(o.face());
    out.* = @intFromBool(o.from == r.from and o.to == r.to);
    return com.ok;
}

fn endOf(r: *const Range, e: End) u32 {
    return if (e == .from) r.from else r.to;
}

fn compareEnds(this: *Face, mine: End, with: ?*Face, its: End, out: *i32) callconv(.winapi) i32 {
    out.* = 0;
    const r = of(this);
    const o = r.other(with) orelse return com.code(error.Refused);
    defer _ = drop(o.face());
    out.* = switch (std.math.order(r.endOf(mine), o.endOf(its))) {
        .lt => -1,
        .eq => 0,
        .gt => 1,
    };
    return com.ok;
}

fn expand(this: *Face, unit: Unit) callconv(.winapi) i32 {
    const r = of(this);
    var h = r.here() catch |err| return com.code(err);
    defer h.arena.deinit();
    const u = h.around(unit, h.from);
    r.from = h.t.base + u[0];
    r.to = h.t.base + u[1];
    return com.ok;
}

fn findAttribute(_: *Face, _: i32, _: com.Variant, _: i32, out: *?*Face) callconv(.winapi) i32 {
    out.* = null;
    return com.ok;
}

fn findText(this: *Face, what: com.Bstr, backward: i32, any_case: i32, out: *?*Face) callconv(.winapi) i32 {
    out.* = null;
    const r = of(this);
    var h = r.here() catch |err| return com.code(err);
    defer h.arena.deinit();
    const want = std.unicode.utf16LeToUtf8Alloc(h.arena.allocator(), if (what) |s| std.mem.span(s) else return com.ok) catch return com.ok;
    const in = h.t.s[h.from..h.to];
    if (want.len == 0 or want.len > in.len) return com.ok;
    const last = in.len - want.len;
    for (0..last + 1) |n| {
        const i = if (backward != 0) last - n else n;
        const part = in[i..][0..want.len];
        if (!(if (any_case != 0) std.ascii.eqlIgnoreCase(part, want) else std.mem.eql(u8, part, want))) continue;
        const at = h.t.base + h.from + @as(u32, @intCast(i));
        out.* = (create(r.link, r.window, r.node, at, at + @as(u32, @intCast(want.len))) catch |err| return com.code(err)).face();
        return com.ok;
    }
    return com.ok;
}

fn attribute(this: *Face, id: i32, out: *com.Variant) callconv(.winapi) i32 {
    out.* = .{};
    const r = of(this);
    const s = Element.At.find(r.link, r.window, r.node) catch |err| return com.code(err);
    // UIA_IsReadOnlyAttributeId.
    if (id == 40015) {
        out.* = .{ .kind = .boolean, .as = .{ .boolean = if (s.n.can.set_text) 0 else -1 } };
        return com.ok;
    }
    out.kind = .unknown;
    return com.UiaGetReservedNotSupportedValue(&out.as.unknown);
}

/// Where character `i` of a line is, from the left of the window.
fn charAt(n: *const Node, i: usize) ?[2]f32 {
    const run = n.role.text_run;
    if (i >= run.at.len) return null;
    return .{ if (run.rtl) n.bounds.x + n.bounds.w - run.at[i] - run.widths[i] else n.bounds.x + run.at[i], run.widths[i] };
}

fn rects(this: *Face, out: *?*com.Array) callconv(.winapi) i32 {
    out.* = null;
    out.* = lines(of(this)) catch |err| return com.code(err);
    return com.ok;
}

fn lines(r: *const Range) Error!?*com.Array {
    var h = try r.here();
    defer h.arena.deinit();
    var all: std.ArrayList(f64) = .empty;
    for (h.s.n.children) |id| {
        const n = h.s.w.tree.get(id) orelse continue;
        if (n.role != .text_run) continue;
        var byte = n.role.text_run.start -| h.t.base;
        var left: f32 = std.math.inf(f32);
        var right: f32 = -std.math.inf(f32);
        for (n.role.text_run.lengths, 0..) |len, i| {
            defer byte += len;
            if (byte < h.from or byte >= h.to) continue;
            const x = charAt(n, i) orelse continue;
            left = @min(left, x[0]);
            right = @max(right, x[0] + x[1]);
        }
        // Lines scrolled out of the input have no places.
        if (right <= left) continue;
        const b = h.s.onScreen(left, n.bounds.y, right - left, n.bounds.h);
        try all.appendSlice(h.arena.allocator(), &.{ b.left, b.top, b.width, b.height });
    }
    return try com.array(f64, all.items);
}

/// The place in an input's text nearest a point of the window, in bytes of the text shown.
pub fn nearest(tree: *const Tree, input: *const Node, x: f32, y: f32) u32 {
    var best: ?*const Node = null;
    var least = std.math.inf(f32);
    for (input.children) |id| {
        const n = tree.get(id) orelse continue;
        if (n.role != .text_run) continue;
        const off = @max(0, @max(n.bounds.y - y, y - n.bounds.y - n.bounds.h));
        if (off < least) {
            best = n;
            least = off;
        }
    }
    const n = best orelse return 0;
    var byte = n.role.text_run.start;
    for (n.role.text_run.lengths, 0..) |len, i| {
        const at = charAt(n, i) orelse break;
        const middle = at[0] + at[1] / 2;
        if (if (n.role.text_run.rtl) x > middle else x < middle) break;
        // The end of a line is before what ends it.
        if (n.value.len > 0 and n.value[n.value.len - 1] == '\n' and i + 1 == n.role.text_run.lengths.len) break;
        byte += len;
    }
    return byte;
}

fn enclosing(this: *Face, out: *?*Face) callconv(.winapi) i32 {
    out.* = null;
    const r = of(this);
    const s = Element.At.find(r.link, r.window, r.node) catch |err| return com.code(err);
    out.* = s.element(r.node, .simple) catch |err| return com.code(err);
    return com.ok;
}

fn getText(this: *Face, most: i32, out: *com.Bstr) callconv(.winapi) i32 {
    out.* = null;
    var h = of(this).here() catch |err| return com.code(err);
    defer h.arena.deinit();
    const wide = std.unicode.utf8ToUtf16LeAlloc(h.arena.allocator(), h.t.s[h.from..h.to]) catch |err| return com.code(if (err == error.OutOfMemory) error.OutOfMemory else error.Refused);
    const len = if (most < 0) wide.len else @min(wide.len, @as(usize, @intCast(most)));
    out.* = com.SysAllocStringLen(wide.ptr, @intCast(len));
    return if (out.* == null) com.code(error.OutOfMemory) else com.ok;
}

fn move(this: *Face, unit: Unit, count: i32, moved: *i32) callconv(.winapi) i32 {
    moved.* = 0;
    const r = of(this);
    var h = r.here() catch |err| return com.code(err);
    defer h.arena.deinit();
    const caret = h.from == h.to;
    var at = if (caret) h.from else h.around(unit, h.from)[0];
    // One that holds something still does: only a caret goes past the last unit.
    moved.* = h.walk(unit, &at, count, caret);
    r.from = h.t.base + at;
    r.to = if (caret) r.from else h.t.base + h.around(unit, at)[1];
    return com.ok;
}

fn moveEnd(this: *Face, e: End, unit: Unit, count: i32, moved: *i32) callconv(.winapi) i32 {
    moved.* = 0;
    const r = of(this);
    var h = r.here() catch |err| return com.code(err);
    defer h.arena.deinit();
    var at = if (e == .from) h.from else h.to;
    moved.* = h.walk(unit, &at, count, true);
    r.from = h.t.base + h.from;
    r.to = h.t.base + h.to;
    r.put(e, h.t.base + at);
    return com.ok;
}

/// The other end goes along when this one passes it.
fn put(r: *Range, e: End, at: u32) void {
    if (e == .from) {
        r.from = at;
        r.to = @max(r.to, at);
    } else {
        r.to = at;
        r.from = @min(r.from, at);
    }
}

fn moveEndTo(this: *Face, mine: End, with: ?*Face, its: End) callconv(.winapi) i32 {
    const r = of(this);
    const o = r.other(with) orelse return com.code(error.Refused);
    defer _ = drop(o.face());
    r.put(mine, o.endOf(its));
    return com.ok;
}

fn select(this: *Face) callconv(.winapi) i32 {
    const r = of(this);
    var h = r.here() catch |err| return com.code(err);
    defer h.arena.deinit();
    h.s.ask(.{ .select = .{ h.t.base + h.from, h.t.base + h.to } }) catch |err| return com.code(err);
    return com.ok;
}

/// An input has one selection.
fn refuse(_: *Face) callconv(.winapi) i32 {
    return com.code(error.Refused);
}

fn scroll(this: *Face, _: i32) callconv(.winapi) i32 {
    const r = of(this);
    const s = Element.At.find(r.link, r.window, r.node) catch |err| return com.code(err);
    s.ask(.show) catch |err| return com.code(err);
    return com.ok;
}

fn children(_: *Face, out: *?*com.Array) callconv(.winapi) i32 {
    out.* = null;
    out.* = com.array(*Face, &.{}) catch |err| return com.code(err);
    return com.ok;
}
