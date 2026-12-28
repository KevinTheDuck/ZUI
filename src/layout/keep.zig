//! Layouts that outlive the boxes they were made for. A view that renders again makes its boxes
//! anew, most of them as they were: such a box takes the layout of the one like it before, and
//! only what changed and the boxes around that are laid out.
//!
//! Boxes are told apart by their `sign`: a hash of all that their layout comes from but the room
//! they get, which the layouts a node remembers are kept by.

const std = @import("std");
const style = @import("style");
const Tree = @import("Tree.zig");

const NodeId = Tree.NodeId;
const Hasher = style.deep_hash.Hasher;

/// The boxes to take layouts from, by sign.
pub const Known = std.HashMapUnmanaged(u128, NodeId, struct {
    pub fn hash(_: @This(), sign_of: u128) u64 {
        return @truncate(sign_of);
    }
    pub fn eql(_: @This(), a: u128, b: u128) bool {
        return a == b;
    }
}, std.hash_map.default_max_load_percentage);

/// Signs `id`, once its children are set and signed, right after the last box in it was added.
/// `own` is of its style, its content and the `display` of the box around it. Null for a box
/// whose size may change without its being made again, which leaves it and those around it
/// without one.
pub fn sign(t: *Tree, id: NodeId, own: ?Hasher) void {
    const signs = t.nodes.items(.sign);
    t.nodes.items(.span)[id] = @intCast(t.nodes.len - id);
    signs[id] = 0;
    var h = own orelse return;
    for (t.childrenOf(id)) |k| {
        if (signs[k] == 0) return;
        h.word(@truncate(signs[k]));
        h.word(@truncate(signs[k] >> 64));
    }
    signs[id] = h.final128();
}

/// Gives the boxes in `now` the layouts of those like them in `was`, of the tree `from`, which
/// may be `t` itself. Both trees must be laid out with the same fonts and scale.
pub fn keep(t: *Tree, from: *const Tree, was: NodeId, now: NodeId) error{OutOfMemory}!void {
    if (take(t, from, was, now)) return;
    t.known.clearRetainingCapacity();
    try learn(t, from, was);
    find(t, from, now);
}

fn learn(t: *Tree, from: *const Tree, id: NodeId) error{OutOfMemory}!void {
    const s = from.nodes.items(.sign)[id];
    if (s != 0 and !from.nodes.items(.dirty)[id]) try t.known.put(t.gpa, s, id);
    for (from.childrenOf(id)) |k| try learn(t, from, k);
}

fn find(t: *Tree, from: *const Tree, id: NodeId) void {
    for (t.childrenOf(id)) |k| {
        if (t.known.get(t.nodes.items(.sign)[k])) |like| if (take(t, from, like, k)) continue;
        find(t, from, k);
    }
}

/// Whether `now` is as `was`. Boxes of one sign have the same boxes in them, in one run of nodes
/// from their own, as styling adds a box before what is in it.
fn take(t: *Tree, from: *const Tree, was: NodeId, now: NodeId) bool {
    const s = t.nodes.items(.sign)[now];
    const n = t.nodes.items(.span)[now];
    if (s == 0 or s != from.nodes.items(.sign)[was] or n != from.nodes.items(.span)[was]) return false;
    const old = from.nodes.slice();
    const new = t.nodes.slice();
    inline for (.{ .rect, .content, .reach, .baseline, .last_baseline, .margins, .static, .cached, .cache_next, .placed, .based, .base_next, .dirty, .has_abs }) |field|
        @memcpy(new.items(field)[now..][0..n], old.items(field)[was..][0..n]);
    for (old.items(.cached)[was..][0..n], old.items(.based)[was..][0..n], was.., now..) |cached, based, a, b| {
        @memcpy(new.items(.cache)[b][0..cached], old.items(.cache)[a][0..cached]);
        @memcpy(new.items(.bases)[b][0..based], old.items(.bases)[a][0..based]);
    }
    return true;
}

const testing = std.testing;
const Computed = style.Computed;

const Leaf = struct {
    calls: u32 = 0,
    w: f32,

    fn measure(ctx: *anyopaque, _: ?*const anyopaque, known: [2]?f32, _: [2]Tree.Avail) Tree.Error![2]f32 {
        const self: *Leaf = @ptrCast(@alignCast(ctx));
        self.calls += 1;
        return .{ known[0] orelse self.w, known[1] orelse 20 };
    }

    fn add(self: *Leaf, t: *Tree, s: *const Computed) !NodeId {
        const id = try t.add(s, .{ .ctx = self, .f = measure });
        var h: Hasher = .init(1);
        h.word(@as(u32, @bitCast(self.w)));
        sign(t, id, h);
        return id;
    }
};

const col: Computed = .{ .display = .flex, .flex_direction = .column, .padding = .{ .top = Tree.px(5), .right = .zero, .bottom = .zero, .left = .zero } };
const row: Computed = .{ .display = .flex, .padding = .{ .top = .zero, .right = .zero, .bottom = .zero, .left = Tree.px(3) } };
const plain: Computed = .{};
const wide: Computed = .{ .min_width = Tree.px(90) };

/// A column of rows, with a leaf in each.
fn rows(t: *Tree, leaves: []Leaf) !NodeId {
    const root = try t.add(&col, null);
    var kids: [8]NodeId = undefined;
    for (leaves, kids[0..leaves.len]) |*l, *id| {
        id.* = try t.add(&row, null);
        const leaf = try l.add(t, &plain);
        try t.setChildren(id.*, &.{leaf});
        sign(t, id.*, .init(2));
    }
    try t.setChildren(root, kids[0..leaves.len]);
    sign(t, root, .init(3));
    return root;
}

test "boxes like those before keep their layouts, wherever they are now" {
    var was: Tree = .init(testing.allocator);
    defer was.deinit();
    var now: Tree = .init(testing.allocator);
    defer now.deinit();
    var old = [_]Leaf{ .{ .w = 10 }, .{ .w = 20 }, .{ .w = 30 } };
    const a = try rows(&was, &old);
    try was.compute(a, .{ 300, 200 }, null);

    // The same again: nothing is measured.
    var same = [_]Leaf{ .{ .w = 10 }, .{ .w = 20 }, .{ .w = 30 } };
    const b = try rows(&now, &same);
    try keep(&now, &was, a, b);
    try now.compute(b, .{ 300, 200 }, null);
    for (same) |l| try testing.expectEqual(0, l.calls);
    for (0..now.nodeCount()) |i| try testing.expectEqualDeep(was.rect(@intCast(i)), now.rect(@intCast(i)));

    // One more in front, one changed: only they are measured, and all are in their new places.
    now.reset();
    var more = [_]Leaf{ .{ .w = 5 }, .{ .w = 10 }, .{ .w = 25 }, .{ .w = 30 } };
    const c = try rows(&now, &more);
    try keep(&now, &was, a, c);
    try now.compute(c, .{ 300, 200 }, null);
    for (more, [_]bool{ true, false, true, false }) |l, measured| try testing.expectEqual(measured, l.calls > 0);
    for (now.childrenOf(c), 0..) |r, i| {
        try Tree.expectRect(&now, r, 0, 5 + 20 * @as(f32, @floatFromInt(i)), 300, 20);
        try Tree.expectRect(&now, now.childrenOf(r)[0], 3, 0, more[i].w, 20);
    }
}

test "what changed in place is not taken" {
    var was: Tree = .init(testing.allocator);
    defer was.deinit();
    var now: Tree = .init(testing.allocator);
    defer now.deinit();
    var old = [_]Leaf{ .{ .w = 10 }, .{ .w = 20 } };
    const a = try rows(&was, &old);
    try was.compute(a, .{ 300, 200 }, null);
    const leaf = was.childrenOf(was.childrenOf(a)[0])[0];
    was.setStyle(leaf, &wide);
    was.markDirty(leaf);
    try was.compute(a, .{ 300, 200 }, null);
    try testing.expectEqual(90, was.rect(leaf).w);

    var new = [_]Leaf{ .{ .w = 10 }, .{ .w = 20 } };
    const b = try rows(&now, &new);
    try keep(&now, &was, a, b);
    try now.compute(b, .{ 300, 200 }, null);
    try testing.expectEqual(10, now.rect(now.childrenOf(now.childrenOf(b)[0])[0]).w);
    try testing.expect(new[0].calls > 0);
    try testing.expectEqual(0, new[1].calls);
}
