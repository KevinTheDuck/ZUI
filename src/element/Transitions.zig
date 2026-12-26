//! CSS transitions, per element id: the target values its transitions cover and the ones
//! running. A changed target starts a transition from the value shown now, following
//! css-transitions-1 "Starting of transitions", reversal shortening included.

const std = @import("std");
const anim = @import("anim");
const style = @import("style");
const Animated = style.Animated;
const Prop = Animated.Prop;
const Computed = style.Computed;

const Transitions = @This();

/// An element's values: every one, as a style that adds a transition starts it from the
/// value the style before showed.
const Entry = struct {
    /// The target: the after-change values.
    to: Animated,
    seen: u32,
    /// The style `to` was taken from, and the `epoch` it was from: while nothing runs, the
    /// same style again changes nothing.
    target: ?*const Computed = null,
    epoch: u64 = 0,
    scale: f32 = 1,
    /// Its running transitions, held only while one runs.
    run: ?*Run = null,

    fn running(e: *const Entry) std.EnumSet(Prop) {
        return if (e.run) |r| r.props else .empty;
    }
};

const Run = struct {
    /// The values each running transition started from.
    from: Animated,
    /// The reversing-adjusted start values.
    rev: Animated,
    timing: [Animated.count]anim.Timing = undefined,
    factor: [Animated.count]f32 = @splat(1),
    props: std.EnumSet(Prop) = .empty,
};

entries: std.AutoHashMapUnmanaged(u64, Entry) = .empty,
runs: std.heap.MemoryPool(Run) = .empty,
/// Elements with a transition running after the last `show`s.
running: u32 = 0,
/// Elements with a transition that ran to its end since the frame last told them.
ended: std.ArrayList(u64) = .empty,
/// Changes when computed styles' memory may hold other styles, so one is not known by its
/// address across the change.
epoch: u64 = 0,

pub fn deinit(self: *Transitions, gpa: std.mem.Allocator) void {
    self.entries.deinit(gpa);
    self.runs.deinit(gpa);
    self.ended.deinit(gpa);
}

pub const Shown = struct {
    computed: *Computed,
    /// A layout value is moving, or stopped moving this frame.
    relayout: bool = false,
};

/// What element `gid` shows at `now_ms` for its target style: `target` itself, or a copy
/// from `arena` with its running transitions' values. `index` is the element's place among
/// its siblings, for per-index delays.
pub fn show(
    self: *Transitions,
    gpa: std.mem.Allocator,
    arena: std.mem.Allocator,
    gid: u64,
    target: *Computed,
    index: u32,
    theme: *const style.Theme,
    now_ms: i64,
    gen: u32,
    reduced: bool,
) error{OutOfMemory}!Shown {
    if (target.transitions.len == 0) {
        const kv = self.entries.fetchRemove(gid) orelse return .{ .computed = target };
        defer if (kv.value.run) |r| self.runs.destroy(r);
        return .{ .computed = target, .relayout = layoutRunning(kv.value.running()) };
    }
    const got = try self.entries.getOrPut(gpa, gid);
    const e = got.value_ptr;
    if (got.found_existing and e.run == null and e.target == target and e.epoch == self.epoch) {
        e.seen = gen;
        return .{ .computed = target };
    }
    const after = Animated.of(target);
    if (!got.found_existing) {
        // No before-change style: the first style an element has does not transition, but
        // from its starting style if it has one.
        e.* = .{ .to = after, .seen = gen, .target = target, .epoch = self.epoch, .scale = target.scale };
        const from = target.starting orelse return .{ .computed = target };
        // Not there yet, it starts when it shows.
        if (after.display == .none) return .{ .computed = target };
        e.to = Animated.of(from);
    } else if (target.starting) |from| if (e.run == null and e.to.display == .none and after.display != .none) {
        // Shown again after `display: none`, as for the first time.
        e.to = Animated.of(from);
        e.to.display = .none;
    };
    e.seen = gen;
    e.target = target;
    e.epoch = self.epoch;
    // Rounded to other device pixels, a border is still the same one.
    const rescaled = e.scale != target.scale;
    e.scale = target.scale;
    const was_layout = layoutRunning(e.running());

    var now = e.to;
    if (e.run) |r| {
        var it = r.props.iterator();
        while (it.next()) |p| currentInto(e, r, p, now_ms, &now);
    }

    for (std.enums.values(Prop)) |p| {
        const i = @backingInt(p);
        const timing = if (reduced or (rescaled and p == .border)) null else timingOf(target, p, index, theme, now_ms);
        if (Animated.eql(p, &e.to, &after)) {
            if (e.run) |r| if (timing == null) r.props.remove(p);
            continue;
        }
        const movable = timing != null and Animated.interpolable(p, &now, &after) and !Animated.eql(p, &now, &after);
        if (!movable) {
            if (e.run) |r| r.props.remove(p);
            Animated.copyProp(p, &e.to, &after);
            continue;
        }
        const r = e.run orelse new: {
            const r = try self.runs.create(gpa);
            r.* = .{ .from = e.to, .rev = e.to };
            e.run = r;
            break :new r;
        };
        var t = timing.?;
        if (r.props.contains(p) and Animated.eql(p, &r.rev, &after)) {
            // Going back to where it came from: as long as it took to get here.
            const f = std.math.clamp(@abs(r.timing[i].at(now_ms) * r.factor[i] + 1 - r.factor[i]), 0, 1);
            if (t.delay_ms < 0) t.delay_ms *= f;
            t.ms *= f;
            r.factor[i] = f;
            Animated.copyProp(p, &r.rev, &e.to);
        } else {
            r.factor[i] = 1;
            Animated.copyProp(p, &r.rev, &now);
        }
        Animated.copyProp(p, &r.from, &now);
        Animated.copyProp(p, &e.to, &after);
        r.timing[i] = t;
        r.props.insert(p);
    }

    const r = e.run orelse return .{ .computed = target, .relayout = was_layout };
    var ended = false;
    for (std.enums.values(Prop)) |p| if (r.props.contains(p) and r.timing[@backingInt(p)].done(now_ms)) {
        r.props.remove(p);
        ended = true;
    };
    if (ended) try self.ended.append(gpa, gid);
    const relayout = was_layout or layoutRunning(r.props);
    if (r.props.count() == 0) {
        self.runs.destroy(r);
        e.run = null;
        return .{ .computed = target, .relayout = relayout };
    }

    self.running += 1;
    const shown = try arena.create(Computed);
    shown.* = target.*;
    var cur = e.to;
    var it = r.props.iterator();
    while (it.next()) |p| {
        currentInto(e, r, p, now_ms, &cur);
        try Animated.apply(p, &cur, shown, arena);
    }
    return .{ .computed = shown, .relayout = relayout };
}

/// Whether element `gid` has a transition that still changes at `now_ms`.
pub fn busy(self: *const Transitions, gid: u64, now_ms: i64) bool {
    const r = (self.entries.getPtr(gid) orelse return false).run orelse return false;
    var it = r.props.iterator();
    while (it.next()) |p| if (!r.timing[@backingInt(p)].done(now_ms)) return true;
    return false;
}

/// Whether element `gid` has a transition of its transform still running at `now_ms`.
pub fn movesTransform(self: *const Transitions, gid: u64, now_ms: i64) bool {
    const r = (self.entries.getPtr(gid) orelse return false).run orelse return false;
    return r.props.contains(.transform) and !r.timing[@backingInt(Prop.transform)].done(now_ms);
}

/// Where element `gid`'s running transform transition starts and ends, if one runs.
pub fn transformEnds(self: *const Transitions, gid: u64, now_ms: i64) ?[2]Computed.Transform {
    if (!self.movesTransform(gid, now_ms)) return null;
    const e = self.entries.getPtr(gid).?;
    return .{ e.run.?.from.transform, e.to.transform };
}

/// Starts a new pass over the elements; `show` counts the running ones again.
pub fn begin(self: *Transitions) void {
    self.running = 0;
}

/// Forgets elements not shown since `gen`: removed, or under `display: none`, which cancels
/// their transitions.
pub fn prune(self: *Transitions, gen: u32) void {
    var it = self.entries.iterator();
    while (it.next()) |kv| if (kv.value_ptr.seen != gen) {
        if (kv.value_ptr.run) |r| self.runs.destroy(r);
        self.entries.removeByPtr(kv.key_ptr);
    };
}

fn currentInto(e: *const Entry, r: *const Run, p: Prop, now_ms: i64, out: *Animated) void {
    const t = r.timing[@backingInt(p)];
    if (!t.started(now_ms)) return Animated.copyProp(p, out, &r.from);
    Animated.mix(p, out, &r.from, &e.to, t.at(now_ms));
}

fn layoutRunning(set: std.EnumSet(Prop)) bool {
    var it = set.iterator();
    while (it.next()) |p| if (Animated.affectsLayout(p)) return true;
    return false;
}

/// The timing of the last transition that covers `p`, as CSS takes the last match; null
/// when none does or its combined duration is not positive.
fn timingOf(c: *const Computed, p: Prop, index: u32, theme: *const style.Theme, now_ms: i64) ?anim.Timing {
    var found: ?style.Transition = null;
    for (c.transitions) |t| if (Animated.covers(t.props, p)) {
        found = t;
    };
    const t = found orelse return null;
    const delay = if (c.transition_delay) |d| d else style.Transition.Delay{ .ms = t.delay_ms, .per_index_ms = t.delay_per_index_ms };
    const delay_ms = delay.ms + delay.per_index_ms * @as(f32, @floatFromInt(index));
    if (@max(t.ms, 0) + delay_ms <= 0) return null;
    return .{
        .start_ms = now_ms,
        .delay_ms = delay_ms,
        .ms = t.ms,
        .ease = switch (t.ease) {
            .easing => |x| x,
            .token => |tok| theme.easing(tok),
        },
    };
}

const testing = std.testing;

fn styled(width: f32, ms: f32) Computed {
    var c: Computed = .{ .width = .{ .px = width }, .opacity = 1 };
    c.transitions = if (ms > 0) &.{.{ .props = .{ .width = true, .opacity = true }, .ms = 100, .ease = .{ .easing = .linear } }} else &.{};
    return c;
}

test "a changed target moves from the shown value; the first style does not move" {
    var tr: Transitions = .{};
    defer tr.deinit(testing.allocator);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const theme: style.Theme = .{};

    var s0 = styled(100, 100);
    try testing.expectEqual(&s0, (try tr.show(testing.allocator, a, 1, &s0, 0, &theme, 0, 1, false)).computed);

    var s1 = styled(200, 100);
    var shown = try tr.show(testing.allocator, a, 1, &s1, 0, &theme, 1000, 2, false);
    try testing.expectEqual(@as(f32, 100), shown.computed.width.px);
    try testing.expect(shown.relayout);
    shown = try tr.show(testing.allocator, a, 1, &s1, 0, &theme, 1050, 3, false);
    try testing.expectEqual(@as(f32, 150), shown.computed.width.px);
    try testing.expectEqual(@as(u32, 2), tr.running);

    // Retargeted halfway: from 150 toward 300.
    var s2 = styled(300, 100);
    shown = try tr.show(testing.allocator, a, 1, &s2, 0, &theme, 1050, 4, false);
    try testing.expectEqual(@as(f32, 150), shown.computed.width.px);
    shown = try tr.show(testing.allocator, a, 1, &s2, 0, &theme, 1100, 5, false);
    try testing.expectEqual(@as(f32, 225), shown.computed.width.px);
    shown = try tr.show(testing.allocator, a, 1, &s2, 0, &theme, 1150, 6, false);
    try testing.expectEqual(&s2, shown.computed);
    try testing.expect(shown.relayout);
    // Ended: the entry keeps its values only.
    try testing.expectEqual(@as(?*Run, null), tr.entries.get(1).?.run);

    // Not covered any more: it jumps.
    var s3 = styled(50, 0);
    try testing.expectEqual(&s3, (try tr.show(testing.allocator, a, 1, &s3, 0, &theme, 1200, 7, false)).computed);
}

test "a border rounded to another scale's pixels does not move" {
    var tr: Transitions = .{};
    defer tr.deinit(testing.allocator);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const theme: style.Theme = .{};
    const t: []const style.Transition = &.{.{ .props = .all, .ms = 100 }};
    var before: Computed = .{ .border = .all(1), .transitions = t };
    var after: Computed = .{ .border = .all(0.8), .scale = 1.25, .transitions = t };
    var thick: Computed = .{ .border = .all(4), .scale = 1.25, .transitions = t };
    _ = try tr.show(testing.allocator, arena.allocator(), 1, &before, 0, &theme, 0, 1, false);
    try testing.expectEqual(&after, (try tr.show(testing.allocator, arena.allocator(), 1, &after, 0, &theme, 0, 2, false)).computed);
    _ = try tr.show(testing.allocator, arena.allocator(), 1, &thick, 0, &theme, 0, 3, false);
    try testing.expectEqual(@as(u32, 1), tr.running);
}

test "going back mid-way takes as long as it took to get there, as Chromium does" {
    var tr: Transitions = .{};
    defer tr.deinit(testing.allocator);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const theme: style.Theme = .{};

    var out = styled(0, 100);
    var over = styled(100, 100);
    _ = try tr.show(testing.allocator, a, 1, &out, 0, &theme, 0, 1, false);
    _ = try tr.show(testing.allocator, a, 1, &over, 0, &theme, 0, 2, false);
    // A quarter of the way, the pointer leaves: back to 0 in 25ms, not 100ms.
    var shown = try tr.show(testing.allocator, a, 1, &out, 0, &theme, 25, 3, false);
    try testing.expectEqual(@as(f32, 25), shown.computed.width.px);
    shown = try tr.show(testing.allocator, a, 1, &out, 0, &theme, 35, 4, false);
    try testing.expectApproxEqAbs(@as(f32, 15), shown.computed.width.px, 1e-4);
    shown = try tr.show(testing.allocator, a, 1, &out, 0, &theme, 50, 5, false);
    try testing.expectEqual(&out, shown.computed);
}

test "per-index delays stagger siblings, and pruning forgets elements not shown" {
    var tr: Transitions = .{};
    defer tr.deinit(testing.allocator);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const theme: style.Theme = .{};

    var from: Computed = .{ .opacity = 0 };
    var to: Computed = .{ .opacity = 1 };
    const t: []const style.Transition = &.{.{ .props = .{ .opacity = true }, .ms = 100, .delay_ms = 10, .delay_per_index_ms = 20, .ease = .{ .easing = .linear } }};
    from.transitions = t;
    to.transitions = t;
    for (0..3) |i| _ = try tr.show(testing.allocator, a, i, &from, @intCast(i), &theme, 0, 1, false);
    var at: [3]f32 = undefined;
    for (0..3) |i| _ = try tr.show(testing.allocator, a, i, &to, @intCast(i), &theme, 0, 2, false);
    for (0..3) |i| at[i] = (try tr.show(testing.allocator, a, i, &to, @intCast(i), &theme, 60, 3, false)).computed.opacity;
    try testing.expectEqualSlices(f32, &.{ 0.5, 0.3, 0.1 }, &at);

    tr.begin();
    _ = try tr.show(testing.allocator, a, 0, &to, 0, &theme, 60, 4, false);
    tr.prune(4);
    try testing.expectEqual(@as(u32, 1), tr.entries.count());
}

test "a starting style waits for a box that starts out hidden to show" {
    var tr: Transitions = .{};
    defer tr.deinit(testing.allocator);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const theme: style.Theme = .{};
    var start = styled(100, 100);
    start.opacity = 0;
    var hidden = styled(100, 100);
    hidden.display = .none;
    hidden.starting = &start;
    try testing.expectEqual(&hidden, (try tr.show(testing.allocator, arena.allocator(), 1, &hidden, 0, &theme, 0, 1, false)).computed);
    try testing.expectEqual(@as(u32, 0), tr.running);
    var there = styled(100, 100);
    there.starting = &start;
    try testing.expectEqual(@as(f32, 0), (try tr.show(testing.allocator, arena.allocator(), 1, &there, 0, &theme, 1000, 2, false)).computed.opacity);
    try testing.expectEqual(@as(f32, 0.5), (try tr.show(testing.allocator, arena.allocator(), 1, &there, 0, &theme, 1050, 3, false)).computed.opacity);
}
