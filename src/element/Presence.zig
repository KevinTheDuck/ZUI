//! Boxes that leave. When a parent's new tree no longer has a child whose `leave` style is
//! set, the frame keeps showing the old child in its place with that style laid over it,
//! until its animations and transitions end, as Vue's `<Transition>` and Framer Motion's
//! `AnimatePresence` do. The memory of the view the child came from is held while it leaves,
//! so its tree stays valid; a leaving box takes no pointer events or focus. Its descendants
//! with a leave style of their own play it too, and it stays until all of them are done.
//!
//! A parent with `presence = .out_in` holds back its entering children until the leaving
//! ones are gone, for one view swapped for another.

const std = @import("std");
const style = @import("style");
const Element = @import("Element.zig");

const Presence = @This();

/// What keeps a view's tree memory alive, from `Frame.Views.hold`.
pub const Hold = struct {
    ptr: *anyopaque,
    ctx: *anyopaque,
    drop: *const fn (ctx: *anyopaque, ptr: *anyopaque) void,

    fn release(h: Hold) void {
        h.drop(h.ctx, h.ptr);
    }
};

/// A child of a parent this pass: the box, the key and index its id comes from, and the
/// view whose memory it lives in.
pub const Child = struct {
    el: *Element,
    key: Element.Key = .none,
    index: u32,
    view: u64 = 0,
    gid: u64 = 0,
    leaving: bool = false,
};

const Kid = struct {
    child: Child,
    /// The sibling before it, 0 for the first: where it stays while it leaves.
    after: u64,
    hold: ?Hold,
};

const Leaver = struct {
    kid: Kid,
    /// The box and its descendants with leave styles, their classes with those laid over
    /// them owned here; the box's first, with `inert` last.
    parts: std.ArrayList(Part) = .empty,
    /// When it started leaving: only motion started since keeps it.
    since_ms: i64,
};

const Part = struct { gid: u64, class: []const *const style.Style };

const Parent = struct {
    kids: std.ArrayList(Kid) = .empty,
    leavers: std.ArrayList(Leaver) = .empty,
    /// The children shown last pass, by id, so `out_in` knows the entering ones.
    shown: std.ArrayList(u64) = .empty,
    seen: u32,

    fn deinit(p: *Parent, gpa: std.mem.Allocator) void {
        for (p.kids.items) |k| if (k.hold) |h| h.release();
        for (p.leavers.items) |*l| finish(gpa, l);
        p.kids.deinit(gpa);
        p.leavers.deinit(gpa);
        p.shown.deinit(gpa);
    }
};

const inert: style.Style = .{ .name = "leaving", .pointer_events = false };

/// Parents with children that can leave, or leaving, by id.
parents: std.AutoHashMapUnmanaged(u64, Parent) = .empty,
/// Boxes leaving after the last pass.
leaving: u32 = 0,

pub fn deinit(self: *Presence, gpa: std.mem.Allocator) void {
    var it = self.parents.valueIterator();
    while (it.next()) |p| p.deinit(gpa);
    self.parents.deinit(gpa);
}

pub fn begin(self: *Presence) void {
    self.leaving = 0;
}

/// Lets go of the parents not arranged since `gen`: their leaving children go with them.
pub fn prune(self: *Presence, gpa: std.mem.Allocator, gen: u32) void {
    var it = self.parents.iterator();
    while (it.next()) |kv| if (kv.value_ptr.seen != gen) {
        kv.value_ptr.deinit(gpa);
        self.parents.removeByPtr(kv.key_ptr);
    };
}

/// Reaches view memory to hold, and whether a leaving box still moves.
pub const Hooks = struct {
    ctx: *anyopaque,
    hold: *const fn (ctx: *anyopaque, view: u64) ?Hold,
    /// Whether the box has an animation started at `since_ms` or later, or a transition,
    /// that still changes.
    busy: *const fn (ctx: *anyopaque, gid: u64, since_ms: i64) bool,
};

/// The children `parent` shows this pass: `children` (their `gid`s set), less the entering
/// ones an `out_in` parent holds back, with the leaving ones in their places. Returns
/// `children` itself when that is all.
pub fn arrange(
    self: *Presence,
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    parent: *const Element,
    children: []Child,
    hooks: Hooks,
    now_ms: i64,
    gen: u32,
) error{OutOfMemory}![]Child {
    const wanted = for (children) |c| {
        if (c.el.leave != null) break true;
    } else parent.presence != .sync;
    const p = self.parents.getPtr(parent.gid) orelse blk: {
        if (!wanted) return children;
        const got = try self.parents.getOrPut(gpa, parent.gid);
        got.value_ptr.* = .{ .seen = gen };
        break :blk got.value_ptr;
    };
    p.seen = gen;

    // Leaving ones that came back, or are done, go.
    var i: usize = 0;
    while (i < p.leavers.items.len) {
        const l = &p.leavers.items[i];
        const busy = for (l.parts.items) |part| {
            if (hooks.busy(hooks.ctx, part.gid, l.since_ms)) break true;
        } else false;
        if (has(children, l.kid.child.gid) or !busy) {
            finish(gpa, l);
            _ = p.leavers.orderedRemove(i);
        } else i += 1;
    }
    // Children gone since last pass start leaving, if they have a leave style.
    for (p.kids.items) |k| {
        if (has(children, k.child.gid)) {
            if (k.hold) |h| h.release();
            continue;
        }
        const leave = k.child.el.leave orelse {
            if (k.hold) |h| h.release();
            continue;
        };
        var l: Leaver = .{ .kid = k, .since_ms = now_ms };
        errdefer finish(gpa, &l);
        try lay(gpa, &l, k.child.el, k.child.gid, leave, true);
        try p.leavers.append(gpa, l);
    }
    p.kids.clearRetainingCapacity();

    // An `out_in` parent shows no new child while others leave.
    var kept: []Child = children;
    if (parent.presence == .out_in and p.leavers.items.len > 0) {
        var n: usize = 0;
        kept = try arena.alloc(Child, children.len);
        for (children) |c| if (std.mem.indexOfScalar(u64, p.shown.items, c.gid) != null) {
            kept[n] = c;
            n += 1;
        };
        kept = kept[0..n];
    }
    p.shown.clearRetainingCapacity();
    var before: u64 = 0;
    for (kept) |c| {
        try p.shown.append(gpa, c.gid);
        if (c.el.leave != null) try p.kids.append(gpa, .{ .child = c, .after = before, .hold = hooks.hold(hooks.ctx, c.view) });
        before = c.gid;
    }
    self.leaving += @intCast(p.leavers.items.len);

    if (p.leavers.items.len == 0) {
        if (p.kids.items.len == 0 and parent.presence == .sync) {
            p.deinit(gpa);
            _ = self.parents.remove(parent.gid);
        }
        return kept;
    }
    var out: std.ArrayList(Child) = try .initCapacity(arena, kept.len + p.leavers.items.len);
    out.appendSliceAssumeCapacity(kept);
    for (p.leavers.items) |l| {
        var c = l.kid.child;
        c.leaving = true;
        const at = for (out.items, 0..) |o, j| {
            if (o.gid == l.kid.after) break j + 1;
        } else if (l.kid.after == 0) 0 else @min(c.index, out.items.len);
        out.insertAssumeCapacity(at, c);
    }
    return out.items;
}

/// Whether a leaving box is done, so the next pass takes it away.
pub fn anyDone(self: *const Presence, hooks: Hooks) bool {
    var it = self.parents.valueIterator();
    while (it.next()) |p| for (p.leavers.items) |l| {
        const busy = for (l.parts.items) |part| {
            if (hooks.busy(hooks.ctx, part.gid, l.since_ms)) break true;
        } else false;
        if (!busy) return true;
    };
    return false;
}

fn has(children: []const Child, gid: u64) bool {
    for (children) |c| if (c.gid == gid) return true;
    return false;
}

fn finish(gpa: std.mem.Allocator, l: *Leaver) void {
    if (l.kid.hold) |h| h.release();
    for (l.parts.items) |part| gpa.free(part.class);
    l.parts.deinit(gpa);
}

/// Lays `leave` (and `inert`, for the leaving box itself) over `el`, and the descendants' own
/// leave styles over them; takes focus from all. Views inside show nothing while it leaves.
fn lay(gpa: std.mem.Allocator, l: *Leaver, el: *Element, gid: u64, leave: ?*const style.Style, root: bool) error{OutOfMemory}!void {
    el.focus = .none;
    if (leave) |s| {
        const extra: usize = if (root) 2 else 1;
        const class = try gpa.alloc(*const style.Style, el.class.len + extra);
        errdefer gpa.free(class);
        @memcpy(class[0..el.class.len], el.class);
        class[el.class.len] = s;
        if (root) class[el.class.len + 1] = &inert;
        try l.parts.append(gpa, .{ .gid = gid, .class = class });
        el.class = class;
        el.styled = false;
    }
    var c = el.first;
    while (c) |e| : (c = e.next) if (e.kind != .view) try lay(gpa, l, e, e.gid, e.leave, false);
}
