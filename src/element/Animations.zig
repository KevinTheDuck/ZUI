//! CSS animations, per element id: when each of a box's animations started, and the values
//! their keyframes give it now, laid over the box's own (css-animations-1).

const std = @import("std");
const style = @import("style");
const Animated = style.Animated;
const Prop = Animated.Prop;
const Computed = style.Computed;
const Animation = style.Style.Animation;
const Keyframe = style.Style.Keyframe;

const Animations = @This();

pub const max_per_box = 8;

const Started = struct {
    /// An animation is the same one while its keyframes are, by content, as CSS matches by
    /// name: keyframes built again each render, or copied, keep playing.
    id: u64,
    start_ms: i64,
    /// When its delay and active phase are over; infinite for endless iterations.
    end_ms: f64 = 0,
    /// Whether its keyframes move the box's transform.
    transform: bool = false,
    /// Whether `ended` has it.
    ended: bool = false,
};

/// An animation that played to its end, for `on_animation_end`.
pub const Ended = struct { gid: u64, index: u32 };

const Entry = struct {
    started: [max_per_box]Started = undefined,
    n: u8 = 0,
    seen: u32,
    /// A layout value was animated last frame, so stopping needs a relayout.
    layout: bool = false,
};

/// Keyframes computed against a box's style, kept while a box shows them, as computing them
/// every frame is most of what an animation costs.
const Resolved = struct {
    arena: std.heap.ArenaAllocator,
    frames: []Animated,
    sets: []std.EnumSet(Prop),
    seen: u32,
};

entries: std.AutoHashMapUnmanaged(u64, Entry) = .empty,
resolved: std.AutoHashMapUnmanaged(u64, Resolved) = .empty,
/// Keyframes' content ids by address and count, for `epoch`: memory keyframes live in is not used for
/// others until styles' memory is reset, which changes the epoch.
ids: std.AutoHashMapUnmanaged([2]usize, u64) = .empty,
ids_epoch: u64 = 0,
/// Boxes with an animation still to play after the last `show`s.
running: u32 = 0,
/// Animations that ended since the frame last told their boxes.
ended: std.ArrayList(Ended) = .empty,
/// Changes when keyframes may compute to other values for the same box style: a theme edited
/// in place, or styles' memory used again.
epoch: u64 = 0,

pub fn deinit(self: *Animations, gpa: std.mem.Allocator) void {
    self.entries.deinit(gpa);
    self.ids.deinit(gpa);
    self.ended.deinit(gpa);
    var it = self.resolved.valueIterator();
    while (it.next()) |r| r.arena.deinit();
    self.resolved.deinit(gpa);
}

pub fn begin(self: *Animations) void {
    self.running = 0;
}

/// The content id of `a`'s keyframes.
fn idOf(self: *Animations, gpa: std.mem.Allocator, a: Animation) error{OutOfMemory}!u64 {
    if (self.ids_epoch != self.epoch) {
        self.ids.clearRetainingCapacity();
        self.ids_epoch = self.epoch;
    }
    const got = try self.ids.getOrPut(gpa, .{ @intFromPtr(a.keyframes.ptr), a.keyframes.len });
    if (!got.found_existing) got.value_ptr.* = style.deep_hash.of(a.keyframes);
    return got.value_ptr.*;
}

pub fn prune(self: *Animations, gen: u32) void {
    var it = self.entries.iterator();
    while (it.next()) |kv| if (kv.value_ptr.seen != gen) self.entries.removeByPtr(kv.key_ptr);
    var rit = self.resolved.iterator();
    while (rit.next()) |kv| if (kv.value_ptr.seen != gen) {
        kv.value_ptr.arena.deinit();
        self.resolved.removeByPtr(kv.key_ptr);
    };
}

pub const Shown = struct {
    computed: *Computed,
    relayout: bool = false,
};

/// What box `gid` shows at `now_ms`: `base` (its style, transitions applied) or a copy from
/// `cx.arena` with its animations' values. `reduced` plays every animation once, instantly,
/// as the usual `prefers-reduced-motion` rule does.
pub fn show(
    self: *Animations,
    gpa: std.mem.Allocator,
    gid: u64,
    base: *Computed,
    index: u32,
    cx: Computed.Context,
    now_ms: i64,
    gen: u32,
    reduced: bool,
) error{OutOfMemory}!Shown {
    const list = base.animations;
    if (list.len == 0) {
        if (self.entries.fetchRemove(gid)) |_| return .{ .computed = base, .relayout = true };
        return .{ .computed = base };
    }
    const got = try self.entries.getOrPut(gpa, gid);
    const e = got.value_ptr;
    if (!got.found_existing) e.* = .{ .seen = gen };
    e.seen = gen;

    // Keep the start of those still listed; start the new ones now.
    var next: [max_per_box]Started = undefined;
    const n = @min(list.len, max_per_box);
    // Each kept once: the same keyframes listed twice are two animations.
    var claimed: [max_per_box]bool = @splat(false);
    for (list[0..n], 0..) |a, i| {
        const id = try self.idOf(gpa, a);
        next[i] = .{ .id = id, .start_ms = now_ms };
        const kept = for (e.started[0..e.n], claimed[0..e.n]) |s, *c| {
            if (s.id == id and !c.*) {
                c.* = true;
                break s;
            }
        } else null;
        if (kept) |s| {
            next[i].start_ms = s.start_ms;
            next[i].transform = s.transform;
            next[i].ended = s.ended;
        } else for (a.keyframes) |k| {
            if (k.style.transform != null) next[i].transform = true;
        }
    }
    for (list[0..n], next[0..n]) |a, *s| s.end_ms = @as(f64, @floatFromInt(s.start_ms)) + activeEnd(a, base.animation_delay, index, reduced);
    e.started = next;
    e.n = @intCast(n);

    var shown: ?*Computed = null;
    var relayout = false;
    var playing = false;
    for (list[0..n], e.started[0..n], 0..) |a, *s, i| {
        const at = progress(a, base.animation_delay, index, now_ms - s.start_ms, reduced);
        if (at.playing) playing = true;
        if (!at.playing and !s.ended) {
            s.ended = true;
            try self.ended.append(gpa, .{ .gid = gid, .index = @intCast(i) });
        }
        if (!at.effect) continue;
        const out = shown orelse blk: {
            const c = try cx.arena.create(Computed);
            c.* = base.*;
            shown = c;
            break :blk c;
        };
        if (try self.apply(gpa, gen, a, at.p, base, out, cx)) relayout = true;
    }
    if (playing) self.running += 1;
    defer e.layout = relayout;
    return .{ .computed = shown orelse base, .relayout = relayout or e.layout };
}

/// Whether box `gid` has an animation started at `since_ms` or later that still changes at
/// `now_ms`.
pub fn busy(self: *const Animations, gid: u64, now_ms: i64, since_ms: i64) bool {
    const e = self.entries.getPtr(gid) orelse return false;
    for (e.started[0..e.n]) |s| if (s.start_ms >= since_ms and s.end_ms > @as(f64, @floatFromInt(now_ms))) return true;
    return false;
}

/// Whether box `gid` has an animation of its transform still playing at `now_ms`.
pub fn movesTransform(self: *const Animations, gid: u64, now_ms: i64) bool {
    const e = self.entries.getPtr(gid) orelse return false;
    for (e.started[0..e.n]) |s| if (s.transform and s.end_ms > @as(f64, @floatFromInt(now_ms))) return true;
    return false;
}

/// From the start to the end of the active phase.
fn activeEnd(a: Animation, delay: ?Animation.Delay, index: u32, reduced: bool) f64 {
    if (reduced) return 0;
    const d = delay orelse Animation.Delay{ .ms = a.delay_ms, .per_index_ms = a.delay_per_index_ms };
    const active: f64 = if (a.ms <= 0) 0 else @as(f64, a.ms) * @max(a.iterations, 0);
    return d.ms + d.per_index_ms * @as(f64, @floatFromInt(index)) + active;
}

const Progress = struct {
    /// Through the keyframes, direction applied: 0 is the first frame.
    p: f32,
    /// Still to change: in its delay or active phase.
    playing: bool,
    /// False before the delay ends without a backwards fill, and after the end without a
    /// forwards fill.
    effect: bool = true,
};

/// Where animation `a` is `t_ms` after it started.
fn progress(a: Animation, delay: ?Animation.Delay, index: u32, t_ms: i64, reduced: bool) Progress {
    const d = delay orelse Animation.Delay{ .ms = a.delay_ms, .per_index_ms = a.delay_per_index_ms };
    const ms: f32 = if (reduced) 0 else @max(a.ms, 0);
    const iterations: f32 = if (reduced) 1 else @max(a.iterations, 0);
    const start = if (reduced) 0 else d.ms + d.per_index_ms * @as(f32, @floatFromInt(index));
    const t = @as(f32, @floatFromInt(t_ms)) - start;
    const backwards = a.fill == .backwards or a.fill == .both;
    const forwards = a.fill == .forwards or a.fill == .both;
    if (t < 0) {
        if (!backwards) return .{ .p = 0, .playing = true, .effect = false };
        return .{ .p = directed(a.direction, 0, 0), .playing = true };
    }
    const active = if (ms <= 0) 0 else ms * iterations;
    if (t >= active) {
        if (!forwards) return .{ .p = 0, .playing = false, .effect = false };
        // The end of the last iteration, or where a fractional count stops; none is its start.
        if (iterations <= 0) return .{ .p = directed(a.direction, 0, 0), .playing = false };
        const whole = @floor(iterations);
        const frac = iterations - whole;
        const it = if (frac == 0) @max(whole - 1, 0) else whole;
        return .{ .p = directed(a.direction, it, if (frac == 0) 1 else frac), .playing = false };
    }
    const it = @floor(t / ms);
    return .{ .p = directed(a.direction, it, (t - it * ms) / ms), .playing = true };
}

fn directed(dir: Animation.Direction, iteration: f32, p: f32) f32 {
    const odd = @mod(iteration, 2) == 1;
    return switch (dir) {
        .normal => p,
        .reverse => 1 - p,
        .alternate => if (odd) 1 - p else p,
        .alternate_reverse => if (odd) p else 1 - p,
    };
}

/// The keyframes of `a` computed against `base`, kept from an earlier frame when nothing
/// they depend on changed.
fn resolve(self: *Animations, gpa: std.mem.Allocator, gen: u32, a: Animation, base: *const Computed, cx: Computed.Context) error{OutOfMemory}!*const Resolved {
    var h = std.hash.Wyhash.init(self.epoch);
    const id = try self.idOf(gpa, a);
    const inh = base.inheritedHash();
    const theme_addr = @intFromPtr(cx.theme);
    const vp = [2]f32{ if (cx.viewport[0] == 0) 0 else cx.viewport[0], if (cx.viewport[1] == 0) 0 else cx.viewport[1] };
    const rfs: f32 = if (cx.root_font_size == 0) 0 else cx.root_font_size;
    h.update(std.mem.asBytes(&id));
    h.update(std.mem.asBytes(&inh));
    h.update(std.mem.asBytes(&theme_addr));
    h.update(std.mem.asBytes(&vp));
    h.update(std.mem.asBytes(&rfs));
    const got = try self.resolved.getOrPut(gpa, h.final());
    if (got.found_existing) {
        got.value_ptr.seen = gen;
        return got.value_ptr;
    }
    var arena: std.heap.ArenaAllocator = .init(gpa);
    errdefer {
        arena.deinit();
        self.resolved.removeByPtr(got.key_ptr);
    }
    const kf = a.keyframes[0..@min(a.keyframes.len, 16)];
    const frames = try arena.allocator().alloc(Animated, kf.len);
    const sets = try arena.allocator().alloc(std.EnumSet(Prop), kf.len);
    var kcx = cx;
    kcx.arena = arena.allocator();
    for (kf, frames, sets) |k, *f, *set| {
        set.* = Animated.specified(&k.style);
        // Computed against the box itself, so em, `currentColor` and inherited values are its own.
        const c = try Computed.compute(&k.style, base, kcx);
        f.* = Animated.of(&c);
    }
    got.value_ptr.* = .{ .arena = arena, .frames = frames, .sets = sets, .seen = gen };
    return got.value_ptr;
}

/// Lays the values of `a` at `p` over `out`; whether one of them is a layout value.
fn apply(self: *Animations, gpa: std.mem.Allocator, gen: u32, a: Animation, p: f32, base: *const Computed, out: *Computed, cx: Computed.Context) error{OutOfMemory}!bool {
    const own = Animated.of(base);
    const r = try self.resolve(gpa, gen, a, base, cx);
    const frames = r.frames;
    const sets = r.sets;
    const kf = a.keyframes[0..frames.len];
    var animated: std.EnumSet(Prop) = .empty;
    for (sets) |set| animated.setUnion(set);
    var now = own;
    var layout = false;
    var it = animated.iterator();
    while (it.next()) |prop| {
        // The frames that set this property, with the box's own value at 0 and 1 if none does.
        var lo: struct { at: f32, v: *const Animated, ease: style.EaseRef } = .{ .at = 0, .v = &own, .ease = a.ease };
        var hi: struct { at: f32, v: *const Animated } = .{ .at = 1, .v = &own };
        var found_hi = false;
        for (kf, 0..) |k, i| if (sets[i].contains(prop)) {
            // In any order, as CSS takes them; of two at one place the later wins.
            if (k.at <= p) {
                if (k.at >= lo.at) lo = .{ .at = k.at, .v = &frames[i], .ease = k.ease orelse a.ease };
            } else if (!found_hi or k.at < hi.at) {
                hi = .{ .at = k.at, .v = &frames[i] };
                found_hi = true;
            }
        };
        if (!found_hi and lo.at >= 1) {
            Animated.copyProp(prop, &now, lo.v);
        } else {
            const span = hi.at - lo.at;
            const local = if (span <= 0) 1 else (p - lo.at) / span;
            const ease = switch (lo.ease) {
                .easing => |x| x,
                .token => |tok| cx.theme.easing(tok),
            };
            if (Animated.interpolable(prop, lo.v, hi.v))
                Animated.mix(prop, &now, lo.v, hi.v, ease.apply(local))
            else
                Animated.copyProp(prop, &now, if (local < 0.5) lo.v else hi.v);
        }
        try Animated.apply(prop, &now, out, cx.arena);
        if (Animated.affectsLayout(prop)) layout = true;
    }
    return layout;
}

const testing = std.testing;

const rise = [_]Keyframe{
    .{ .at = 0, .style = .{ .opacity = 0, .transform = .translate(.zero, .px(8)) } },
    .{ .at = 1, .style = .{ .opacity = 1, .transform = .identity } },
};
const shake = [_]Keyframe{
    .{ .at = 0.25, .style = .{ .transform = .translate(.px(-4), .zero) } },
    .{ .at = 0.75, .style = .{ .transform = .translate(.px(4), .zero) } },
};

fn showAt(a: *Animations, arena: std.mem.Allocator, base: *Computed, index: u32, now: i64, reduced: bool) !*Computed {
    const theme: style.Theme = .{};
    const cx: Computed.Context = .{ .theme = &theme, .arena = arena, .viewport = .{ 100, 100 } };
    return (try a.show(testing.allocator, 1, base, index, cx, now, 1, reduced)).computed;
}

test "an animation starts with the box, fills both ways and keeps its start while listed" {
    var a: Animations = .{};
    defer a.deinit(testing.allocator);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    var base: Computed = .{};
    base.animations = &.{.{ .keyframes = &rise, .ms = 100, .delay_ms = 20, .ease = .{ .easing = .linear }, .fill = .both }};

    try testing.expectEqual(@as(f32, 0), (try showAt(&a, al, &base, 0, 1000, false)).opacity);
    try testing.expectEqual(@as(f32, 8), (try showAt(&a, al, &base, 0, 1010, false)).transform.y.px);
    var c = try showAt(&a, al, &base, 0, 1070, false);
    try testing.expectEqual(@as(f32, 0.5), c.opacity);
    try testing.expectEqual(@as(f32, 4), c.transform.y.px);
    try testing.expectEqual(@as(u32, 3), a.running);
    a.begin();
    c = try showAt(&a, al, &base, 0, 1200, false);
    try testing.expectEqual(@as(f32, 1), c.opacity);
    try testing.expectEqual(@as(u32, 0), a.running);

    // Without a forwards fill, the box shows its own values once it ends.
    base.animations = &.{.{ .keyframes = &rise, .ms = 100, .ease = .{ .easing = .linear } }};
    try testing.expectEqual(&base, try showAt(&a, al, &base, 0, 1200, false));
}

test "keyframes made again at another address are the same animation, which keeps playing" {
    var a: Animations = .{};
    defer a.deinit(testing.allocator);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    var base: Computed = .{};
    // As a render builds them: a fresh copy each time, the same content.
    const first = try al.dupe(Keyframe, &rise);
    base.animations = &.{.{ .keyframes = first, .ms = 100, .ease = .{ .easing = .linear } }};
    _ = try showAt(&a, al, &base, 0, 1000, false);
    const again = try al.dupe(Keyframe, &rise);
    base.animations = &.{.{ .keyframes = again, .ms = 100, .ease = .{ .easing = .linear } }};
    try testing.expectEqual(@as(f32, 0.5), (try showAt(&a, al, &base, 0, 1050, false)).opacity);
    // Other keyframes are another animation, which starts over.
    var other = try al.dupe(Keyframe, &rise);
    other[1].style.opacity = 0.8;
    base.animations = &.{.{ .keyframes = other, .ms = 100, .ease = .{ .easing = .linear } }};
    try testing.expectEqual(@as(f32, 0), (try showAt(&a, al, &base, 0, 1060, false)).opacity);
}

test "keyframes computed once follow the box's style when it changes in place" {
    var a: Animations = .{};
    defer a.deinit(testing.allocator);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    const drop = [_]Keyframe{.{ .at = 1, .style = .{ .transform = .translate(.zero, .em(1)) } }};
    var base: Computed = .{};
    base.font_size = 10;
    base.animations = &.{.{ .keyframes = &drop, .ms = 100, .ease = .{ .easing = .linear }, .fill = .forwards }};

    _ = try showAt(&a, al, &base, 0, 0, false);
    try testing.expectEqual(@as(f32, 5), (try showAt(&a, al, &base, 0, 50, false)).transform.y.px);
    try testing.expectEqual(@as(usize, 1), a.resolved.count());
    // Changing a non-inherited property reuses the cached resolved keyframes.
    base.opacity = 0.5;
    try testing.expectEqual(@as(f32, 5), (try showAt(&a, al, &base, 0, 50, false)).transform.y.px);
    try testing.expectEqual(@as(usize, 1), a.resolved.count());
    // The same box, restyled where it was: its em is now 20 px.
    base.font_size = 20;
    try testing.expectEqual(@as(f32, 20), (try showAt(&a, al, &base, 0, 200, false)).transform.y.px);
    try testing.expectEqual(@as(usize, 2), a.resolved.count());
    // Another epoch computes them again.
    a.epoch +%= 1;
    try testing.expectEqual(@as(f32, 20), (try showAt(&a, al, &base, 0, 300, false)).transform.y.px);
    // Unused ones go.
    a.prune(2);
    try testing.expectEqual(@as(usize, 0), a.resolved.count());
}

test "frames a property skips take the box's own value; directions and iterations" {
    var a: Animations = .{};
    defer a.deinit(testing.allocator);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    var base: Computed = .{};
    base.animations = &.{.{ .keyframes = &shake, .ms = 200, .ease = .{ .easing = .linear }, .iterations = 2, .direction = .alternate }};

    _ = try showAt(&a, al, &base, 0, 0, false);
    try testing.expectEqual(@as(f32, -2), (try showAt(&a, al, &base, 0, 25, false)).transform.x.px);
    try testing.expectEqual(@as(f32, 0), (try showAt(&a, al, &base, 0, 100, false)).transform.x.px);
    try testing.expectEqual(@as(f32, 2), (try showAt(&a, al, &base, 0, 175, false)).transform.x.px);
    // The second iteration plays backwards: at 225 it is where 175 was.
    try testing.expectEqual(@as(f32, 2), (try showAt(&a, al, &base, 0, 225, false)).transform.x.px);
}

test "infinite animations keep playing; reduced motion jumps to the end once" {
    var a: Animations = .{};
    defer a.deinit(testing.allocator);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const al = arena.allocator();
    const spin = [_]Keyframe{.{ .at = 1, .style = .{ .transform = .rotate(360) } }};
    var base: Computed = .{};
    base.animations = &.{.{ .keyframes = &spin, .ms = 700, .ease = .{ .easing = .linear }, .iterations = Animation.infinite }};
    _ = try showAt(&a, al, &base, 0, 0, false);
    a.begin();
    try testing.expectEqual(@as(f32, 90), (try showAt(&a, al, &base, 0, 70_175, false)).transform.deg);
    try testing.expectEqual(@as(u32, 1), a.running);

    var b: Animations = .{};
    defer b.deinit(testing.allocator);
    var fade: Computed = .{};
    fade.animations = &.{.{ .keyframes = &rise, .ms = 300, .fill = .both }};
    const c = try showAt(&b, al, &fade, 0, 0, true);
    try testing.expectEqual(@as(f32, 1), c.opacity);
    try testing.expectEqual(@as(u32, 0), b.running);
}

test "keyframes play in the order of their offsets, however listed, and part of a list is another animation" {
    var a: Animations = .{};
    defer a.deinit(testing.allocator);
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const frames = [_]Keyframe{
        .{ .at = 0.5, .style = .{ .opacity = 0.2 } },
        .{ .at = 0, .style = .{ .opacity = 0 } },
        .{ .at = 1, .style = .{ .opacity = 1 } },
    };
    var base: Computed = .{};
    base.animations = &.{.{ .keyframes = &frames, .ms = 100, .ease = .{ .easing = .linear } }};
    try testing.expectApproxEqAbs(@as(f32, 0), (try showAt(&a, arena.allocator(), &base, 0, 0, false)).opacity, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 0.6), (try showAt(&a, arena.allocator(), &base, 0, 75, false)).opacity, 0.01);
    const some = Animation{ .keyframes = frames[0..2], .ms = 100 };
    try testing.expect(try a.idOf(testing.allocator, some) != try a.idOf(testing.allocator, base.animations[0]));
}

test "an animation of no iterations rests at its start" {
    const a: Animation = .{ .keyframes = &.{}, .ms = 100, .iterations = 0, .fill = .forwards };
    try testing.expectEqual(@as(f32, 0), progress(a, null, 0, 50, false).p);
    try testing.expect(!progress(a, null, 0, 50, false).playing);
}
