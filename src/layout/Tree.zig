//! CSS layout over a tree of computed styles, as Taffy lays it out: flexbox (CSS Flexible Box
//! Layout §9), grid (CSS Grid Layout §8 placement and §11 track sizing), block flow with margins collapsing between siblings and through a plain block's edges, relative offsets, and absolute
//! and fixed boxes placed against their containing block. Sizes are the border box's unless a
//! box has `box-sizing: content-box`, whose sizes get its padding and border added. Inline-level
//! boxes in block flow are laid out as blocks that shrink to fit; inline formatting is the text
//! system's.
//!
//! The tree is rebuilt each frame; sizes asked of a node more than once within one `compute` are
//! cached on it.

const std = @import("std");
const stableSort = @import("core").stableSort;
const style = @import("style");
const Computed = style.Computed;
const Length = style.Length;

const Tree = @This();

gpa: std.mem.Allocator,
nodes: std.MultiArrayList(Node) = .empty,
children: std.ArrayList(NodeId) = .empty,
scratch: std.heap.ArenaAllocator,
/// What `compute` was given for the measures, while it runs.
cx: ?*const anyopaque = null,
/// The strut of a block's lines, for inline-level boxes: the ascent and descent its own font
/// and line height give a line, from `cx`. Without it, from the font size alone.
strut: ?*const fn (cx: ?*const anyopaque, s: *const Computed) [2]f32 = null,

pub const NodeId = u32;
pub const no_node: NodeId = std.math.maxInt(NodeId);
pub const Error = error{ OutOfMemory, MeasureFailed };

/// How much room an axis offers: a size, or none, asking for the smallest or largest size the
/// content wants.
pub const Avail = union(enum) {
    definite: f32,
    min_content,
    max_content,

    fn minus(a: Avail, x: f32) Avail {
        return switch (a) {
            .definite => |d| .{ .definite = @max(0, d - x) },
            else => a,
        };
    }

    fn value(a: Avail) ?f32 {
        return if (a == .definite) a.definite else null;
    }
};

/// Sizes a leaf's content box: `known` axes are imposed, the others fit `avail`. `ctx` is
/// the leaf's own; `cx` is the one `compute` was given, for what every leaf shares.
pub const Measure = struct {
    ctx: *anyopaque,
    f: *const fn (ctx: *anyopaque, cx: ?*const anyopaque, known: [2]?f32, avail: [2]Avail) Error![2]f32,
    /// The first and last baselines from the content box's top, at a content width.
    baseline: ?*const fn (ctx: *anyopaque, cx: ?*const anyopaque, width: f32) Error!?[2]f32 = null,
};

/// A box relative to its parent's border box.
pub const Rect = struct { x: f32 = 0, y: f32 = 0, w: f32 = 0, h: f32 = 0 };

const Placed = struct {
    valid: bool = false,
    known: [2]?f32 = .{ null, null },
    cb: [2]?f32 = .{ null, null },
    avail: [2]Avail = .{ .max_content, .max_content },
    size: [2]f32 = .{ 0, 0 },
    margins: Passing = .{},
};

const Node = struct {
    style: *const Computed,
    /// `style`'s, kept as the style before may be gone when a new one comes.
    display: style.Display,
    measure: ?Measure,
    parent: NodeId = no_node,
    first: u32 = 0,
    count: u32 = 0,
    rect: Rect = .{},
    /// The extent of the content from the padding box's origin, padding included, for scrolling;
    /// at least the padding box.
    content: [2]f32 = .{ 0, 0 },
    /// The first baseline from the border box's top, once placed; null for a box without one.
    baseline: ?f32 = null,
    last_baseline: ?f32 = null,
    margins: Passing = .{},
    /// Where an absolute box in a block would start in its parent's border box, had it no insets.
    static: [2]f32 = .{ 0, 0 },
    cache: [cache_slots]Cached = undefined,
    cached: u8 = 0,
    cache_next: u8 = 0,
    placed: Placed = .{},
    /// Baselines found by placing the box while its line was only sized (`probeBaseline`).
    bases: [base_slots]Base = undefined,
    based: u8 = 0,
    base_next: u8 = 0,
    dirty: bool = true,
    has_abs: bool = false,
    /// Placed against the viewport, whatever it is in: see `setTopLayer`.
    top_layer: TopLayer = .none,
};

const cache_slots = 8;
const Cached = struct { known: [2]?f32, cb: [2]?f32, avail: [2]Avail, size: [2]f32, margins: Passing };
const base_slots = 3;
const Base = struct { known: [2]?f32, cb: [2]?f32, avail: [2]Avail, at: ?f32 };
const Mode = enum { size, place };
const inf = std.math.inf(f32);

pub fn init(gpa: std.mem.Allocator) Tree {
    return .{ .gpa = gpa, .scratch = .init(gpa) };
}

pub fn deinit(t: *Tree) void {
    t.nodes.deinit(t.gpa);
    t.children.deinit(t.gpa);
    t.scratch.deinit();
}

/// Empties the tree, keeping its memory for the next frame.
pub fn reset(t: *Tree) void {
    t.nodes.len = 0;
    t.children.clearRetainingCapacity();
    _ = t.scratch.reset(.retain_capacity);
}

pub fn nodeCount(t: *const Tree) usize {
    return t.nodes.len;
}

pub fn add(t: *Tree, s: *const Computed, measure: ?Measure) error{OutOfMemory}!NodeId {
    const id: NodeId = @intCast(t.nodes.len);
    const new: Node = .{ .style = s, .display = s.display, .measure = measure };
    _ = try t.nodes.addOne(t.gpa);
    const all = t.nodes.slice();
    inline for (comptime std.enums.values(std.MultiArrayList(Node).Field)) |field| switch (field) {
        // Large, and nothing in them counts yet.
        .cache, .bases => {},
        else => all.items(field)[id] = @field(new, @tagName(field)),
    };
    return id;
}

pub fn setChildren(t: *Tree, parent: NodeId, kids: []const NodeId) error{OutOfMemory}!void {
    const first = t.children.items.len;
    try t.children.appendSlice(t.gpa, kids);
    t.nodes.items(.first)[parent] = @intCast(first);
    t.nodes.items(.count)[parent] = @intCast(kids.len);
    const parents = t.nodes.items(.parent);
    for (kids) |k| parents[k] = parent;
    t.markDirty(parent);
}

pub fn setStyle(t: *Tree, id: NodeId, s: *const Computed) void {
    const was = t.nodes.items(.display)[id];
    t.nodes.items(.display)[id] = s.display;
    t.nodes.items(.style)[id] = s;
    // Whether its children's margins pass their edges is by what lays them out.
    if (was != s.display) for (t.childrenOf(id)) |k| t.markDirty(k);
}

pub fn markDirty(t: *Tree, id: NodeId) void {
    const parents = t.nodes.items(.parent);
    const dirty = t.nodes.items(.dirty);
    const cached = t.nodes.items(.cached);
    const cache_next = t.nodes.items(.cache_next);
    const placed = t.nodes.items(.placed);
    var cur = id;
    while (cur != no_node) : (cur = parents[cur]) {
        if (dirty[cur] and cached[cur] == 0 and !placed[cur].valid) break;
        dirty[cur] = true;
        cached[cur] = 0;
        cache_next[cur] = 0;
        t.nodes.items(.based)[cur] = 0;
        t.nodes.items(.base_next)[cur] = 0;
        placed[cur].valid = false;
    }
}

pub fn rect(t: *const Tree, id: NodeId) Rect {
    return t.nodes.items(.rect)[id];
}

/// The size of `id`'s content box: its border box less padding, border and scrollbar gutters.
pub fn contentBox(t: *const Tree, id: NodeId) [2]f32 {
    const r = t.rect(id);
    const pb = paddingBorder(t.nodes.items(.style)[id], t.nodes.items(.placed)[id].cb[0]);
    return .{ @max(0, r.w - pb[1] - pb[3]), @max(0, r.h - pb[0] - pb[2]) };
}

/// The size of `id`'s content measured from its padding box, which scrolling reaches.
pub fn contentSize(t: *const Tree, id: NodeId) [2]f32 {
    return t.nodes.items(.content)[id];
}

/// Lays out the tree from `root` in a viewport whose content area is `size`. Unless its
/// style sizes it, the root fills the width, and the height or its content's if taller,
/// which the viewport then scrolls.
pub fn compute(t: *Tree, root: NodeId, size: [2]f32, cx: ?*const anyopaque) Error!void {
    t.cx = cx;
    defer t.cx = null;
    _ = t.scratch.reset(.retain_capacity);
    const s = t.nodes.items(.style)[root];
    const cb: [2]?f32 = .{ size[0], size[1] };
    const avail: [2]Avail = .{ .{ .definite = size[0] }, .{ .definite = size[1] } };
    const width = styled(s, 0, cb[0], cb[0]) orelse size[0];
    const height = styled(s, 1, cb[1], cb[0]) orelse
        @max(size[1], (try t.layout(root, .{ width, null }, cb, .{ avail[0], .max_content }, .size))[1]);
    const got = try t.layout(root, .{ width, height }, cb, avail, .place);
    t.nodes.items(.rect)[root] = .{ .w = got[0], .h = got[1] };
    const viewport: Rect = .{ .w = size[0], .h = size[1] };
    try t.placeAbsolute(root, .{ 0, 0 }, .{ .rect = viewport }, .{ .rect = viewport }, viewport, true);
}

/// Places `id`, a fixed box, against the viewport even within a box that traps fixed ones, as
/// the browser's top layer does; or against `room` if given, for one that may leave the window.
pub fn setTopLayer(t: *Tree, id: NodeId, room: ?[2]f32) void {
    t.nodes.items(.top_layer)[id] = if (room) |r| .{ .room = r } else .viewport;
}

fn childrenOf(t: *const Tree, id: NodeId) []const NodeId {
    const first = t.nodes.items(.first)[id];
    const count = t.nodes.items(.count)[id];
    return t.children.items[first..][0..count];
}

fn layout(t: *Tree, id: NodeId, known_in: [2]?f32, cb_in: [2]?f32, avail_in: [2]Avail, mode: Mode) Error![2]f32 {
    const st = t.nodes.items(.style)[id];
    // What it is in only matters to its percentages. Without them it is laid out once for all.
    const cb: [2]?f32 = .{ if (usesPercent(st, 0)) cb_in[0] else null, if (usesPercent(st, 1)) cb_in[1] else null };
    var avail = avail_in;
    var known = known_in;
    if (st.display != .none and (st.width.content != .none or st.aspect_ratio > 0)) {
        known = try t.contentKnown(id, st, known, cb, avail);
        // Neither size known: it takes its width as it would, then its height from that.
        if (st.aspect_ratio > 0 and known[0] == null and known[1] == null) {
            known[0] = acrossLimits(st, (try t.layoutAs(id, .{ null, null }, cb, avail, .size))[0], cb, paddingBorder(st, cb[0]));
            known = try t.contentKnown(id, st, known, cb, avail);
        }
        if (known_in[1] == null) if (known[1]) |h| {
            avail[1] = .{ .definite = h };
        };
    }
    return t.layoutAs(id, known, cb, avail, mode);
}

/// Whether the size on `axis` of the box around it changes anything in how a box is laid out.
fn usesPercent(s: *const Computed, axis: u1) bool {
    if (axis == 1) return s.height.relative() or s.min_height.relative() or s.max_height.relative() or s.writing_mode != .horizontal_tb;
    const p = &s.padding;
    return s.width.relative() or s.min_width.relative() or s.max_width.relative() or p.left.relative() or p.right.relative() or p.top.relative() or p.bottom.relative();
}

/// As `layout`, with `known` as it stands.
fn layoutAs(t: *Tree, id: NodeId, known: [2]?f32, cb: [2]?f32, avail: [2]Avail, mode: Mode) Error![2]f32 {
    if (mode == .size) {
        const cached = t.nodes.items(.cached)[id];
        const cache = &t.nodes.items(.cache)[id];
        for (cache[0..cached]) |c| {
            if (std.meta.eql(c.known, known) and std.meta.eql(c.cb, cb) and std.meta.eql(c.avail, avail)) {
                t.nodes.items(.margins)[id] = c.margins;
                return c.size;
            }
        }
    } else {
        const pl = t.nodes.items(.placed)[id];
        if (!t.nodes.items(.dirty)[id] and pl.valid and std.meta.eql(pl.known, known) and std.meta.eql(pl.cb, cb) and std.meta.eql(pl.avail, avail)) {
            t.nodes.items(.margins)[id] = pl.margins;
            return pl.size;
        }
    }
    const s = t.nodes.items(.style)[id];
    const measure = t.nodes.items(.measure)[id];
    const count = t.nodes.items(.count)[id];
    t.nodes.items(.margins)[id] = .{};
    const size: [2]f32 = if (s.display == .none)
        .{ 0, 0 }
    else if (measure != null and count == 0) blk: {
        const got = try t.leaf(id, known, cb, avail);
        if (mode == .place) if (measure.?.baseline) |f| {
            const pb = paddingBorder(s, cb[0]);
            const b = try f(measure.?.ctx, t.cx, @max(0, got[0] - along(pb, 0)));
            t.nodes.items(.baseline)[id] = if (b) |v| pb[top] + v[0] else null;
            t.nodes.items(.last_baseline)[id] = if (b) |v| pb[top] + v[1] else null;
        };
        break :blk got;
    } else switch (s.display) {
        .flex, .inline_flex => try t.flex(id, known, cb, avail, mode),
        .grid, .inline_grid => try t.grid(id, known, cb, avail, mode),
        else => try t.block(id, known, cb, avail, mode),
    };
    const cache_next = &t.nodes.items(.cache_next)[id];
    const cached = &t.nodes.items(.cached)[id];
    t.nodes.items(.cache)[id][cache_next.*] = .{ .known = known, .cb = cb, .avail = avail, .size = size, .margins = t.nodes.items(.margins)[id] };
    cache_next.* = (cache_next.* + 1) % cache_slots;
    if (cached.* < cache_slots) cached.* += 1;
    if (mode == .place) {
        const styles = t.nodes.items(.style);
        const abs_flags = t.nodes.items(.has_abs);
        var abs = s.position == .absolute or s.position == .fixed;
        if (!abs) {
            for (t.childrenOf(id)) |child| {
                const cs = styles[child];
                if (abs_flags[child] or cs.position == .absolute or cs.position == .fixed) {
                    abs = true;
                    break;
                }
            }
        }
        abs_flags[id] = abs;
        t.nodes.items(.placed)[id] = .{ .valid = true, .known = known, .cb = cb, .avail = avail, .size = size, .margins = t.nodes.items(.margins)[id] };
        t.nodes.items(.dirty)[id] = false;
    }
    return size;
}

const top = 0;
const right = 1;
const bottom = 2;
const left = 3;

/// `known` with what the style's content keywords and aspect ratio settle: a width of
/// `min-content`, `max-content` or `fit-content` from the content's, when there is room to
/// fit it to, and an auto axis from the other one through the ratio.
fn contentKnown(t: *Tree, id: NodeId, s: *const Computed, known_in: [2]?f32, cb: [2]?f32, avail: [2]Avail) Error![2]?f32 {
    var known = known_in;
    const pb = paddingBorder(s, cb[0]);
    if (known[0] == null and s.width.content != .none) {
        // Asked of the content with no room to fit, a box shrinks to fit: as itself, past
        // the keyword, so this does not come back here.
        // Each asks the whole subtree, so only what the answer needs is asked.
        const room: Avail = switch (s.width.content) {
            .min => .min_content,
            .max => .max_content,
            .fit => avail[0],
            .fit_to => .{ .definite = @min((Length{ .px = s.width.px, .pct = s.width.pct }).of(cb[0] orelse 0) + if (s.box_sizing == .content_box) along(pb, 0) else 0, avail[0].value() orelse inf) },
            .none => unreachable,
        };
        const w = switch (room) {
            .min_content, .max_content => (try t.layoutAs(id, .{ null, known[1] }, cb, .{ room, avail[1] }, .size))[0],
            .definite => |d| blk: {
                const max_c = (try t.layoutAs(id, .{ null, known[1] }, cb, .{ .max_content, avail[1] }, .size))[0];
                if (max_c <= d) break :blk max_c;
                break :blk @max(d, (try t.layoutAs(id, .{ null, known[1] }, cb, .{ .min_content, avail[1] }, .size))[0]);
            },
        };
        known[0] = clamp(w, minMax(s, 0, cb[0], pb));
    }
    if (s.aspect_ratio > 0) {
        var w = known[0] orelse styled(s, 0, cb[0], cb[0]);
        const h = known[1] orelse styled(s, 1, cb[1], cb[0]);
        // A block-level box fills its width before its height comes from it.
        if (w == null and h == null and blockLevel(s.display) and s.width.auto and avail[0] == .definite) w = acrossLimits(s, fillWidth(s, avail[0].definite, cb[0], pb), cb, pb);
        if (w != null and h == null) {
            known[0] = w;
            var tall = @max(ratioAcross(s, w.?, 0, pb), along(pb, 1));
            // Its content does not spill from it, unless it may.
            if (s.min_height.auto and s.overflow_y == .visible and t.nodes.items(.count)[id] > 0)
                tall = @max(tall, try t.contentAlong(id, 1, .{ w, null }, cb, .{ avail[0], .max_content }));
            known[1] = clamp(tall, minMax(s, 1, cb[1], pb));
        } else if (h != null and w == null) {
            known[0] = clamp(ratioAcross(s, h.?, 1, pb), minMax(s, 0, cb[0], pb));
        }
    }
    return known;
}

/// An auto width `w` within what the height's limits come to by the aspect ratio, and its own.
fn acrossLimits(s: *const Computed, w: f32, cb: [2]?f32, pb: [4]f32) f32 {
    if (!s.height.auto and s.height.definite(cb[1]) != null) return w;
    const h = minMax(s, 1, cb[1], pb);
    return clamp(clamp(w, .{ ratioAcross(s, h[0], 1, pb), ratioAcross(s, h[1], 1, pb) }), minMax(s, 0, cb[0], pb));
}

/// The size across from `size` on `axis` by the aspect ratio, which a `content-box` box
/// keeps for its content box.
fn ratioAcross(s: *const Computed, size: f32, axis: u1, pb: [4]f32) f32 {
    const r = s.aspect_ratio;
    if (s.box_sizing == .content_box) {
        const inner = @max(0, size - along(pb, axis));
        return (if (axis == 0) inner / r else inner * r) + along(pb, 1 - axis);
    }
    return if (axis == 0) size / r else size * r;
}

/// Padding and border in px; percentages of padding are of the containing block's width.
fn paddingBorder(s: *const Computed, cb_width: ?f32) [4]f32 {
    const w = cb_width orelse 0;
    return .{
        s.padding.top.of(w) + s.border.top,
        s.padding.right.of(w) + s.border.right + s.gutter[0],
        s.padding.bottom.of(w) + s.border.bottom + s.gutter[1],
        s.padding.left.of(w) + s.border.left,
    };
}

/// Margins in px, null where auto; percentages are of the containing block's width.
fn margins(s: *const Computed, cb_width: ?f32) [4]?f32 {
    const w = cb_width orelse 0;
    const m = [4]Length{ s.margin.top, s.margin.right, s.margin.bottom, s.margin.left };
    var out: [4]?f32 = undefined;
    for (m, &out) |l, *o| o.* = if (l.auto) null else l.of(w);
    return out;
}

/// The margins in a block that its edges let out, known once it is sized.
const Passing = struct {
    /// Its children's that collapse with its own, above and below.
    above: Margin = .{},
    below: Margin = .{},
    /// Whether its height was its content's, so that margins pass its bottom.
    open: bool = false,
    /// Whether nothing in it keeps its margins apart, so that they collapse through it.
    through: bool = false,
};

/// Margins that meet collapse into one: the largest, less the most negative.
const Margin = struct {
    pos: f32 = 0,
    neg: f32 = 0,

    fn add(m: *Margin, v: f32) void {
        m.pos = @max(m.pos, v);
        m.neg = @min(m.neg, v);
    }

    fn join(m: *Margin, other: Margin) void {
        m.add(other.pos);
        m.add(other.neg);
    }

    fn sum(m: Margin) f32 {
        return m.pos + m.neg;
    }
};

fn startSide(axis: u1) usize {
    return if (axis == 0) left else top;
}

fn endSide(axis: u1) usize {
    return if (axis == 0) right else bottom;
}

fn along(e: [4]f32, axis: u1) f32 {
    return e[startSide(axis)] + e[endSide(axis)];
}

fn marginsAlong(m: [4]?f32, axis: u1) f32 {
    return (m[startSide(axis)] orelse 0) + (m[endSide(axis)] orelse 0);
}

fn sizeOf(s: *const Computed, axis: u1) Length {
    return if (axis == 0) s.width else s.height;
}

/// A size the style gives, as the border box's: `content-box` sizes have the padding and
/// border `pb` added.
fn specified(s: *const Computed, len: Length, axis: u1, basis: ?f32, pb: [4]f32) ?f32 {
    const v = len.definite(basis) orelse return null;
    return if (s.box_sizing == .content_box) v + along(pb, axis) else v;
}

/// The width or height the style gives, as the border box's.
fn sizeAt(s: *const Computed, axis: u1, basis: ?f32, pb: [4]f32) ?f32 {
    return specified(s, sizeOf(s, axis), axis, basis, pb);
}

/// The min and max sizes of an axis, as the border box's, neither below its padding and border.
fn minMax(s: *const Computed, axis: u1, basis: ?f32, pb: [4]f32) [2]f32 {
    const min = if (axis == 0) s.min_width else s.min_height;
    const max = if (axis == 0) s.max_width else s.max_height;
    const least = along(pb, axis);
    return .{ @max(least, specified(s, min, axis, basis, pb) orelse 0), @max(least, specified(s, max, axis, basis, pb) orelse inf) };
}

/// CSS clamping: the minimum wins over the maximum.
fn clamp(v: f32, mm: [2]f32) f32 {
    return @max(mm[0], @min(v, mm[1]));
}

/// The size the style gives an axis, clamped, and never below its padding and border.
fn styled(s: *const Computed, axis: u1, basis: ?f32, cb_width: ?f32) ?f32 {
    const pb = paddingBorder(s, cb_width);
    const v = sizeAt(s, axis, basis, pb) orelse return null;
    return @max(clamp(v, minMax(s, axis, basis, pb)), along(pb, axis));
}

/// The width of a box that fills `room`: within its min and max, and no less than its padding
/// and border.
fn fillWidth(s: *const Computed, room: f32, cb_width: ?f32, pb: [4]f32) f32 {
    return @max(clamp(room, minMax(s, 0, cb_width, pb)), along(pb, 0));
}

/// Where a box starts in the `free` space beside it by its auto margins, past its set ones;
/// null when it has none, and its alignment places it. A box larger than its room starts
/// where the room does, as CSS takes auto margins for zero there.
fn autoOffset(start: ?f32, end: ?f32, free: f32) ?f32 {
    if (start != null and end != null) return null;
    if (start != null) return 0;
    return @max(0, free) / @as(f32, if (end == null) 2 else 1);
}

fn finish(s: *const Computed, axis: u1, content: f32, pb: [4]f32, cb: [2]?f32) f32 {
    return @max(clamp(content + along(pb, axis), minMax(s, axis, cb[axis], pb)), along(pb, axis));
}

fn leaf(t: *Tree, id: NodeId, known: [2]?f32, cb: [2]?f32, avail: [2]Avail) Error![2]f32 {
    const s = t.nodes.items(.style)[id];
    const measure = t.nodes.items(.measure)[id];
    const pb = paddingBorder(s, cb[0]);
    var size: [2]?f32 = undefined;
    var inner_known: [2]?f32 = undefined;
    var inner_avail: [2]Avail = undefined;
    for (0..2) |i| {
        const a: u1 = @intCast(i);
        size[i] = known[i] orelse styled(s, a, cb[i], cb[0]);
        inner_known[i] = if (size[i]) |v| @max(0, v - along(pb, a)) else null;
        inner_avail[i] = avail[i].minus(along(pb, a));
    }
    if (size[0] != null and size[1] != null) return .{ size[0].?, size[1].? };
    // Turned text runs down: with no room offered that way, it has its containing block's
    // height, as CSS gives an orthogonal flow.
    if (s.writing_mode != .horizontal_tb and inner_avail[1] != .definite) if (cb[1]) |h| {
        inner_avail[1] = .{ .definite = @max(0, h - along(pb, 1)) };
    };
    var m = try measure.?.f(measure.?.ctx, t.cx, inner_known, inner_avail);
    const w = size[0] orelse finish(s, 0, m[0], pb, cb);
    // A width its min or max changed is the one its height follows: an image keeps its
    // aspect, text wraps there.
    if (size[0] == null and size[1] == null and @abs(w - (m[0] + along(pb, 0))) > 0.01) {
        inner_known[0] = @max(0, w - along(pb, 0));
        m = try measure.?.f(measure.?.ctx, t.cx, inner_known, inner_avail);
    }
    return .{ w, size[1] orelse finish(s, 1, m[1], pb, cb) };
}

fn inFlow(s: *const Computed) bool {
    return s.display != .none and s.position != .absolute and s.position != .fixed;
}

/// What percentages of heights in a box are of: its height, unless that is only what its
/// content came to, which the box is placed at with no room offered.
fn percentHeight(s: *const Computed, known: [2]?f32, cb: [2]?f32, avail: [2]Avail, pb: [4]f32) ?f32 {
    const own = styled(s, 1, cb[1], cb[0]);
    const h = known[1] orelse own orelse return null;
    if (own == null and avail[1] != .definite) return null;
    return @max(0, h - along(pb, 1));
}

fn blockLevel(d: style.Display) bool {
    return d == .block or d == .flex or d == .grid;
}

/// An atomic inline: a box that sits on its parent's line, by its baseline.
fn inlineLevel(d: style.Display) bool {
    return d == .inline_block or d == .inline_flex or d == .inline_grid;
}

fn strutOf(t: *const Tree, s: *const Computed) [2]f32 {
    if (t.strut) |f| return f(t.cx, s);
    const lh = switch (s.line_height) {
        .normal => s.font_size * 1.2,
        .px => |v| v,
        .factor => |k| k * s.font_size,
    };
    return .{ lh * 0.8, lh * 0.2 };
}

/// Moves a relatively positioned box by its insets.
fn offsetRelative(r: *Rect, s: *const Computed, cb: [2]?f32) void {
    if (s.position != .relative) return;
    if (s.inset.left.definite(cb[0])) |l| r.x += l else if (s.inset.right.definite(cb[0])) |rr| r.x -= rr;
    if (s.inset.top.definite(cb[1])) |tp| r.y += tp else if (s.inset.bottom.definite(cb[1])) |b| r.y -= b;
}

/// Whether the margin of `id`'s first child (`top`) or last one (`bottom`) passes its edge and
/// collapses with its own: a plain block's in a block does, with nothing on that edge between
/// them, and at the bottom only when the content sets the height.
fn passesMargin(t: *const Tree, id: NodeId, side: usize) bool {
    const styles = t.nodes.items(.style);
    const parent = t.nodes.items(.parent)[id];
    if (parent == no_node) return false;
    const around = styles[parent].display;
    if (around != .block and around != .inline_block) return false;
    const s = styles[id];
    if (s.display != .block or !inFlow(s)) return false;
    for ([_]style.Overflow{ s.overflow_x, s.overflow_y }) |o| if (o != .visible and o != .clip) return false;
    if (side == bottom) return t.nodes.items(.margins)[id].open and s.padding.bottom.px == 0 and s.padding.bottom.pct == 0 and s.border.bottom == 0;
    return s.padding.top.px == 0 and s.padding.top.pct == 0 and s.border.top == 0;
}

/// A block's margin on `side`, with those of its children that collapse with it, once it is
/// sized.
fn outerMargin(t: *const Tree, id: NodeId, side: usize, basis: ?f32) Margin {
    const m = t.nodes.items(.margins)[id];
    var out = if (side == top) m.above else m.below;
    out.add(margins(t.nodes.items(.style)[id], basis)[side] orelse 0);
    return out;
}

fn block(t: *Tree, id: NodeId, known: [2]?f32, cb: [2]?f32, avail: [2]Avail, mode: Mode) Error![2]f32 {
    const s = t.nodes.items(.style)[id];
    const pb = paddingBorder(s, cb[0]);
    var width = known[0] orelse styled(s, 0, cb[0], cb[0]);
    // A block-level box fills the width it is offered; others shrink to fit their content.
    if (width == null and blockLevel(s.display) and avail[0] == .definite) width = fillWidth(s, avail[0].definite, cb[0], pb);
    const height = known[1] orelse styled(s, 1, cb[1], cb[0]);
    const inner_w: ?f32 = if (width) |w| @max(0, w - along(pb, 0)) else null;
    const cb_h = percentHeight(s, known, cb, avail, pb);
    const child_avail_w: Avail = if (inner_w) |w| .{ .definite = w } else avail[0].minus(along(pb, 0));

    var y: f32 = 0;
    var widest: f32 = 0;
    // The margins since the last box or edge that keeps them apart; those that pass this box's
    // own top are its parent's to place.
    var margin: Margin = .{};
    var outside = t.passesMargin(id, top);
    var passing: Passing = .{};
    if (mode == .place) {
        t.nodes.items(.baseline)[id] = null;
        t.nodes.items(.last_baseline)[id] = null;
    }
    const kids = t.childrenOf(id);
    var k: usize = 0;
    while (k < kids.len) : (k += 1) {
        const child = kids[k];
        const cs = t.nodes.items(.style)[child];
        if (!inFlow(cs)) {
            if (mode == .place) t.nodes.items(.static)[child] = .{ pb[left], pb[top] + y + if (outside) 0 else margin.sum() };
            continue;
        }
        if (inlineLevel(cs.display)) {
            // A run of inline-level boxes sits on lines, as an anonymous block of them.
            var end = k;
            while (end < kids.len) : (end += 1) {
                const ks = t.nodes.items(.style)[kids[end]];
                if (inFlow(ks) and !inlineLevel(ks.display)) break;
            }
            if (!outside) y += margin.sum() else passing.above = margin;
            margin = .{};
            outside = false;
            try t.inlineLines(id, kids[k..end], s, pb, .{ inner_w, cb_h }, child_avail_w, mode, &y, &widest);
            k = end - 1;
            continue;
        }
        const m = margins(cs, inner_w);
        const child_known: [2]?f32 = .{ if (inner_w != null and blockLevel(cs.display) and cs.width.auto) blk: {
            const cpb = paddingBorder(cs, inner_w);
            const w = fillWidth(cs, @max(0, inner_w.? - marginsAlong(m, 0)), inner_w, cpb);
            break :blk if (cs.aspect_ratio > 0) acrossLimits(cs, w, .{ inner_w, cb_h }, cpb) else w;
        } else null, null };
        const size = try t.layout(child, child_known, .{ inner_w, cb_h }, .{ child_avail_w.minus(marginsAlong(m, 0)), .max_content }, mode);
        margin.join(t.outerMargin(child, top, inner_w));
        const at = if (outside) y else y + margin.sum();
        const through = t.nodes.items(.margins)[child].through;
        if (through) margin.join(t.outerMargin(child, bottom, inner_w));
        widest = @max(widest, size[0] + marginsAlong(m, 0));
        if (mode == .place) {
            const free = (inner_w orelse size[0]) - size[0] - marginsAlong(m, 0);
            const x = (m[left] orelse 0) + (autoOffset(m[left], m[right], free) orelse 0);
            var r: Rect = .{ .x = pb[left] + x, .y = pb[top] + at, .w = size[0], .h = size[1] };
            offsetRelative(&r, cs, .{ inner_w orelse 0, cb_h });
            t.nodes.items(.rect)[child] = r;
            if (t.nodes.items(.baseline)[id] == null) if (t.nodes.items(.baseline)[child]) |b| {
                t.nodes.items(.baseline)[id] = r.y + b;
            };
            // What clips has its last line at its bottom, wherever it is scrolled.
            if (cs.overflow_x != .visible or cs.overflow_y != .visible) {
                t.nodes.items(.last_baseline)[id] = r.y + r.h + (m[bottom] orelse 0);
            } else if (t.nodes.items(.last_baseline)[child]) |b| t.nodes.items(.last_baseline)[id] = r.y + b;
        }
        if (through) continue;
        if (outside) passing.above = margin;
        y = at + size[1];
        margin = t.outerMargin(child, bottom, inner_w);
        outside = false;
    }
    passing.open = percentHeight(s, known, cb, avail, pb) == null and s.aspect_ratio == 0 and clamp(y + along(pb, 1), minMax(s, 1, cb[1], pb)) == y + along(pb, 1);
    t.nodes.items(.margins)[id] = passing;
    const passes = t.passesMargin(id, bottom);
    if (passes) passing.below = margin;
    if (outside) {
        passing.above = margin;
        const flat = !s.height.auto and s.height.px == 0 and s.height.pct == 0 and s.padding.bottom.px == 0 and s.padding.bottom.pct == 0 and s.border.bottom == 0;
        passing.through = (flat or passes) and s.min_height.px == 0 and s.min_height.pct == 0;
    }
    t.nodes.items(.margins)[id] = passing;
    if (!outside and !passes) y += margin.sum();
    const w = width orelse finish(s, 0, widest, pb, cb);
    const h = height orelse finish(s, 1, y, pb, cb);
    if (mode == .place) t.setContent(id, pb, .{ w, h });
    return .{ w, h };
}

/// The baseline a box sits on its line by: an inline block's last, unless it clips, others'
/// first.
fn lineBaseline(t: *const Tree, id: NodeId) ?f32 {
    const s = t.nodes.items(.style)[id];
    const clips = s.overflow_x != .visible or s.overflow_y != .visible;
    if (s.display == .inline_block) return if (clips) null else t.nodes.items(.last_baseline)[id];
    const b = t.nodes.items(.baseline)[id] orelse return null;
    return if (clips) std.math.clamp(b, 0, t.nodes.items(.placed)[id].size[1]) else b;
}

/// The baseline of an inline-level box whose line is only being sized. It is known once
/// the box is placed, so it is placed to find it, once for each room it is offered.
fn probeBaseline(t: *Tree, id: NodeId, known: [2]?f32, cb: [2]?f32, avail: [2]Avail) Error!?f32 {
    const n = t.nodes.items(.based)[id];
    for (t.nodes.items(.bases)[id][0..n]) |b| {
        if (std.meta.eql(b.known, known) and std.meta.eql(b.cb, cb) and std.meta.eql(b.avail, avail)) return b.at;
    }
    _ = try t.layout(id, known, cb, avail, .place);
    const at = t.lineBaseline(id);
    const next = &t.nodes.items(.base_next)[id];
    t.nodes.items(.bases)[id][next.*] = .{ .known = known, .cb = cb, .avail = avail, .at = at };
    next.* = (next.* + 1) % base_slots;
    t.nodes.items(.based)[id] = @min(n + 1, base_slots);
    // What it moved is out of place for the boxes around it, however they were placed last.
    const parents = t.nodes.items(.parent);
    var up = parents[id];
    while (up != no_node) : (up = parents[up]) t.nodes.items(.placed)[up].valid = false;
    return at;
}

/// The width of a box without one in the room it is offered: its content's, between its
/// smallest and largest; null when something else sizes it.
fn shrinkToFit(t: *Tree, id: NodeId, cb: [2]?f32, avail: [2]Avail) Error!?f32 {
    const s = t.nodes.items(.style)[id];
    if (styled(s, 0, cb[0], cb[0]) != null or s.width.content != .none) return null;
    const known: [2]?f32 = .{ null, null };
    if (avail[0] == .min_content) return (try t.layout(id, known, cb, avail, .size))[0];
    const max_c = (try t.layout(id, known, cb, .{ .max_content, avail[1] }, .size))[0];
    if (avail[0] == .max_content or max_c <= avail[0].definite) return max_c;
    return @max(avail[0].definite, (try t.layout(id, known, cb, .{ .min_content, avail[1] }, .size))[0]);
}

/// Lays inline-level boxes on lines, as CSS lays atomic inlines: each line at least the
/// block's strut, its boxes on one baseline (one without a baseline by its bottom margin
/// edge), wrapping at the block's width and lined up by its `text-align`.
fn inlineLines(t: *Tree, id: NodeId, kids: []const NodeId, s: *const Computed, pb: [4]f32, inner: [2]?f32, avail_w: Avail, mode: Mode, y: *f32, widest: *f32) Error!void {
    const Atom = struct { id: NodeId, size: [2]f32, m: [4]f32, asc: f32, desc: f32, base: f32 };
    var items: std.ArrayList(Atom) = .empty;
    const Out = struct { id: NodeId, after: usize, on_line: bool };
    var outs: std.ArrayList(Out) = .empty;
    for (kids) |child| {
        const cs = t.nodes.items(.style)[child];
        if (!inFlow(cs)) {
            if (mode == .place) try outs.append(t.scratch.allocator(), .{ .id = child, .after = items.items.len, .on_line = inlineLevel(cs.display) });
            continue;
        }
        const mm = margins(cs, inner[0]);
        const m: [4]f32 = .{ mm[top] orelse 0, mm[right] orelse 0, mm[bottom] orelse 0, mm[left] orelse 0 };
        var child_avail: [2]Avail = .{ avail_w.minus(m[left] + m[right]), .max_content };
        const fitted: [2]?f32 = .{ try t.shrinkToFit(child, inner, child_avail), null };
        // The room it was fitted to is of no more matter: whatever it was, it is laid out once.
        if (fitted[0]) |w| child_avail[0] = .{ .definite = w };
        const size = try t.layout(child, fitted, inner, child_avail, mode);
        const base = (if (mode == .place) t.lineBaseline(child) else try t.probeBaseline(child, fitted, inner, child_avail)) orelse size[1] + m[bottom];
        try items.append(t.scratch.allocator(), .{ .id = child, .size = size, .m = m, .base = base, .asc = m[top] + base, .desc = size[1] - base + m[bottom] });
    }
    const strut = t.strutOf(s);
    // Asked for its smallest, each box takes a line of its own.
    const limit: f32 = inner[0] orelse switch (avail_w) {
        .definite => |w| w,
        .min_content => 0,
        .max_content => inf,
    };
    const shift: f32 = switch (s.text_align) {
        .center => 0.5,
        .right, .end => 1,
        else => 0,
    };
    var first: usize = 0;
    while (first < items.items.len) {
        // As many as fit, and always one.
        var end = first;
        var line_w: f32 = 0;
        while (end < items.items.len) : (end += 1) {
            const it = items.items[end];
            const outer = it.size[0] + it.m[left] + it.m[right];
            if (end > first and line_w + outer > limit) break;
            line_w += outer;
        }
        var asc = strut[0];
        var desc = strut[1];
        for (items.items[first..end]) |it| {
            asc = @max(asc, it.asc);
            desc = @max(desc, it.desc);
        }
        widest.* = @max(widest.*, line_w);
        if (mode == .place) {
            var x: f32 = if (inner[0]) |w| @max(0, w - line_w) * shift else 0;
            for (items.items[first..end]) |it| {
                x += it.m[left];
                var r: Rect = .{ .x = pb[left] + x, .y = pb[top] + y.* + asc - it.base, .w = it.size[0], .h = it.size[1] };
                offsetRelative(&r, t.nodes.items(.style)[it.id], .{ inner[0] orelse 0, inner[1] });
                t.nodes.items(.rect)[it.id] = r;
                x += it.size[0] + it.m[right];
            }
            if (t.nodes.items(.baseline)[id] == null) t.nodes.items(.baseline)[id] = pb[top] + y.* + asc;
            t.nodes.items(.last_baseline)[id] = pb[top] + y.* + asc;
            // An absolute box starts after the boxes before it: on their line, or below it.
            for (outs.items) |o| {
                if (o.after <= first or o.after > end) continue;
                const before = items.items[o.after - 1];
                const r = t.nodes.items(.rect)[before.id];
                t.nodes.items(.static)[o.id] = if (o.on_line)
                    .{ r.x + r.w + before.m[right], pb[top] + y.* }
                else
                    .{ pb[left], pb[top] + y.* + asc + desc };
            }
        }
        y.* += asc + desc;
        first = end;
    }
}

/// The reach of `id`'s in-flow children from its padding box, padding included, and the margins
/// after them where it clips or scrolls, so that scrolling ends past the last one's.
fn setContent(t: *Tree, id: NodeId, pb: [4]f32, size: [2]f32) void {
    const styles = t.nodes.items(.style);
    const rects = t.nodes.items(.rect);
    const s = styles[id];
    const clips = s.overflow_x != .visible or s.overflow_y != .visible;
    const basis = @max(0, size[0] - along(pb, 0));
    var reach: [2]f32 = .{ 0, 0 };
    for (t.childrenOf(id)) |child| {
        // Absolute boxes add theirs once placed.
        if (!inFlow(styles[child])) continue;
        const cr = rects[child];
        const after: [2]f32 = if (clips) .{ margins(styles[child], basis)[right] orelse 0, t.outerMargin(child, bottom, basis).sum() } else .{ 0, 0 };
        reach[0] = @max(reach[0], cr.x + cr.w + @max(0, after[0]) - s.border.left);
        reach[1] = @max(reach[1], cr.y + cr.h + @max(0, after[1]) - s.border.top);
    }
    const end: [2]f32 = .{ s.border.right + s.gutter[0], s.border.bottom + s.gutter[1] };
    const inner: [2]f32 = .{ size[0] - s.border.left - end[0], size[1] - s.border.top - end[1] };
    t.nodes.items(.content)[id] = .{
        @max(inner[0], reach[0] + pb[right] - end[0]),
        @max(inner[1], reach[1] + pb[bottom] - end[1]),
    };
}

const Item = struct {
    id: NodeId,
    order: i16,
    margin: [4]?f32,
    pb: [4]f32,
    base: f32 = 0,
    hypo: f32 = 0,
    main_mm: [2]f32,
    cross_mm: [2]f32,
    main: f32 = 0,
    cross: f32 = 0,
    /// Its size by its style, when its automatic minimum is still to be found.
    min_on_shrink: ?f32 = null,
    /// The size across it is sized at, when known.
    across: ?f32 = null,
    /// Whether percentages in it may be of its main size.
    settled: bool = true,
    frozen: bool = false,
    violation: f32 = 0,
    pos_main: f32 = 0,
    pos_cross: f32 = 0,

    fn outerMain(it: *const Item, axis: u1) f32 {
        return it.main + marginsAlong(it.margin, axis);
    }
};

const Line = struct { start: usize, end: usize, cross: f32 = 0, pos: f32 = 0 };

fn flex(t: *Tree, id: NodeId, known: [2]?f32, cb: [2]?f32, avail: [2]Avail, mode: Mode) Error![2]f32 {
    const s = t.nodes.items(.style)[id];
    const row = s.flex_direction == .row or s.flex_direction == .row_reverse;
    const ma: u1 = if (row) 0 else 1;
    const ca: u1 = 1 - ma;
    const pb = paddingBorder(s, cb[0]);

    var size: [2]?f32 = undefined;
    for (0..2) |i| size[i] = known[i] orelse styled(s, @intCast(i), cb[i], cb[0]);
    if (size[0] == null and s.display == .flex and avail[0] == .definite) size[0] = fillWidth(s, avail[0].definite, cb[0], pb);
    var inner: [2]?f32 = undefined;
    var inner_avail: [2]Avail = undefined;
    for (0..2) |i| {
        const a: u1 = @intCast(i);
        inner[i] = if (size[i]) |v| @max(0, v - along(pb, a)) else null;
        inner_avail[i] = if (inner[i]) |v| .{ .definite = v } else avail[i].minus(along(pb, a));
    }
    const basis: [2]?f32 = .{ inner[0], percentHeight(s, known, cb, avail, pb) };
    const gap_main = (if (ma == 0) s.column_gap else s.row_gap).of(basis[ma] orelse 0);
    const gap_cross = (if (ma == 0) s.row_gap else s.column_gap).of(basis[ca] orelse 0);

    var list: std.ArrayList(Item) = .empty;
    try list.ensureTotalCapacityPrecise(t.scratch.allocator(), t.childrenOf(id).len);
    var ordered = true;
    for (t.childrenOf(id)) |child| {
        const cs = t.nodes.items(.style)[child];
        if (!inFlow(cs)) continue;
        if (cs.order != 0) ordered = false;
        const cpb = paddingBorder(cs, inner[0]);
        list.appendAssumeCapacity(.{
            .id = child,
            .order = cs.order,
            .margin = margins(cs, inner[0]),
            .pb = cpb,
            .main_mm = minMax(cs, ma, basis[ma], cpb),
            .cross_mm = minMax(cs, ca, basis[ca], cpb),
        });
    }
    const items = list.items;
    if (!ordered) stableSort(Item, items, struct {
        fn lt(_: void, a: Item, b: Item) bool {
            return a.order < b.order;
        }
    }.lt);

    const content_avail: Avail = if (inner_avail[ma] == .min_content) .min_content else .max_content;
    for (items) |*it| {
        const cs = t.nodes.items(.style)[it.id];
        // In a column, an item that does not stretch is as wide as its content, which its
        // height follows.
        const cross_known = t.itemCrossKnown(it, s, inner, basis, ca) orelse if (row or (cs.aspect_ratio == 0 and stretches(cs, it, s, ca))) null else blk: {
            const w = try t.shrinkToFit(it.id, basis, .{ inner_avail[0].minus(marginsAlong(it.margin, 0)), .max_content }) orelse break :blk null;
            break :blk clamp(w, it.cross_mm);
        };
        it.across = cross_known;
        var cross_size: [2]?f32 = undefined;
        cross_size[ma] = null;
        cross_size[ca] = cross_known;
        var probe_avail: [2]Avail = undefined;
        probe_avail[ma] = content_avail;
        probe_avail[ca] = inner_avail[ca].minus(marginsAlong(it.margin, ca));
        const from = if (!cs.flex_basis.auto) specified(cs, cs.flex_basis, ma, basis[ma], it.pb) else sizeAt(cs, ma, basis[ma], it.pb);
        it.settled = basis[ma] != null or from != null;
        it.base = if (from) |b|
            @max(b, along(it.pb, ma))
        else if (!cs.flex_basis.auto)
            // A percentage of an unknown size is as `content`, past the item's own size.
            try t.contentAlong(it.id, ma, cross_size, basis, probe_avail)
        else if (limitedAlong(cs, ma) and cs.aspect_ratio == 0 and sizeOf(cs, ma).content == .none)
            // Its limits hold what it comes to, not what it starts from.
            try t.contentAlong(it.id, ma, cross_size, basis, probe_avail)
        else
            (try t.layout(it.id, cross_size, basis, probe_avail, .size))[ma];
        // The automatic minimum of a flex item that does not clip: its min-content size, or its
        // specified size if smaller.
        const min_len = if (ma == 0) cs.min_width else cs.min_height;
        const clips = (if (ma == 0) cs.overflow_x else cs.overflow_y) != .visible;
        if (min_len.auto and !clips) {
            probe_avail[ma] = .min_content;
            if (sizeAt(cs, ma, basis[ma], it.pb)) |spec| {
                // No more than its size, so it only matters once the item has to shrink.
                if (it.base >= spec) it.min_on_shrink = spec else it.main_mm[0] = @min(spec, it.main_mm[1], try t.minAlong(it.id, ma, cross_size, basis, probe_avail));
            } else if (content_avail == .max_content and cs.flex_basis.auto and cs.aspect_ratio == 0 and sizeOf(cs, ma).content == .none and t.nodes.items(.measure)[it.id] != null and t.nodes.items(.count)[it.id] == 0) {
                // What is measured, as text, starts from its most, which its least is within.
                it.min_on_shrink = inf;
            } else it.main_mm[0] = @min(it.main_mm[1], (try t.layout(it.id, cross_size, basis, probe_avail, .size))[ma]);
        }
        it.main_mm[0] = @max(it.main_mm[0], along(it.pb, ma));
        it.hypo = clamp(it.base, it.main_mm);
    }

    // The main size, when not given: the content's, fitted to what is available.
    var main_inner = inner[ma] orelse if (!row and s.flex_wrap != .nowrap) blk: {
        // As tall as its longest column, which its max height wraps.
        const mm = minMax(s, ma, cb[ma], pb);
        const limit = mm[1] - along(pb, ma);
        var longest: f32 = 0;
        var used: f32 = 0;
        for (items, 0..) |*it, i| {
            const outer = it.hypo + marginsAlong(it.margin, ma);
            if (i > 0 and used + gap_main + outer > limit) {
                longest = @max(longest, used);
                used = outer;
            } else used += outer + if (i > 0) gap_main else 0;
        }
        longest = @max(longest, used);
        break :blk clamp(longest + along(pb, ma), mm) - along(pb, ma);
    } else blk: {
        var sum: f32 = 0;
        var widest: f32 = 0;
        for (items, 0..) |*it, i| {
            const outer = marginsAlong(it.margin, ma) + if (row) try t.rowContribution(it, s, inner, basis, inner_avail) else it.hypo;
            sum += outer + if (i > 0) gap_main else 0;
            // A line of its own holds an item by its width or its content's least, whatever its base size.
            const own = if (!row or s.flex_wrap == .nowrap) 0 else clamp(styled(t.nodes.items(.style)[it.id], 0, null, basis[0]) orelse
                (try t.layout(it.id, .{ null, null }, basis, .{ .min_content, .max_content }, .size))[0], it.main_mm);
            widest = @max(widest, own + marginsAlong(it.margin, ma));
        }
        const want = if (s.flex_wrap == .nowrap) sum else if (inner_avail[ma] == .min_content) widest else @max(sum, if (items.len > 0) widest else 0);
        const fitted = if (row) @min(want, inner_avail[ma].value() orelse inf) else want;
        break :blk clamp(fitted + along(pb, ma), minMax(s, ma, cb[ma], pb)) - along(pb, ma);
    };
    main_inner = @max(0, main_inner);

    var lines: std.ArrayList(Line) = .empty;
    {
        var start: usize = 0;
        var used: f32 = 0;
        for (items, 0..) |*it, i| {
            const outer = it.hypo + marginsAlong(it.margin, ma);
            if (s.flex_wrap != .nowrap and i > start and used + gap_main + outer > main_inner + 0.001) {
                try lines.append(t.scratch.allocator(), .{ .start = start, .end = i });
                start = i;
                used = outer;
            } else used += outer + if (i > start) gap_main else 0;
        }
        try lines.append(t.scratch.allocator(), .{ .start = start, .end = items.len });
    }

    for (lines.items) |line| {
        const line_items = items[line.start..line.end];
        var hypo: f32 = gap_main * @as(f32, @floatFromInt(line_items.len -| 1));
        for (line_items) |*it| hypo += it.hypo + marginsAlong(it.margin, ma);
        if (hypo > main_inner) for (line_items) |*it| {
            const spec = it.min_on_shrink orelse continue;
            if (t.nodes.items(.style)[it.id].flex_shrink == 0) continue;
            var cross_size: [2]?f32 = .{ null, null };
            cross_size[ca] = it.across;
            var room: [2]Avail = .{ .min_content, .min_content };
            room[ca] = inner_avail[ca].minus(marginsAlong(it.margin, ca));
            const min = @min(spec, it.main_mm[1], try t.minAlong(it.id, ma, cross_size, basis, room));
            it.main_mm[0] = @max(min, along(it.pb, ma));
        };
        resolveFlexible(line_items, t, ma, main_inner, gap_main);
    }

    // Cross sizes.
    for (lines.items) |*line| {
        for (items[line.start..line.end]) |*it| {
            const cs = t.nodes.items(.style)[it.id];
            if (sizeAt(cs, ca, basis[ca], it.pb)) |c| {
                it.cross = clamp(@max(c, along(it.pb, ca)), it.cross_mm);
            } else {
                var k: [2]?f32 = undefined;
                // Stretched to a width that is only its content's, which is not of its height.
                k[ma] = if (!row and cs.aspect_ratio > 0 and inner[0] == null) null else it.main;
                k[ca] = null;
                var av: [2]Avail = undefined;
                av[ma] = if (row or it.settled) .{ .definite = it.main } else .max_content;
                const room = inner_avail[ca].minus(marginsAlong(it.margin, ca));
                // In a wrapping column, a line is as wide as its items want to be.
                if ((stretches(cs, it, s, ca) and (row or s.flex_wrap == .nowrap)) or room != .definite) {
                    av[ca] = room;
                    it.cross = clamp((try t.layout(it.id, k, basis, av, .size))[ca], it.cross_mm);
                } else {
                    // Fit-content: the content's size, within what the line offers.
                    av[ca] = .max_content;
                    const max_c = (try t.layout(it.id, k, basis, av, .size))[ca];
                    av[ca] = .min_content;
                    const fitted = if (max_c <= room.definite) max_c else @min(max_c, @max(room.definite, (try t.layout(it.id, k, basis, av, .size))[ca]));
                    it.cross = clamp(fitted, it.cross_mm);
                }
            }
            line.cross = @max(line.cross, it.cross + marginsAlong(it.margin, ca));
        }
        // Boxes lined up by their baselines reach as far as the most above and below it do.
        if (ma == 0) {
            var above: f32 = 0;
            var below: f32 = -inf;
            for (items[line.start..line.end]) |*it| if (isBaseline(t, s, it)) {
                const known_item: [2]?f32 = .{ it.main, it.cross };
                const b = try t.probeBaseline(it.id, known_item, basis, .{ .{ .definite = it.main }, if (stretches(t.nodes.items(.style)[it.id], it, s, ca)) .{ .definite = it.cross } else .max_content }) orelse it.cross;
                above = @max(above, b + it.margin[top].?);
                below = @max(below, it.cross - b + it.margin[bottom].?);
            };
            line.cross = @max(line.cross, above + below);
        }
    }
    if (s.flex_wrap == .nowrap and inner[ca] != null) lines.items[0].cross = inner[ca].?;

    var cross_inner = inner[ca] orelse blk: {
        var sum: f32 = 0;
        for (lines.items, 0..) |l, i| sum += l.cross + if (i > 0) gap_cross else 0;
        // Columns are as narrow as one item, as browsers have it.
        if (!row and s.flex_wrap != .nowrap and inner_avail[0] == .min_content) {
            sum = 0;
            for (lines.items) |l| sum = @max(sum, l.cross);
        }
        break :blk clamp(sum + along(pb, ca), minMax(s, ca, cb[ca], pb)) - along(pb, ca);
    };
    cross_inner = @max(0, cross_inner);
    // A single line takes the container's cross size, within its min and max.
    if (s.flex_wrap == .nowrap) lines.items[0].cross = cross_inner;

    // align-content: distribute the lines in the cross axis.
    {
        var sum: f32 = 0;
        for (lines.items, 0..) |l, i| sum += l.cross + if (i > 0) gap_cross else 0;
        var free = cross_inner - sum;
        const n: f32 = @floatFromInt(lines.items.len);
        if (s.flex_wrap == .nowrap) free = 0;
        if (s.align_content == .stretch and free > 0) {
            for (lines.items) |*l| l.cross += free / n;
            free = 0;
        }
        const d = distribute(s.align_content, free, lines.items.len);
        const spills = free < 0 and (s.align_content == .space_around or s.align_content == .space_evenly);
        var pos = if (spills and s.flex_wrap == .wrap_reverse) free else d[0];
        for (lines.items) |*l| {
            l.pos = pos;
            pos += l.cross + gap_cross + d[1];
        }
    }

    for (lines.items) |line| {
        const line_items = items[line.start..line.end];
        // Stretched items take the line's cross size.
        for (line_items) |*it| {
            const cs = t.nodes.items(.style)[it.id];
            const al = if (cs.align_self == .auto) s.align_items else cs.align_self;
            if (al == .stretch and sizeOf(cs, ca).auto and it.margin[startSide(ca)] != null and it.margin[endSide(ca)] != null) {
                it.cross = clamp(@max(line.cross - marginsAlong(it.margin, ca), along(it.pb, ca)), it.cross_mm);
            }
        }

        // Main axis: auto margins, then justify-content.
        var used: f32 = 0;
        var autos: f32 = 0;
        for (line_items, 0..) |*it, i| {
            used += it.outerMain(ma) + if (i > 0) gap_main else 0;
            if (it.margin[startSide(ma)] == null) autos += 1;
            if (it.margin[endSide(ma)] == null) autos += 1;
        }
        var free = main_inner - used;
        const auto_margin: f32 = if (free > 0 and autos > 0) free / autos else 0;
        if (autos > 0 and free > 0) free = 0;
        const d = distribute(s.justify_content, free, line_items.len);
        // Reversed, an axis starts at the far side, margins and all.
        const reverse = s.flex_direction == .row_reverse or s.flex_direction == .column_reverse;
        const up = s.flex_wrap == .wrap_reverse;
        const spills = free < 0 and (s.justify_content == .space_around or s.justify_content == .space_evenly);
        // What does not fit spills past the end of the box, whichever way it runs.
        var pos = if (spills and reverse) free else d[0];
        for (line_items) |*it| {
            const ms = it.margin[if (reverse) endSide(ma) else startSide(ma)] orelse auto_margin;
            const me = it.margin[if (reverse) startSide(ma) else endSide(ma)] orelse auto_margin;
            pos += ms;
            it.pos_main = if (reverse) main_inner - pos - it.main else pos;
            pos += it.main + me + gap_main + d[1];

            // Cross axis: auto margins, then align-self.
            const cs = t.nodes.items(.style)[it.id];
            const al = if (cs.align_self == .auto) s.align_items else cs.align_self;
            const cfree = line.cross - it.cross - marginsAlong(it.margin, ca);
            const cms = it.margin[if (up) endSide(ca) else startSide(ca)];
            const cme = it.margin[if (up) startSide(ca) else endSide(ca)];
            const off = (cms orelse 0) + (autoOffset(cms, cme, cfree) orelse switch (al) {
                .end => cfree,
                .center => cfree / 2,
                else => 0,
            });
            it.pos_cross = if (up)
                cross_inner - (line.pos + off) - it.cross
            else
                line.pos + off;
        }
    }

    var out: [2]f32 = undefined;
    out[ma] = size[ma] orelse main_inner + along(pb, ma);
    out[ca] = size[ca] orelse cross_inner + along(pb, ca);
    if (mode == .place) {
        for (items) |*it| {
            var k: [2]?f32 = undefined;
            k[ma] = it.main;
            k[ca] = it.cross;
            const settled = if (row) stretches(t.nodes.items(.style)[it.id], it, s, ca) else it.settled;
            const got = try t.layout(it.id, k, basis, .{ .{ .definite = k[0].? }, if (settled) .{ .definite = k[1].? } else .max_content }, .place);
            var r: Rect = .{ .w = got[0], .h = got[1] };
            const xy: [2]f32 = if (ma == 0) .{ it.pos_main, it.pos_cross } else .{ it.pos_cross, it.pos_main };
            r.x = pb[left] + xy[0];
            r.y = pb[top] + xy[1];
            offsetRelative(&r, t.nodes.items(.style)[it.id], .{ out[0] - along(pb, 0), basis[1] });
            t.nodes.items(.rect)[it.id] = r;
        }
        // Baseline alignment in rows: items aligned to `baseline` move down so their first
        // baselines meet the lowest one in the line.
        if (ma == 0) for (lines.items) |line| {
            var lowest: ?f32 = null;
            for (items[line.start..line.end]) |*it| if (isBaseline(t, s, it)) {
                const b = t.nodes.items(.baseline)[it.id] orelse it.cross;
                const at = b + (it.margin[top] orelse 0);
                lowest = if (lowest) |l| @max(l, at) else at;
            };
            const low = lowest orelse continue;
            for (items[line.start..line.end]) |*it| if (isBaseline(t, s, it)) {
                const b = t.nodes.items(.baseline)[it.id] orelse it.cross;
                t.nodes.items(.rect)[it.id].y += low - (b + (it.margin[top] orelse 0));
            };
        };
        // The container's baseline is its first item's, or, as CSS synthesizes one for an
        // item without, that item's bottom edge: a button holding only an icon sits on a line
        // by the icon's bottom.
        const line = lines.items[if (s.flex_wrap == .wrap_reverse) lines.items.len - 1 else 0];
        const reversed = s.flex_direction == .row_reverse or s.flex_direction == .column_reverse;
        t.takeBaseline(id, if (items.len > 0) items[if (reversed) line.end - 1 else line.start].id else null);
        t.setContent(id, pb, out);
    }
    return out;
}

/// What an item adds to a row as wide as its content: its own width or its content's, which
/// its base size holds unless it can grow or shrink from it.
fn rowContribution(t: *Tree, it: *const Item, s: *const Computed, inner: [2]?f32, basis: [2]?f32, inner_avail: [2]Avail) Error!f32 {
    const cs = t.nodes.items(.style)[it.id];
    const w = styled(cs, 0, null, inner[0]) orelse blk: {
        const avail: [2]Avail = .{ if (inner_avail[0] == .min_content) .min_content else .max_content, inner_avail[1].minus(marginsAlong(it.margin, 1)) };
        break :blk (try t.layout(it.id, .{ null, t.itemCrossKnown(it, s, inner, basis, 1) }, basis, avail, .size))[0];
    };
    // A percentage it cannot have yet holds nothing.
    if (!cs.flex_basis.auto and cs.flex_basis.definite(basis[0]) == null) return clamp(w, it.main_mm);
    const grown = if (cs.flex_grow == 0) @min(w, it.base) else w;
    return clamp(if (cs.flex_shrink == 0) @max(grown, it.base) else grown, it.main_mm);
}

/// The smallest a sized item shrinks to on `axis`: its content, and what its size across comes
/// to by its aspect ratio.
fn minAlong(t: *Tree, id: NodeId, axis: u1, known: [2]?f32, cb: [2]?f32, avail: [2]Avail) Error!f32 {
    const s = t.nodes.items(.style)[id];
    const content = try t.contentAlong(id, axis, known, cb, avail);
    if (s.aspect_ratio == 0) return content;
    const across = 1 - axis;
    const pb = paddingBorder(s, cb[0]);
    const mm = minMax(s, across, cb[across], pb);
    return if (known[across]) |k| ratioAcross(s, k, across, pb) else clamp(content, .{ ratioAcross(s, mm[0], across, pb), ratioAcross(s, mm[1], across, pb) });
}

/// The size on `axis` of what is in a box, whatever size and limits its style gives it.
fn contentAlong(t: *Tree, id: NodeId, axis: u1, known: [2]?f32, cb: [2]?f32, avail: [2]Avail) Error!f32 {
    const s = t.nodes.items(.style)[id];
    if (t.nodes.items(.count)[id] == 0 and t.nodes.items(.measure)[id] == null) return along(paddingBorder(s, cb[0]), axis);
    var unsized = s.*;
    if (axis == 0) {
        unsized.width = .auto_;
        unsized.min_width = .auto_;
        unsized.max_width = .auto_;
    } else {
        unsized.height = .auto_;
        unsized.min_height = .auto_;
        unsized.max_height = .auto_;
    }
    unsized.aspect_ratio = 0;
    // What it is remembered to measure is by its own style.
    const cached = t.nodes.items(.cached)[id];
    const cache = &t.nodes.items(.cache)[id];
    var kept: [cache_slots]Cached = undefined;
    @memcpy(kept[0..cached], cache[0..cached]);
    const cache_next = t.nodes.items(.cache_next)[id];
    t.nodes.items(.cached)[id] = 0;
    t.nodes.items(.cache_next)[id] = 0;
    t.nodes.items(.style)[id] = &unsized;
    defer {
        t.nodes.items(.style)[id] = s;
        t.nodes.items(.cached)[id] = cached;
        @memcpy(t.nodes.items(.cache)[id][0..cached], kept[0..cached]);
        t.nodes.items(.cache_next)[id] = cache_next;
    }
    return (try t.layout(id, known, cb, avail, .size))[axis];
}

/// Gives a container the baseline of its first item, or its bottom edge where it has none.
fn takeBaseline(t: *Tree, id: NodeId, first: ?NodeId) void {
    const at: ?f32 = if (first) |f| blk: {
        const r = t.nodes.items(.rect)[f];
        const s = t.nodes.items(.style)[f];
        const b = t.nodes.items(.baseline)[f] orelse r.h;
        break :blk r.y + if (s.overflow_y == .visible) b else std.math.clamp(b, 0, r.h);
    } else null;
    t.nodes.items(.baseline)[id] = at;
    t.nodes.items(.last_baseline)[id] = at;
}

fn isBaseline(t: *const Tree, s: *const Computed, it: *const Item) bool {
    const cs = t.nodes.items(.style)[it.id];
    const al = if (cs.align_self == .auto) s.align_items else cs.align_self;
    return al == .baseline and it.margin[top] != null and it.margin[bottom] != null;
}

/// Whether its least or most size can hold what is in it. A least of 0 never does.
fn limitedAlong(s: *const Computed, axis: u1) bool {
    const min, const max = if (axis == 0) .{ s.min_width, s.max_width } else .{ s.min_height, s.max_height };
    return !max.auto or !(min.auto or std.meta.eql(min, .zero));
}

fn stretches(cs: *const Computed, it: *const Item, s: *const Computed, ca: u1) bool {
    const al = if (cs.align_self == .auto) s.align_items else cs.align_self;
    return al == .stretch and sizeOf(cs, ca).auto and it.margin[startSide(ca)] != null and it.margin[endSide(ca)] != null;
}

/// The cross size an item is laid out at while finding its main size: its own, or the line's
/// when it will stretch in a container of known cross size.
fn itemCrossKnown(t: *const Tree, it: *const Item, s: *const Computed, inner: [2]?f32, basis: [2]?f32, ca: u1) ?f32 {
    const cs = t.nodes.items(.style)[it.id];
    if (sizeAt(cs, ca, basis[ca], it.pb)) |c| return clamp(@max(c, along(it.pb, ca)), it.cross_mm);
    const al = if (cs.align_self == .auto) s.align_items else cs.align_self;
    if (al != .stretch or s.flex_wrap != .nowrap) return null;
    // A content keyword sizes it, not the line.
    if (sizeOf(cs, ca).content != .none) return null;
    if (it.margin[startSide(ca)] == null or it.margin[endSide(ca)] == null) return null;
    // Nor does a height that is only the content's.
    if (ca == 1 and basis[1] == null) return null;
    const c = inner[ca] orelse return null;
    return clamp(@max(c - marginsAlong(it.margin, ca), along(it.pb, ca)), it.cross_mm);
}

/// §9.7 Resolving Flexible Lengths.
fn resolveFlexible(items: []Item, t: *const Tree, ma: u1, main_inner: f32, gap: f32) void {
    if (items.len == 0) return;
    const gaps = gap * @as(f32, @floatFromInt(items.len - 1));
    var used: f32 = gaps;
    for (items) |*it| used += it.hypo + marginsAlong(it.margin, ma);
    const grow = used < main_inner;
    for (items) |*it| {
        const cs = t.nodes.items(.style)[it.id];
        const factor = if (grow) cs.flex_grow else cs.flex_shrink;
        it.main = it.hypo;
        it.frozen = factor == 0 or (grow and it.base > it.hypo) or (!grow and it.base < it.hypo);
    }
    const initial = freeSpace(items, ma, main_inner, gaps);
    for (0..items.len + 1) |_| {
        var factors: f32 = 0;
        var scaled: f32 = 0;
        var open = false;
        for (items) |*it| {
            if (it.frozen) continue;
            open = true;
            const cs = t.nodes.items(.style)[it.id];
            factors += if (grow) cs.flex_grow else cs.flex_shrink;
            scaled += cs.flex_shrink * innerBase(it, ma);
        }
        if (!open) break;
        var remaining = freeSpace(items, ma, main_inner, gaps);
        if (factors < 1) {
            const x = initial * factors;
            if (@abs(x) < @abs(remaining)) remaining = x;
        }
        var total: f32 = 0;
        for (items) |*it| {
            if (it.frozen) continue;
            const cs = t.nodes.items(.style)[it.id];
            var target = it.base;
            if (remaining != 0) {
                if (grow) {
                    target += remaining * cs.flex_grow / factors;
                } else if (scaled > 0) {
                    target += remaining * cs.flex_shrink * innerBase(it, ma) / scaled;
                }
            }
            const clamped = clamp(target, it.main_mm);
            it.violation = clamped - target;
            it.main = clamped;
            total += it.violation;
        }
        for (items) |*it| {
            if (it.frozen) continue;
            if (total == 0 or (total > 0 and it.violation > 0) or (total < 0 and it.violation < 0)) it.frozen = true;
        }
    }
}

/// The base size of an item's content, which shrinking is in proportion to.
fn innerBase(it: *const Item, ma: u1) f32 {
    return @max(0, it.base - along(it.pb, ma));
}

fn freeSpace(items: []const Item, ma: u1, main_inner: f32, gaps: f32) f32 {
    var used = gaps;
    for (items) |*it| used += (if (it.frozen) it.main else it.base) + marginsAlong(it.margin, ma);
    return main_inner - used;
}

/// The offset of the first of `n` boxes and the extra space between boxes, for `free` space.
fn distribute(j: style.Justify, free: f32, n: usize) [2]f32 {
    const count: f32 = @floatFromInt(n);
    return switch (j) {
        .start, .stretch => .{ 0, 0 },
        .end => .{ free, 0 },
        .center => .{ free / 2, 0 },
        .space_between => if (free <= 0 or n < 2) .{ 0, 0 } else .{ 0, free / (count - 1) },
        .space_around => if (free <= 0) .{ 0, 0 } else .{ free / count / 2, free / count },
        .space_evenly => if (free <= 0) .{ 0, 0 } else .{ free / (count + 1), free / (count + 1) },
    };
}

const Area = struct {
    id: NodeId,
    order: i16,
    /// First track and span per axis: columns, rows.
    start: [2]u32 = .{ 0, 0 },
    span: [2]u32 = .{ 1, 1 },
    margin: [4]?f32,
    pb: [4]f32,
    /// Its alignment per axis.
    self_align: [2]style.Align,
    /// Whether its automatic minimum is nothing, per axis: over several tracks with a flexible
    /// one among them.
    no_min: [2]bool = .{ false, false },
    /// Its height when its rows' are all set.
    set_height: ?f32 = null,
    /// The area's size, what its item's percentages are of, once its tracks are sized.
    cb: [2]?f32 = .{ null, null },
};

const GridTrack = struct {
    min: Computed.Sizing,
    max: Computed.Sizing,
    base: f32 = 0,
    limit: f32 = 0,
    offset: f32 = 0,
    /// A `fit-content(l)` track's `l`: it grows to its content's max, but no further.
    cap: ?f32 = null,
    /// A table's column, whose share of the free space is by its content.
    table: bool = false,

    fn flexible(tr: GridTrack) bool {
        return tr.max == .fr;
    }

    /// Its part of the space given out below its limit, and past it.
    fn want(tr: GridTrack) f32 {
        return if (tr.table) tr.limit - tr.base else 1;
    }

    fn weight(tr: GridTrack) f32 {
        return if (tr.table) @max(tr.base, 1e-3) else 1;
    }

    fn intrinsicMin(tr: GridTrack) bool {
        return tr.min == .auto or tr.min == .min_content or tr.min == .max_content;
    }
};

/// A track's min and max sizing functions; a percentage of an unknown size is `auto`, and `fr`
/// as a minimum is `auto`.
fn trackSizing(tr: Computed.Track, basis: ?f32) [2]Computed.Sizing {
    const fix = struct {
        fn f(x: Computed.Sizing, b: ?f32, is_min: bool) Computed.Sizing {
            return switch (x) {
                .len => |l| if (l.definite(b) != null) x else .auto,
                .fr => if (is_min) .auto else x,
                else => x,
            };
        }
    }.f;
    return switch (tr) {
        .len => |l| .{ fix(.{ .len = l }, basis, true), fix(.{ .len = l }, basis, false) },
        .fr => |f| .{ .auto, .{ .fr = f } },
        .auto => .{ .auto, .auto },
        .min_content => .{ .min_content, .min_content },
        .max_content => .{ .max_content, .max_content },
        .minmax => |m| .{ fix(m.min, basis, true), fix(m.max, basis, false) },
        .fit_content => .{ .auto, .max_content },
        .table => .{ .min_content, .auto },
    };
}

/// Resolves a placement on an axis with `explicit` tracks into a first track, or null for auto,
/// and a span.
/// A line past this many is as this one, as browsers bound them too: each implied track takes
/// memory.
const max_tracks: i32 = 1000;

fn resolvePlace(p: style.Place, explicit: usize) struct { start: ?u32, span: u32 } {
    const lines: i32 = @intCast(explicit + 1);
    const line = struct {
        fn f(n: i16, total: i32) ?i32 {
            if (n == 0) return null;
            return @min(max_tracks, if (n > 0) @as(i32, n) - 1 else @max(0, total + n));
        }
    }.f;
    const s = line(p.start, lines);
    const e = line(p.end, lines);
    const span: i32 = std.math.clamp(@as(i32, p.span), 1, max_tracks);
    if (s != null and e != null) {
        const lo = @min(s.?, e.?);
        return .{ .start = @intCast(lo), .span = @intCast(@max(1, @max(s.?, e.?) - lo)) };
    }
    if (s) |x| return .{ .start = @intCast(x), .span = @intCast(span) };
    if (e) |x| return .{ .start = @intCast(@max(0, x - span)), .span = @intCast(span) };
    return .{ .start = null, .span = @intCast(span) };
}

/// Cells taken, in rows of the axis that does not grow.
const Occupancy = struct {
    across: u32,
    cells: std.ArrayList(bool) = .empty,

    fn lines(o: *const Occupancy) u32 {
        return @intCast(o.cells.items.len / o.across);
    }

    fn free(o: *const Occupancy, major: u32, minor: u32, span_major: u32, span_minor: u32) bool {
        if (minor + span_minor > o.across) return false;
        return o.freeOpen(major, minor, span_major, span_minor);
    }

    fn freeOpen(o: *const Occupancy, major: u32, minor: u32, span_major: u32, span_minor: u32) bool {
        for (major..major + span_major) |m| {
            if (m >= o.lines()) continue;
            const end = @min(minor + span_minor, o.across);
            if (minor >= end) continue;
            for (minor..end) |n| if (o.cells.items[m * o.across + n]) return false;
        }
        return true;
    }

    fn growAcross(o: *Occupancy, gpa: std.mem.Allocator, new_across: u32) error{OutOfMemory}!void {
        if (new_across <= o.across) return;
        const rows = o.lines();
        var next: std.ArrayList(bool) = .empty;
        try next.appendNTimes(gpa, false, @as(usize, rows) * new_across);
        for (0..rows) |r| {
            @memcpy(next.items[r * new_across ..][0..o.across], o.cells.items[r * o.across ..][0..o.across]);
        }
        o.cells = next;
        o.across = new_across;
    }

    fn take(o: *Occupancy, gpa: std.mem.Allocator, major: u32, minor: u32, span_major: u32, span_minor: u32) error{OutOfMemory}!void {
        while (o.lines() < major + span_major) try o.cells.appendNTimes(gpa, false, o.across);
        for (major..major + span_major) |m| {
            for (minor..minor + span_minor) |n| o.cells.items[m * o.across + n] = true;
        }
    }
};

/// §8.5 grid item placement, sparse: items with both lines first, then those locked to a line
/// of the growing axis, then the rest in order with a cursor.
fn placeItems(t: *Tree, areas: []Area, s: *const Computed, counts: *[2]u32) error{OutOfMemory}!void {
    const gpa = t.scratch.allocator();
    // The growing (major) axis is rows for row flow.
    const major: usize = if (s.grid_auto_flow == .column) 0 else 1;
    const minor = 1 - major;
    const explicit = [2]usize{ s.grid_template_columns.len, s.grid_template_rows.len };
    const resolved = try gpa.alloc([2]?u32, areas.len);
    var across: u32 = @intCast(@max(1, explicit[minor]));
    for (areas, resolved) |*a, *r| {
        const cs = t.nodes.items(.style)[a.id];
        const places = [2]style.Place{ cs.grid_column, cs.grid_row };
        for (0..2) |ax| {
            const p = resolvePlace(places[ax], explicit[ax]);
            r[ax] = p.start;
            a.span[ax] = p.span;
        }
        across = @max(across, (r[minor] orelse 0) + a.span[minor]);
    }
    var occ: Occupancy = .{ .across = across };
    for (areas, resolved) |*a, r| {
        if (r[0] == null or r[1] == null) continue;
        a.start = .{ r[0].?, r[1].? };
        try occ.take(gpa, a.start[major], a.start[minor], a.span[major], a.span[minor]);
    }
    for (areas, resolved) |*a, r| {
        if (r[major] == null or r[minor] != null) continue;
        var n: u32 = 0;
        while (!occ.freeOpen(r[major].?, n, a.span[major], a.span[minor])) n += 1;
        try occ.growAcross(gpa, n + a.span[minor]);
        a.start[major] = r[major].?;
        a.start[minor] = n;
        try occ.take(gpa, a.start[major], n, a.span[major], a.span[minor]);
    }
    var cursor = [2]u32{ 0, 0 };
    for (areas, resolved) |*a, r| {
        if (r[major] != null) continue;
        if (r[minor]) |fixed| {
            if (fixed < cursor[minor]) cursor[major] += 1;
            cursor[minor] = fixed;
            while (!occ.free(cursor[major], fixed, a.span[major], a.span[minor])) cursor[major] += 1;
        } else {
            while (!occ.free(cursor[major], cursor[minor], a.span[major], a.span[minor])) {
                cursor[minor] += 1;
                if (cursor[minor] + a.span[minor] > occ.across) {
                    cursor[minor] = 0;
                    cursor[major] += 1;
                }
            }
        }
        a.start[major] = cursor[major];
        a.start[minor] = cursor[minor];
        try occ.take(gpa, cursor[major], cursor[minor], a.span[major], a.span[minor]);
        cursor[minor] += a.span[minor];
    }
    counts[minor] = @max(@as(u32, @intCast(explicit[minor])), occ.across);
    counts[major] = @max(@as(u32, @intCast(explicit[major])), occ.lines());
    for (areas) |a| counts[major] = @max(counts[major], a.start[major] + a.span[major]);
}

fn gridTracks(t: *Tree, explicit: []const Computed.Track, implicit: []const Computed.Track, count: u32, basis: ?f32) error{OutOfMemory}![]GridTrack {
    const out = try t.scratch.allocator().alloc(GridTrack, count);
    for (out, 0..) |*tr, i| {
        const def: Computed.Track = if (i < explicit.len)
            explicit[i]
        else if (implicit.len > 0)
            implicit[(i - explicit.len) % implicit.len]
        else
            .auto;
        const mm = trackSizing(def, basis);
        tr.* = .{ .min = mm[0], .max = mm[1], .cap = if (def == .fit_content) def.fit_content.definite(basis) else null, .table = def == .table };
    }
    return out;
}

const Contribution = enum { minimum, min_content, max_content };

/// An item's outer size on `axis` for track sizing; `other` is the size of its area on the
/// other axis when that is known.
fn contribution(t: *Tree, a: Area, axis: u1, kind: Contribution, other: ?f32) Error!f32 {
    const cs = t.nodes.items(.style)[a.id];
    const m = marginsAlong(a.margin, axis);
    const mm = minMax(cs, axis, a.cb[axis], a.pb);
    if (sizeAt(cs, axis, a.cb[axis], a.pb)) |v| return clamp(@max(v, along(a.pb, axis)), mm) + m;
    var k = kind;
    if (kind == .minimum) {
        const min_len = if (axis == 0) cs.min_width else cs.min_height;
        if (!min_len.auto) return mm[0] + m;
        const clips = (if (axis == 0) cs.overflow_x else cs.overflow_y) != .visible;
        if (clips or a.no_min[axis]) return along(a.pb, axis) + m;
        k = .min_content;
    }
    const oa = 1 - axis;
    var known: [2]?f32 = .{ null, null };
    var av: [2]Avail = .{ .max_content, .max_content };
    if (other orelse if (axis == 0) a.set_height else null) |o| {
        const room = @max(0, o - marginsAlong(a.margin, oa));
        // A width of its content's comes from its height by its aspect ratio, if that stretches.
        const by_height = axis == 0 and cs.aspect_ratio > 0 and cs.width.content == .none and stretchesOn(cs, a, 1);
        known[oa] = if (by_height) clamp(room, minMax(cs, 1, a.cb[1], a.pb)) else t.stretchedSize(a, oa, room) orelse if (oa == 0) try t.shrinkToFit(a.id, a.cb, .{ .{ .definite = room }, .max_content }) else null;
        av[oa] = .{ .definite = room };
    }
    av[axis] = if (k == .min_content) .min_content else .max_content;
    const got = try t.layout(a.id, known, a.cb, av, .size);
    return clamp(got[axis], mm) + m;
}

/// The size an item stretches to in its area on `axis`, if it stretches.
fn stretchedSize(t: *const Tree, a: Area, axis: u1, room: f32) ?f32 {
    const cs = t.nodes.items(.style)[a.id];
    if (!stretchesOn(cs, a, axis)) return null;
    // One with an aspect ratio takes its height from its width, if that is set or stretches,
    // or its width from its height.
    if (cs.aspect_ratio > 0 and (if (axis == 1) !cs.width.auto or stretchesOn(cs, a, 0) else !cs.height.auto)) return null;
    const size = clamp(@max(room, along(a.pb, axis)), minMax(cs, axis, a.cb[axis], a.pb));
    return if (cs.aspect_ratio > 0 and axis == 0) acrossLimits(cs, size, a.cb, a.pb) else size;
}

fn stretchesOn(cs: *const Computed, a: Area, axis: u1) bool {
    return sizeOf(cs, axis).auto and a.self_align[axis] == .stretch and a.margin[startSide(axis)] != null and a.margin[endSide(axis)] != null;
}

fn spanSize(tracks: []const GridTrack, start: u32, span: u32, gap: f32) f32 {
    if (span == 0) return 0;
    var sum: f32 = gap * @as(f32, @floatFromInt(span - 1));
    for (tracks[start..][0..span]) |tr| sum += tr.base;
    return sum;
}

/// §11.5: grows tracks for the items that span several, those over the fewest first, and those
/// over flexible tracks last.
fn sizeSpanned(t: *Tree, tracks: []GridTrack, areas: []const Area, axis: u1, avail: Avail, gap: f32, other: ?[]const GridTrack, other_gap: f32) Error!void {
    const oa = 1 - axis;
    const planned = try t.scratch.allocator().alloc(f32, tracks.len);
    const share = try t.scratch.allocator().alloc(f32, tracks.len);
    // Tracks whose limit was only just found may go past it.
    const open = try t.scratch.allocator().alloc(bool, tracks.len);
    var group: u32 = 1;
    var flexible = false;
    // Without any of either, there is nothing to grow.
    for (areas) |a| {
        if (a.span[axis] > 1) break;
    } else for (tracks) |tr| {
        if (tr.flexible()) break;
    } else return;
    while (!flexible) {
        var next: u32 = std.math.maxInt(u32);
        for (areas) |a| if (a.span[axis] > group) {
            next = @min(next, a.span[axis]);
        };
        flexible = next == std.math.maxInt(u32);
        group = next;
        @memset(open, false);
        for (std.enums.values(Growth)) |step| {
            if (flexible and step.ofLimit()) continue;
            @memset(planned, 0);
            for (areas) |a| {
                const span = a.span[axis];
                if (span < 2 and !flexible) continue;
                const first = a.start[axis];
                const spanned = tracks[first..][0..span];
                const crosses = for (spanned) |tr| {
                    if (tr.flexible()) break true;
                } else false;
                if (crosses != flexible or (!flexible and span != group)) continue;
                var any = false;
                var space = -gap * @as(f32, @floatFromInt(span - 1));
                for (spanned) |tr| {
                    if (step.grows(tr, avail) and tr.flexible() == flexible) any = true;
                    space -= if (step.ofLimit() and tr.limit != inf) tr.limit else tr.base;
                }
                if (!any) continue;
                const o: ?f32 = if (other) |ot| spanSize(ot, a.start[oa], a.span[oa], other_gap) else null;
                space += try t.contribution(a, axis, step.contribution(), o);
                if (space <= 0) continue;
                growSpanned(spanned, share[first..][0..span], open[first..][0..span], step, avail, flexible, space);
                for (planned[first..][0..span], share[first..][0..span]) |*p, x| p.* = @max(p.*, x);
            }
            for (tracks, planned, open) |*tr, p, *op| {
                if (step.ofLimit()) {
                    if (p == 0 and tr.limit == inf) continue;
                    if (tr.limit == inf) {
                        op.* = step == .min_limits;
                        tr.limit = tr.base + p;
                    } else tr.limit += p;
                    if (tr.cap) |cap| tr.limit = @max(tr.base, @min(tr.limit, cap));
                } else {
                    tr.base += p;
                    tr.limit = @max(tr.limit, tr.base);
                }
            }
        }
    }
}

/// What a pass over the spanning items grows, and by what of theirs.
const Growth = enum {
    minimums,
    min_contents,
    max_contents,
    min_limits,
    max_limits,

    fn ofLimit(g: Growth) bool {
        return g == .min_limits or g == .max_limits;
    }

    fn contribution(g: Growth) Contribution {
        return switch (g) {
            .minimums => .minimum,
            .min_contents, .min_limits => .min_content,
            .max_contents, .max_limits => .max_content,
        };
    }

    fn grows(g: Growth, tr: GridTrack, avail: Avail) bool {
        return switch (g) {
            .minimums => tr.intrinsicMin(),
            .min_contents => tr.min == .min_content or tr.min == .max_content,
            .max_contents => tr.min == .max_content or (tr.min == .auto and avail == .max_content),
            .min_limits => tr.max == .min_content or tr.max == .max_content or tr.max == .auto,
            .max_limits => tr.max == .max_content or tr.max == .auto,
        };
    }
};

/// §11.5.1: how `space` is shared among the tracks a pass grows: up to their limits first,
/// then past them.
fn growSpanned(tracks: []const GridTrack, share: []f32, open: []const bool, step: Growth, avail: Avail, flexible: bool, space: f32) void {
    @memset(share, 0);
    var left_over = space;
    if (flexible) {
        var factors: f32 = 0;
        for (tracks) |tr| factors += if (tr.flexible()) tr.max.fr else 0;
        for (tracks, share) |tr, *x| {
            if (tr.flexible()) x.* = if (factors > 0) space * tr.max.fr / factors else space / @as(f32, @floatFromInt(tracks.len));
        }
        return;
    }
    // Each round fills at least one up.
    for (tracks) |_| {
        if (left_over <= 0.001) break;
        var n: f32 = 0;
        for (tracks, share, open) |tr, x, op| {
            if (step.grows(tr, avail) and roomOf(tr, step, op) > x) n += 1;
        }
        if (n == 0) break;
        const each = left_over / n;
        for (tracks, share, open) |tr, *x, op| {
            if (!step.grows(tr, avail)) continue;
            const grow = @min(each, @max(0, roomOf(tr, step, op) - x.*));
            x.* += grow;
            left_over -= grow;
        }
    }
    if (left_over <= 0.001) return;
    const past = struct {
        fn f(tr: GridTrack, g: Growth) bool {
            return switch (g) {
                .minimums, .min_contents => tr.max != .len,
                .max_contents => tr.max == .max_content or tr.max == .auto,
                else => true,
            };
        }
    }.f;
    var n: f32 = 0;
    var all: f32 = 0;
    for (tracks) |tr| {
        if (!step.grows(tr, avail)) continue;
        all += 1;
        if (past(tr, step)) n += 1;
    }
    for (tracks, share) |tr, *x| {
        if (step.grows(tr, avail) and (n == 0 or past(tr, step))) x.* += left_over / (if (n == 0) all else n);
    }
}

fn roomOf(tr: GridTrack, step: Growth, open: bool) f32 {
    if (!step.ofLimit()) return tr.limit - tr.base;
    return if (open or tr.limit == inf) inf else 0;
}

/// §11 track sizing on one axis. `other` holds the other axis's sized tracks, when known.
fn sizeTracks(t: *Tree, tracks: []GridTrack, areas: []Area, axis: u1, space: ?f32, avail_in: Avail, gap: f32, other: ?[]const GridTrack, other_gap: f32, stretch: bool) Error!void {
    const oa = 1 - axis;
    // A height that is not set is the content's, whatever room there is.
    const avail: Avail = if (axis == 1) .{ .definite = 0 } else avail_in;
    for (tracks) |*tr| {
        tr.base = if (tr.min == .len) tr.min.len.definite(space).? else 0;
        tr.limit = switch (tr.max) {
            .len => |l| l.definite(space).?,
            else => inf,
        };
        tr.limit = @max(tr.limit, tr.base);
    }
    for (areas) |*a| {
        a.no_min[axis] = a.span[axis] > 1 and for (tracks[a.start[axis]..][0..a.span[axis]]) |tr| {
            if (tr.flexible()) break true;
        } else false;
    }
    const sizing_kind: Contribution = if (avail == .min_content) .min_content else .max_content;

    // Items spanning one track that is not flexible, then spanning items, then items in flexible
    // tracks.
    const content_limit = try t.scratch.allocator().alloc(?f32, tracks.len);
    @memset(content_limit, null);
    for (areas) |a| {
        if (a.span[axis] != 1) continue;
        const tr = &tracks[a.start[axis]];
        const o: ?f32 = if (other) |ot| spanSize(ot, a.start[oa], a.span[oa], other_gap) else null;
        if (tr.flexible()) continue;
        switch (tr.min) {
            .min_content => tr.base = @max(tr.base, try t.contribution(a, axis, .min_content, o)),
            .max_content => tr.base = @max(tr.base, try t.contribution(a, axis, .max_content, o)),
            .auto => tr.base = @max(tr.base, try t.contribution(a, axis, .minimum, o)),
            else => {},
        }
        const limit = &content_limit[a.start[axis]];
        switch (tr.max) {
            .min_content => limit.* = @max(limit.* orelse 0, try t.contribution(a, axis, .min_content, o)),
            .max_content, .auto => limit.* = @max(limit.* orelse 0, try t.contribution(a, axis, sizing_kind, o)),
            else => {},
        }
    }
    for (tracks, content_limit) |*tr, c| {
        // Without items of its own, it takes what the ones that span it give it.
        if (tr.limit == inf and !tr.flexible()) if (c) |v| {
            tr.limit = v;
        };
        if (tr.cap) |cap| tr.limit = @min(tr.limit, cap);
        tr.limit = @max(tr.limit, tr.base);
    }
    try t.sizeSpanned(tracks, areas, axis, avail, gap, other, other_gap);
    for (tracks) |*tr| {
        if (tr.limit == inf and !tr.flexible()) tr.limit = tr.base;
    }

    const gaps = gap * @as(f32, @floatFromInt(tracks.len -| 1));
    var sum: f32 = gaps;
    for (tracks) |tr| sum += tr.base;

    // Maximize: grow tracks toward their limits with the free space.
    if (space) |sp| {
        var free = sp - sum;
        var rounds: usize = 0;
        while (free > 0.001 and rounds < tracks.len) : (rounds += 1) {
            var open: f32 = 0;
            for (tracks) |tr| {
                if (!tr.flexible() and tr.base < tr.limit) open += tr.want();
            }
            if (open == 0) break;
            const share = free / open;
            for (tracks) |*tr| {
                if (tr.flexible() or tr.base >= tr.limit) continue;
                const grow = @min(share * tr.want(), tr.limit - tr.base);
                tr.base += grow;
                free -= grow;
            }
        }
    } else if (axis == 1 or avail == .max_content) {
        for (tracks) |*tr| {
            if (!tr.flexible() and tr.limit != inf) tr.base = tr.limit;
        }
    }

    // Expand flexible tracks (§11.7).
    var flex_sum: f32 = 0;
    for (tracks) |tr| {
        if (tr.flexible()) flex_sum += tr.max.fr;
    }
    if (flex_sum > 0) {
        var fr: f32 = 0;
        if (space) |sp| {
            const inflexible = try t.scratch.allocator().alloc(bool, tracks.len);
            for (tracks, inflexible) |tr, *x| x.* = !tr.flexible();
            while (true) {
                var leftover = sp - gaps;
                var factors: f32 = 0;
                for (tracks, inflexible) |tr, x| {
                    if (x) leftover -= tr.base else factors += tr.max.fr;
                }
                fr = @max(0, leftover) / @max(factors, 1);
                var changed = false;
                for (tracks, inflexible) |tr, *x| {
                    if (!x.* and tr.base > fr * tr.max.fr) {
                        x.* = true;
                        changed = true;
                    }
                }
                if (!changed) break;
            }
        } else if (avail != .min_content) {
            for (tracks) |tr| {
                if (tr.flexible()) fr = @max(fr, if (tr.max.fr > 1) tr.base / tr.max.fr else tr.base);
            }
            for (areas) |a| {
                const spanned = tracks[a.start[axis]..][0..a.span[axis]];
                var factors: f32 = 0;
                var fixed: f32 = gap * @as(f32, @floatFromInt(a.span[axis] - 1));
                for (spanned) |tr| {
                    if (tr.flexible()) factors += tr.max.fr else fixed += tr.base;
                }
                if (factors == 0) continue;
                const o: ?f32 = if (other) |ot| spanSize(ot, a.start[oa], a.span[oa], other_gap) else null;
                const want = try t.contribution(a, axis, sizing_kind, o) - fixed;
                fr = @max(fr, want / @max(factors, 1));
            }
        }
        for (tracks) |*tr| {
            if (tr.flexible()) tr.base = @max(tr.base, fr * tr.max.fr);
        }
    }

    // Stretch auto tracks into what is left (`normal` content distribution).
    if (stretch) if (space) |sp| {
        sum = gaps;
        var autos: f32 = 0;
        for (tracks) |tr| {
            sum += tr.base;
            if (tr.max == .auto) autos += tr.weight();
        }
        if (sp > sum and autos > 0) {
            for (tracks) |*tr| {
                if (tr.max == .auto) tr.base += (sp - sum) / autos * tr.weight();
            }
        }
    };
}

fn grid(t: *Tree, id: NodeId, known: [2]?f32, cb: [2]?f32, avail: [2]Avail, mode: Mode) Error![2]f32 {
    const s = t.nodes.items(.style)[id];
    const pb = paddingBorder(s, cb[0]);
    var size: [2]?f32 = undefined;
    for (0..2) |i| size[i] = known[i] orelse styled(s, @intCast(i), cb[i], cb[0]);
    if (size[0] == null and s.display == .grid and avail[0] == .definite) size[0] = fillWidth(s, avail[0].definite, cb[0], pb);
    var inner: [2]?f32 = undefined;
    var inner_avail: [2]Avail = undefined;
    for (0..2) |i| {
        const a: u1 = @intCast(i);
        inner[i] = if (size[i]) |v| @max(0, v - along(pb, a)) else null;
        inner_avail[i] = if (inner[i]) |v| .{ .definite = v } else avail[i].minus(along(pb, a));
    }
    const gaps = [2]f32{ s.column_gap.of(inner[0] orelse 0), s.row_gap.of(inner[1] orelse 0) };

    var list: std.ArrayList(Area) = .empty;
    for (t.childrenOf(id)) |child| {
        const cs = t.nodes.items(.style)[child];
        if (!inFlow(cs)) continue;
        try list.append(t.scratch.allocator(), .{ .id = child, .order = cs.order, .margin = margins(cs, null), .pb = paddingBorder(cs, null), .self_align = .{
            if (cs.justify_self == .auto) s.justify_items else cs.justify_self,
            if (cs.align_self == .auto) s.align_items else cs.align_self,
        } });
    }
    const areas = list.items;
    stableSort(Area, areas, struct {
        fn lt(_: void, a: Area, b: Area) bool {
            return a.order < b.order;
        }
    }.lt);
    var counts: [2]u32 = .{ 0, 0 };
    try t.placeItems(areas, s, &counts);
    const cols = try t.gridTracks(s.grid_template_columns, s.grid_auto_columns, counts[0], inner[0]);
    const rows = try t.gridTracks(s.grid_template_rows, s.grid_auto_rows, counts[1], inner[1]);
    for (areas) |*a| {
        var h = gaps[1] * @as(f32, @floatFromInt(a.span[1] - 1));
        for (rows[a.start[1]..][0..a.span[1]]) |r| {
            if (r.min != .len or r.max != .len) break;
            h += r.min.len.definite(inner[1]).?;
        } else a.set_height = h;
    }
    try t.sizeTracks(cols, areas, 0, inner[0], inner_avail[0], gaps[0], null, gaps[1], s.justify_content == .stretch);
    // Percentages in an item are of its area, whose width is known from here on.
    for (areas) |*a| {
        const cs = t.nodes.items(.style)[a.id];
        a.cb[0] = spanSize(cols, a.start[0], a.span[0], gaps[0]);
        a.margin = margins(cs, a.cb[0]);
        a.pb = paddingBorder(cs, a.cb[0]);
    }
    // A height that was only the content's makes the same rows again.
    const height = if (percentHeight(s, known, cb, avail, pb) != null) inner[1] else for (s.grid_template_rows) |r| {
        if (r != .fr and r != .auto and r != .min_content and r != .max_content) break inner[1];
    } else null;
    try t.sizeTracks(rows, areas, 1, height, inner_avail[1], gaps[1], cols, gaps[0], s.align_content == .stretch);
    if (height == null) {
        // The room a min height leaves is shared out, as a set height's is.
        const total = spanSize(rows, 0, @intCast(rows.len), gaps[1]) + along(pb, 1);
        const limited = clamp(total, minMax(s, 1, cb[1], pb));
        if (limited > total) try t.sizeTracks(rows, areas, 1, limited - along(pb, 1), inner_avail[1], gaps[1], cols, gaps[0], s.align_content == .stretch);
    }

    var out: [2]f32 = undefined;
    const tracks = [2][]GridTrack{ cols, rows };
    for (0..2) |i| {
        const a: u1 = @intCast(i);
        const total = spanSize(tracks[i], 0, @intCast(tracks[i].len), gaps[i]);
        out[i] = size[i] orelse finish(s, a, total, pb, cb);
        // Content distribution of the tracks in the grid's content box.
        const content = out[i] - along(pb, a);
        const d = distribute(if (a == 0) s.justify_content else s.align_content, content - total, tracks[i].len);
        var pos = d[0];
        for (tracks[i]) |*tr| {
            tr.offset = pos;
            pos += tr.base + gaps[i] + d[1];
        }
    }

    if (mode == .place) {
        for (areas) |area| {
            var a = area;
            const cs = t.nodes.items(.style)[a.id];
            var room: [2]f32 = undefined;
            var origin: [2]f32 = undefined;
            for (0..2) |i| {
                const ax: u1 = @intCast(i);
                const first = tracks[i][a.start[i]];
                const last = tracks[i][a.start[i] + a.span[i] - 1];
                origin[i] = first.offset;
                a.cb[i] = last.offset + last.base - first.offset;
                room[i] = a.cb[i].? - marginsAlong(a.margin, ax);
            }
            var k: [2]?f32 = .{ null, null };
            for (0..2) |i| {
                const ax: u1 = @intCast(i);
                if (sizeAt(cs, ax, a.cb[i], a.pb)) |v| {
                    k[i] = clamp(@max(v, along(a.pb, ax)), minMax(cs, ax, a.cb[i], a.pb));
                } else {
                    k[i] = t.stretchedSize(a, ax, room[i]);
                }
            }
            if (k[0] == null) {
                // Shrink to fit the area.
                const max_c = try t.contribution(a, 0, .max_content, a.cb[1]) - marginsAlong(a.margin, 0);
                const min_c = try t.contribution(a, 0, .min_content, a.cb[1]) - marginsAlong(a.margin, 0);
                k[0] = @min(max_c, @max(min_c, room[0]));
            }
            const settled = k[1] != null;
            if (k[1] == null) {
                k[1] = (try t.layout(a.id, .{ k[0], null }, a.cb, .{ .{ .definite = k[0].? }, .max_content }, .size))[1];
            }
            const got = try t.layout(a.id, k, a.cb, .{ .{ .definite = k[0].? }, if (settled) .{ .definite = k[1].? } else .max_content }, .place);
            var r: Rect = .{ .w = got[0], .h = got[1] };
            var xy: [2]f32 = undefined;
            for (0..2) |i| {
                const ax: u1 = @intCast(i);
                const ms = a.margin[startSide(ax)];
                const me = a.margin[endSide(ax)];
                const free = room[i] - got[i];
                const off = autoOffset(ms, me, free) orelse switch (a.self_align[i]) {
                    .end => free,
                    .center => free / 2,
                    else => 0,
                };
                xy[i] = origin[i] + (ms orelse 0) + off;
            }
            r.x = pb[left] + xy[0];
            r.y = pb[top] + xy[1];
            offsetRelative(&r, cs, .{ a.cb[0].?, a.cb[1].? });
            t.nodes.items(.rect)[a.id] = r;
        }
        t.takeBaseline(id, if (areas.len > 0) areas[0].id else null);
        t.setContent(id, pb, out);
    }
    return out;
}

/// Places absolute and fixed boxes against their containing block: the padding box of the
/// nearest positioned ancestor (or transformed/backdrop-blurred ancestor, which also traps
/// `position: fixed`), or the viewport. `origin` is `id`'s border box in viewport space.
fn placeAbsolute(t: *Tree, id: NodeId, origin: [2]f32, cb: Containing, fixed_cb: Containing, viewport: Rect, is_root: bool) Error!void {
    if (!is_root and !t.nodes.items(.has_abs)[id]) return;
    const styles = t.nodes.items(.style);
    const s = styles[id];
    if (s.display == .none) return;
    const is_fixed_cb = !s.transform.isIdentity() or s.backdrop_blur > 0;
    const id_rect = t.nodes.items(.rect)[id];
    const padding_box: Rect = .{
        .x = origin[0] + s.border.left,
        .y = origin[1] + s.border.top,
        .w = @max(0, id_rect.w - s.border.left - s.border.right - s.gutter[0]),
        .h = @max(0, id_rect.h - s.border.top - s.border.bottom - s.gutter[1]),
    };
    const own: Containing = .{ .rect = padding_box, .id = id };
    const own_cb = if (s.position != .static or is_fixed_cb or is_root) own else cb;
    const own_fixed_cb = if (is_fixed_cb) own else fixed_cb;
    // Its padding is of the box it was laid out in, not the one its absolute children are.
    const pb = paddingBorder(s, t.nodes.items(.placed)[id].cb[0]);
    for (t.childrenOf(id)) |child| {
        const cs = styles[child];
        if (cs.display == .none) continue;
        const is_abs = cs.position == .absolute or cs.position == .fixed;
        if (!t.nodes.items(.has_abs)[child] and !is_abs) continue;
        const top_layer = t.nodes.items(.top_layer)[child];
        const child_fixed: Containing = switch (top_layer) {
            .none => own_fixed_cb,
            .viewport => .{ .rect = viewport },
            .room => |r| .{ .rect = .{ .w = r[0], .h = r[1] } },
        };
        if (is_abs) {
            const box = if (cs.position == .fixed) child_fixed else own_cb;
            try t.absolute(child, box.rect, staticPosition(t, id, child, origin, pb, if (box.id == id) padding_box else null), origin);
            // The box that holds it scrolls to it.
            if (box.id != no_node) {
                const r = t.nodes.items(.rect)[child];
                const reach = &t.nodes.items(.content)[box.id];
                reach[0] = @max(reach[0], origin[0] + r.x + r.w - box.rect.x);
                reach[1] = @max(reach[1], origin[1] + r.y + r.h - box.rect.y);
            }
        }
        if (t.nodes.items(.count)[child] > 0 and t.nodes.items(.has_abs)[child]) {
            const r = t.nodes.items(.rect)[child];
            try t.placeAbsolute(child, .{ origin[0] + r.x, origin[1] + r.y }, own_cb, child_fixed, viewport, false);
        }
    }
}

const TopLayer = union(enum) { none, viewport, room: [2]f32 };

/// What an absolute box is placed against: a box's padding box, or the viewport.
const Containing = struct { rect: Rect, id: NodeId = no_node };

/// Where an absolute box goes when no inset places it: where it would start in flow, or in a
/// flex container where it would be as the only item, aligned by `justify-content` and
/// `align-self`.
const Static = struct {
    at: [2]f32,
    room: [2]f32 = .{ 0, 0 },
    /// The fraction of the room left over that goes before the box, per axis.
    alignment: [2]f32 = .{ 0, 0 },
};

fn staticPosition(t: *const Tree, parent: NodeId, child: NodeId, origin: [2]f32, pb: [4]f32, containing: ?Rect) Static {
    const s = t.nodes.items(.style)[parent];
    const r = t.nodes.items(.rect)[parent];
    var out: Static = .{ .at = .{ origin[0] + pb[left], origin[1] + pb[top] }, .room = .{ r.w - along(pb, 0), r.h - along(pb, 1) } };
    const cs = t.nodes.items(.style)[child];
    switch (s.display) {
        .flex, .inline_flex => {},
        .grid, .inline_grid => {
            // In the grid that contains it, its area is the padding box.
            if (containing) |r_cb| out = .{ .at = .{ r_cb.x, r_cb.y }, .room = .{ r_cb.w, r_cb.h } };
            const selves = [2]style.Align{
                if (cs.justify_self == .auto) s.justify_items else cs.justify_self,
                if (cs.align_self == .auto) s.align_items else cs.align_self,
            };
            for (selves, &out.alignment) |al, *a| a.* = switch (al) {
                .center => 0.5,
                .end => 1,
                else => 0,
            };
            return out;
        },
        else => {
            const at = t.nodes.items(.static)[child];
            out.at = .{ origin[0] + at[0], origin[1] + at[1] };
            return out;
        },
    }
    const ma: u1 = if (s.flex_direction == .row or s.flex_direction == .row_reverse) 0 else 1;
    const reverse = s.flex_direction == .row_reverse or s.flex_direction == .column_reverse;
    const main: f32 = switch (s.justify_content) {
        .center, .space_around, .space_evenly => 0.5,
        .end => 1,
        else => 0,
    };
    out.alignment[ma] = if (reverse) 1 - main else main;
    const across: f32 = switch (if (cs.align_self == .auto) s.align_items else cs.align_self) {
        .center => 0.5,
        .end => 1,
        else => 0,
    };
    out.alignment[1 - ma] = if (s.flex_wrap == .wrap_reverse) 1 - across else across;
    return out;
}

fn absolute(t: *Tree, id: NodeId, cb: Rect, static: Static, parent_origin: [2]f32) Error!void {
    const s = t.nodes.items(.style)[id];
    const size: [2]f32 = .{ cb.w, cb.h };
    const m = margins(s, cb.w);
    const pb = paddingBorder(s, cb.w);
    const insets = [4]?f32{ s.inset.top.definite(cb.h), s.inset.right.definite(cb.w), s.inset.bottom.definite(cb.h), s.inset.left.definite(cb.w) };
    var known: [2]?f32 = undefined;
    for (0..2) |i| {
        const a: u1 = @intCast(i);
        known[i] = styled(s, a, size[i], cb.w);
        // Its aspect ratio gives its height before its insets do.
        if (known[i] == null and selfPart(s, a) == null and !(a == 1 and s.aspect_ratio > 0 and known[0] != null)) {
            if (insets[startSide(a)]) |st| if (insets[endSide(a)]) |en| {
                const filled = clamp(@max(0, size[i] - st - en) - marginsAlong(m, a), minMax(s, a, size[i], pb));
                known[i] = if (a == 0 and s.aspect_ratio > 0) acrossLimits(s, filled, .{ cb.w, cb.h }, pb) else filled;
            };
        }
    }
    const cbs: [2]?f32 = .{ cb.w, cb.h };
    if (known[0] == null) {
        // Shrink to fit: the content's width, within what the insets leave.
        const free = if (insets[left] != null or insets[right] != null) size[0] - (insets[left] orelse 0) - (insets[right] orelse 0) else blk: {
            // From where it would start in flow to the far side.
            const x = static.at[0] + static.alignment[0] * static.room[0];
            const before = x - cb.x;
            const after = cb.x + cb.w - x;
            break :blk if (static.alignment[0] == 0) after else if (static.alignment[0] == 1) before else 2 * @min(before, after);
        };
        const room = free - marginsAlong(m, 0);
        const max_c = (try t.layout(id, .{ null, known[1] }, cbs, .{ .max_content, .max_content }, .size))[0];
        const min_c = (try t.layout(id, .{ null, known[1] }, cbs, .{ .min_content, .max_content }, .size))[0];
        known[0] = clamp(@min(max_c, @max(min_c, room)), minMax(s, 0, size[0], pb));
    }
    const got = try t.layout(id, known, cbs, .{ .{ .definite = known[0].? }, if (known[1]) |h| .{ .definite = h } else .max_content }, .place);
    var pos: [2]f32 = undefined;
    for (0..2) |i| {
        const a: u1 = @intCast(i);
        const start = if (a == 0) cb.x else cb.y;
        const ms = m[startSide(a)];
        const me = m[endSide(a)];
        const outer = got[i] + marginsAlong(m, a);
        pos[i] = if (insets[startSide(a)]) |st| at: {
            const en = insets[endSide(a)] orelse break :at start + st + (ms orelse 0);
            const free = @max(0, size[i] - st - en) - outer;
            // `margin: auto` takes what the insets and the size leave: half on each side.
            if (ms == null) break :at start + st + if (me != null) free else if (a == 0) @max(0, free) / 2 else free / 2;
            const part = if (me == null) null else selfPart(s, a);
            const at = st + (part orelse 0) * free;
            // Aligned and too large for the room between its insets, it stays in the box if it fits.
            break :at start + ms.? + if (part != null and free < 0) @max(@min(0, st), @min(at, @max(size[i], size[i] - en) - outer)) else at;
        } else if (insets[endSide(a)]) |en|
            start + size[i] - en - got[i] - (me orelse 0)
        else
            static.at[i] + static.alignment[i] * (static.room[i] - outer) + (ms orelse 0);
    }
    t.nodes.items(.rect)[id] = .{ .x = pos[0] - parent_origin[0], .y = pos[1] - parent_origin[1], .w = got[0], .h = got[1] };
}

/// The part of the room between its insets that goes before an absolute box aligned in it;
/// null when it fills it.
fn selfPart(s: *const Computed, axis: u1) ?f32 {
    return switch (if (axis == 0) s.justify_self else s.align_self) {
        .start => 0,
        .center => 0.5,
        .end => 1,
        .auto, .stretch, .baseline => null,
    };
}

const testing = std.testing;

/// A leaf of text-like content: words of `word` px that wrap.
const Words = struct {
    word: f32,
    count: f32,
    line: f32 = 10,

    fn measure(ctx: *anyopaque, _: ?*const anyopaque, known: [2]?f32, avail: [2]Avail) Error![2]f32 {
        const w: *Words = @ptrCast(@alignCast(ctx));
        const full = w.word * w.count;
        const width = known[0] orelse switch (avail[0]) {
            .min_content => w.word,
            .max_content => full,
            .definite => |d| @min(full, @max(w.word, d)),
        };
        const per_line = @max(1, @floor(width / w.word));
        return .{ width, known[1] orelse @ceil(w.count / per_line) * w.line };
    }

    fn leaf(w: *Words) Measure {
        return .{ .ctx = w, .f = measure };
    }
};

fn expectRect(t: *const Tree, id: NodeId, x: f32, y: f32, w: f32, h: f32) !void {
    const r = t.rect(id);
    try testing.expectEqualDeep(Rect{ .x = x, .y = y, .w = w, .h = h }, r);
}

test "a leaf's max-width sets the width its height is measured at" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    // A 400x200 picture in a 100 wide column keeps its aspect.
    const Picture = struct {
        fn measure(_: *anyopaque, _: ?*const anyopaque, known: [2]?f32, _: [2]Avail) Error![2]f32 {
            if (known[0]) |w| return .{ w, w / 2 };
            return .{ 400, 200 };
        }
    };
    var dummy: u8 = 0;
    const root_s: Computed = .{ .display = .flex, .flex_direction = .column, .align_items = .start };
    const pic_s: Computed = .{ .max_width = .{ .pct = 100, .rel = true } };
    const root = try t.add(&root_s, null);
    const pic = try t.add(&pic_s, .{ .ctx = &dummy, .f = Picture.measure });
    try t.setChildren(root, &.{pic});
    try t.compute(root, .{ 100, 300 }, null);
    try expectRect(&t, pic, 0, 0, 100, 50);
}

test "flex row: grow, fixed basis, gap, padding and centered cross" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const root_s: Computed = .{ .display = .flex, .padding = .all(.{ .px = 10 }), .column_gap = .{ .px = 8 }, .align_items = .center };
    const a_s: Computed = .{ .width = .{ .px = 100 }, .height = .{ .px = 20 }, .flex_shrink = 0 };
    const b_s: Computed = .{ .flex_grow = 1, .height = .{ .px = 40 } };
    const c_s: Computed = .{ .flex_grow = 2, .height = .{ .px = 30 } };
    const root = try t.add(&root_s, null);
    const a = try t.add(&a_s, null);
    const b = try t.add(&b_s, null);
    const c = try t.add(&c_s, null);
    try t.setChildren(root, &.{ a, b, c });
    try t.compute(root, .{ 400, 100 }, null);
    // 380 inner - 100 - 2 gaps of 8 = 264 free, split 1:2.
    try expectRect(&t, a, 10, 40, 100, 20);
    try expectRect(&t, b, 118, 30, 88, 40);
    try expectRect(&t, c, 214, 35, 176, 30);
}

test "flex shrink weights by base size and stops at min-content" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    var words: Words = .{ .word = 50, .count = 4 };
    const root_s: Computed = .{ .display = .flex, .width = .{ .px = 300 } };
    const a_s: Computed = .{ .flex_basis = .{ .px = 200 } };
    const root = try t.add(&root_s, null);
    const a = try t.add(&a_s, null);
    const b = try t.add(&.{}, words.leaf());
    try t.setChildren(root, &.{ a, b });
    try t.compute(root, .{ 1000, 500 }, null);
    // b's base is its max-content 200; the 100 over is taken in proportion to base.
    try expectRect(&t, a, 0, 0, 150, 500);
    try expectRect(&t, b, 150, 0, 150, 500);

    // Into 120 px, b stops at one word (80) and a takes the rest of the shrink.
    var wide: Words = .{ .word = 80, .count = 4 };
    const narrow_s: Computed = .{ .display = .flex, .width = .{ .px = 120 } };
    t.setStyle(root, &narrow_s);
    t.nodes.items(.measure)[b] = wide.leaf();
    t.markDirty(b);
    t.markDirty(root);
    try t.compute(root, .{ 1000, 500 }, null);
    try testing.expectEqual(@as(f32, 80), t.rect(b).w);
    try testing.expectEqual(@as(f32, 40), t.rect(a).w);
}

test "flex wrap, space-between and auto margins" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const root_s: Computed = .{ .display = .flex, .flex_wrap = .wrap, .width = .{ .px = 90 }, .justify_content = .space_between, .align_items = .start, .align_content = .start };
    const item: Computed = .{ .width = .{ .px = 40 }, .height = .{ .px = 10 } };
    const pushed: Computed = .{ .width = .{ .px = 20 }, .height = .{ .px = 10 }, .margin = .{ .top = .zero, .right = .zero, .bottom = .zero, .left = .auto_ } };
    const root = try t.add(&root_s, null);
    var ids: [3]NodeId = undefined;
    ids[0] = try t.add(&item, null);
    ids[1] = try t.add(&item, null);
    ids[2] = try t.add(&pushed, null);
    try t.setChildren(root, &ids);
    try t.compute(root, .{ 500, 500 }, null);
    try expectRect(&t, ids[0], 0, 0, 40, 10);
    try expectRect(&t, ids[1], 50, 0, 40, 10);
    // Wrapped to the second line, pushed right by its auto margin.
    try expectRect(&t, ids[2], 70, 10, 20, 10);
}

test "items as wide as their line shrink to share it, by their bases" {
    // The clone bar: a field `width: 100%; flex: 1 1 auto` beside one `flex: 0 1 220px`.
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const root_s: Computed = .{ .display = .flex, .width = .{ .px = 600 } };
    const wide: Computed = .{ .width = .{ .pct = 100 }, .height = .{ .px = 10 }, .flex_grow = 1 };
    const token: Computed = .{ .width = .{ .pct = 100 }, .height = .{ .px = 10 }, .flex_basis = .{ .px = 200 } };
    const root = try t.add(&root_s, null);
    var ids: [2]NodeId = undefined;
    ids[0] = try t.add(&wide, null);
    ids[1] = try t.add(&token, null);
    try t.setChildren(root, &ids);
    try t.compute(root, .{ 800, 500 }, null);
    // 200 over, shared as 600 to 200: 150 and 50 off.
    try expectRect(&t, ids[0], 0, 0, 450, 10);
    try expectRect(&t, ids[1], 450, 0, 150, 10);
}

test "inline-level boxes sit on lines of the block's strut, by their bottom when they have no baseline" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    // A strut of 14 above and 4 below, as 14 px Outfit gives.
    t.strut = struct {
        fn f(_: ?*const anyopaque, _: *const Computed) [2]f32 {
            return .{ 14, 4 };
        }
    }.f;
    const root_s: Computed = .{};
    const block_s: Computed = .{ .width = .{ .px = 100 }, .text_align = .center };
    const box: Computed = .{ .display = .inline_flex, .width = .{ .px = 40 }, .height = .{ .px = 16 } };
    const root = try t.add(&root_s, null);
    const blk = try t.add(&block_s, null);
    try t.setChildren(root, &.{blk});
    var ids: [3]NodeId = undefined;
    for (&ids) |*i| i.* = try t.add(&box, null);
    try t.setChildren(blk, &ids);
    try t.compute(root, .{ 500, 500 }, null);
    // Two fit a line, the third wraps. Each line is 16 above the baseline and 4 below.
    try expectRect(&t, ids[0], 10, 0, 40, 16);
    try expectRect(&t, ids[1], 50, 0, 40, 16);
    try expectRect(&t, ids[2], 30, 20, 40, 16);
    try testing.expectEqual(@as(f32, 40), t.rect(blk).h);
}

test "block flow collapses sibling margins and centers with auto margins" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const root_s: Computed = .{ .padding = .all(.{ .px = 5 }) };
    const a_s: Computed = .{ .height = .{ .px = 10 }, .margin = .{ .top = .zero, .right = .zero, .bottom = .{ .px = 20 }, .left = .zero } };
    const b_s: Computed = .{ .height = .{ .px = 10 }, .width = .{ .pct = 50 }, .margin = .{ .top = .{ .px = 12 }, .right = .auto_, .bottom = .zero, .left = .auto_ } };
    const root = try t.add(&root_s, null);
    const a = try t.add(&a_s, null);
    const b = try t.add(&b_s, null);
    try t.setChildren(root, &.{ a, b });
    try t.compute(root, .{ 210, 300 }, null);
    try expectRect(&t, a, 5, 5, 200, 10);
    try expectRect(&t, b, 55, 35, 100, 10);
}

test "margins collapse through a plain block's edges, and stop at padding, scrolling and flex" {
    const item_s: Computed = .{ .height = .{ .px = 10 }, .margin = .{ .top = .{ .px = 8 }, .right = .zero, .bottom = .{ .px = 15 }, .left = .zero } };
    const Case = struct { wrap: Computed, y: f32, h: f32, after: f32 };
    const margin6: @FieldType(Computed, "margin") = .{ .top = .{ .px = 6 }, .right = .zero, .bottom = .{ .px = 6 }, .left = .zero };
    for ([_]Case{
        // The wrap starts at its child's margin and ends at its edge; 15 shows below, not 21.
        .{ .wrap = .{ .margin = margin6 }, .y = 13, .h = 10, .after = 38 },
        .{ .wrap = .{ .margin = margin6, .padding = .{ .top = .{ .px = 1 }, .right = .zero, .bottom = .{ .px = 1 }, .left = .zero } }, .y = 11, .h = 35, .after = 52 },
        .{ .wrap = .{ .margin = margin6, .overflow_y = .auto }, .y = 11, .h = 33, .after = 50 },
        .{ .wrap = .{ .margin = margin6, .display = .flex }, .y = 11, .h = 33, .after = 50 },
        // A height of its own keeps the last margin in.
        .{ .wrap = .{ .margin = margin6, .height = .{ .px = 40 } }, .y = 13, .h = 40, .after = 59 },
    }) |c| {
        var t: Tree = .init(testing.allocator);
        defer t.deinit();
        const root = try t.add(&.{ .padding = .all(.{ .px = 5 }) }, null);
        const wrap = try t.add(&c.wrap, null);
        const inner = try t.add(&.{}, null);
        const item = try t.add(&item_s, null);
        const after = try t.add(&.{ .height = .{ .px = 10 } }, null);
        try t.setChildren(inner, &.{item});
        try t.setChildren(wrap, &.{inner});
        try t.setChildren(root, &.{ wrap, after });
        try t.compute(root, .{ 100, 300 }, null);
        try testing.expectEqual([3]f32{ c.y, c.h, c.after }, [3]f32{ t.rect(wrap).y, t.rect(wrap).h, t.rect(after).y });
    }
}

test "scrolling ends past the last child's margin, its own or one that passes its edge" {
    const item_s: Computed = .{ .height = .{ .px = 90 }, .margin = .{ .top = .zero, .right = .zero, .bottom = .{ .px = 15 }, .left = .zero } };
    for ([_]Computed{ .{ .overflow_y = .auto }, .{ .overflow_y = .auto, .display = .flex, .flex_direction = .column } }) |scroll| {
        var s = scroll;
        s.height = .{ .px = 50 };
        s.padding = .all(.{ .px = 4 });
        var t: Tree = .init(testing.allocator);
        defer t.deinit();
        const root = try t.add(&s, null);
        const inner = try t.add(&.{ .flex_shrink = 0 }, null);
        const item = try t.add(&item_s, null);
        try t.setChildren(inner, &.{item});
        try t.setChildren(root, &.{inner});
        try t.compute(root, .{ 100, 50 }, null);
        try testing.expectEqual(@as(f32, 4 + 90 + 15 + 4), t.contentSize(root)[1]);
    }
}

test "absolute boxes use the nearest positioned ancestor; relative boxes shift" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const root_s: Computed = .{ .display = .flex, .padding = .all(.{ .px = 10 }) };
    const panel_s: Computed = .{ .position = .relative, .width = .{ .px = 200 }, .height = .{ .px = 100 }, .border = .all(1), .inset = .{ .top = .{ .px = 3 }, .right = .auto_, .bottom = .auto_, .left = .auto_ } };
    const wrap_s: Computed = .{ .padding = .all(.{ .px = 7 }) };
    const badge_s: Computed = .{ .position = .absolute, .width = .{ .px = 20 }, .height = .{ .px = 10 }, .inset = .{ .top = .{ .px = 0 }, .right = .{ .px = 4 }, .bottom = .auto_, .left = .auto_ } };
    const fill_s: Computed = .{ .position = .absolute, .inset = .all(.{ .px = 0 }) };
    const root = try t.add(&root_s, null);
    const panel = try t.add(&panel_s, null);
    const wrap = try t.add(&wrap_s, null);
    const badge = try t.add(&badge_s, null);
    const fill = try t.add(&fill_s, null);
    try t.setChildren(root, &.{panel});
    try t.setChildren(panel, &.{wrap});
    try t.setChildren(wrap, &.{ badge, fill });
    try t.compute(root, .{ 400, 300 }, null);
    try expectRect(&t, panel, 10, 13, 200, 100);
    // Against the panel's padding box, which wrap's border box starts at.
    try expectRect(&t, badge, 198 - 4 - 20, 0, 20, 10);
    try expectRect(&t, fill, 0, 0, 198, 98);
}

test "text wraps to the width a flex item is given and its height follows" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    var words: Words = .{ .word = 30, .count = 10 };
    const root_s: Computed = .{ .display = .flex, .flex_direction = .column, .width = .{ .px = 95 } };
    const root = try t.add(&root_s, null);
    const p = try t.add(&.{}, words.leaf());
    try t.setChildren(root, &.{p});
    try t.compute(root, .{ 500, 500 }, null);
    // Stretched to 95: 3 words a line, 4 lines.
    try expectRect(&t, p, 0, 0, 95, 40);
    try expectRect(&t, root, 0, 0, 95, 500);
}

/// Lays out `grid` with `items` inside a viewport-filling root and checks each item's rect, as
/// Chromium places them (`getBoundingClientRect` relative to the grid).
fn expectGrid(grid_s: Computed, item_styles: []const Computed, measures: []const ?Measure, want: []const [4]f32) !void {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const root = try t.add(&.{}, null);
    const g = try t.add(&grid_s, null);
    try t.setChildren(root, &.{g});
    var ids: [8]NodeId = undefined;
    for (item_styles, 0..) |*s, i| ids[i] = try t.add(s, if (i < measures.len) measures[i] else null);
    try t.setChildren(g, ids[0..item_styles.len]);
    try t.compute(root, .{ 1000, 500 }, null);
    for (want, 0..) |w, i| try expectRect(&t, ids[i], w[0], w[1], w[2], w[3]);
}

fn px(v: f32) Length {
    return .{ .px = v };
}

const minmax0fr: Computed.Track = .{ .minmax = .{ .min = .{ .len = .zero }, .max = .{ .fr = 1 } } };

test "grid: fixed, minmax(0, 1fr) and auto columns, rows stretch" {
    var words: Words = .{ .word = 20, .count = 3 };
    try expectGrid(.{
        .display = .grid,
        .grid_template_columns = &.{ .{ .len = px(30) }, minmax0fr, .auto },
        .column_gap = px(8),
        .width = px(300),
    }, &.{ .{ .height = px(10) }, .{ .height = px(20) }, .{} }, &.{ null, null, words.leaf() }, &.{
        .{ 0, 0, 30, 10 }, .{ 38, 0, 194, 20 }, .{ 240, 0, 60, 20 },
    });
}

test "grid: 1fr does not shrink below its content's min-content" {
    var words: Words = .{ .word = 80, .count = 2 };
    try expectGrid(.{
        .display = .grid,
        .grid_template_columns = &.{ .{ .fr = 1 }, .{ .fr = 1 }, .{ .fr = 1 }, .{ .fr = 1 } },
        .width = px(200),
    }, &.{ .{}, .{}, .{}, .{} }, &.{words.leaf()}, &.{
        .{ 0, 0, 80, 20 }, .{ 80, 0, 40, 20 }, .{ 120, 0, 40, 20 }, .{ 160, 0, 40, 20 },
    });
}

test "grid: auto rows with row and column gaps; sized items do not stretch" {
    try expectGrid(.{
        .display = .grid,
        .grid_template_columns = &.{ minmax0fr, minmax0fr },
        .row_gap = px(6),
        .column_gap = px(10),
        .width = px(210),
    }, &.{ .{ .height = px(10) }, .{ .height = px(30) }, .{ .height = px(20) }, .{ .height = px(5) }, .{ .height = px(8) } }, &.{}, &.{
        .{ 0, 0, 100, 10 }, .{ 110, 0, 100, 30 }, .{ 0, 36, 100, 20 }, .{ 110, 36, 100, 5 }, .{ 0, 62, 100, 8 },
    });
}

test "grid: an item spanning from line 2 to the last" {
    try expectGrid(.{
        .display = .grid,
        .grid_template_columns = &.{ .{ .len = px(106) }, minmax0fr, .{ .len = px(50) } },
        .width = px(300),
    }, &.{ .{ .height = px(10) }, .{ .height = px(10), .grid_column = .{ .start = 2, .end = -1 } }, .{ .height = px(10) } }, &.{}, &.{
        .{ 0, 0, 106, 10 }, .{ 106, 0, 194, 10 }, .{ 0, 10, 106, 10 },
    });
}

test "grid: column flow fills fixed rows, then adds 1fr columns" {
    try expectGrid(.{
        .display = .grid,
        .grid_template_rows = &.{ .{ .len = px(10) }, .{ .len = px(10) }, .{ .len = px(10) } },
        .grid_auto_flow = .column,
        .grid_auto_columns = &.{.{ .fr = 1 }},
        .width = px(100),
    }, &.{ .{}, .{}, .{}, .{}, .{} }, &.{}, &.{
        .{ 0, 0, 50, 10 }, .{ 0, 10, 50, 10 }, .{ 0, 20, 50, 10 }, .{ 50, 0, 50, 10 }, .{ 50, 10, 50, 10 },
    });
}

test "grid: place-items center, with an item aligned to the end and the start" {
    try expectGrid(.{
        .display = .grid,
        .grid_template_columns = &.{ .{ .fr = 1 }, .{ .fr = 1 } },
        .align_items = .center,
        .justify_items = .center,
        .width = px(200),
        .height = px(100),
    }, &.{ .{ .width = px(20), .height = px(10) }, .{ .width = px(30), .height = px(20), .justify_self = .end, .align_self = .start } }, &.{}, &.{
        .{ 40, 45, 20, 10 }, .{ 170, 0, 30, 20 },
    });
}

test "grid: a track whose minimum exceeds its fr share stops flexing" {
    try expectGrid(.{
        .display = .grid,
        .grid_template_columns = &.{
            .{ .minmax = .{ .min = .{ .len = px(280) }, .max = .{ .fr = 1 } } },
            .{ .minmax = .{ .min = .{ .len = .zero }, .max = .{ .fr = 1.5 } } },
        },
        .width = px(400),
    }, &.{ .{ .height = px(10) }, .{ .height = px(10) } }, &.{}, &.{
        .{ 0, 0, 280, 10 }, .{ 280, 0, 120, 10 },
    });
}

test "grid: table columns share room by what their content could use, then by its size" {
    const cols = [_]Computed.Track{ .table, .table };
    // 20 to 40 wide, and 40 to 120.
    var short: Words = .{ .word = 20, .count = 2 };
    var long: Words = .{ .word = 40, .count = 3 };
    const Case = struct { width: f32, want: [2][4]f32 };
    for ([_]Case{
        .{ .width = 110, .want = .{ .{ 0, 0, 30, 20 }, .{ 30, 0, 80, 20 } } },
        .{ .width = 320, .want = .{ .{ 0, 0, 80, 10 }, .{ 80, 0, 240, 10 } } },
        .{ .width = 50, .want = .{ .{ 0, 0, 20, 30 }, .{ 20, 0, 40, 30 } } },
    }) |c| try expectGrid(.{ .display = .grid, .width = px(c.width), .grid_template_columns = &cols }, &.{ .{}, .{} }, &.{ short.leaf(), long.leaf() }, &c.want);
}

test "grid: a 0fr row holds a clipped item at zero height" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const root = try t.add(&.{}, null);
    const g = try t.add(&.{ .display = .grid, .grid_template_rows = &.{.{ .fr = 0 }}, .width = px(100) }, null);
    const item = try t.add(&.{ .overflow_x = .hidden, .overflow_y = .hidden, .min_height = .zero }, null);
    const content = try t.add(&.{ .height = px(50) }, null);
    try t.setChildren(root, &.{g});
    try t.setChildren(g, &.{item});
    try t.setChildren(item, &.{content});
    try t.compute(root, .{ 1000, 500 }, null);
    try expectRect(&t, item, 0, 0, 100, 0);
}

test "grid: an auto column takes its max-content, 1fr the rest" {
    var a: Words = .{ .word = 80, .count = 3 };
    var b: Words = .{ .word = 20, .count = 2 };
    try expectGrid(.{
        .display = .grid,
        .grid_template_columns = &.{ .{ .fr = 1 }, .auto },
        .width = px(200),
    }, &.{ .{}, .{} }, &.{ a.leaf(), b.leaf() }, &.{
        .{ 0, 0, 160, 20 }, .{ 160, 0, 40, 20 },
    });
}

test "a flex item that does not stretch fits its content in the cross axis" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    // A column centered in a column, holding a fixed box and an absolute one.
    const rail_s: Computed = .{ .display = .flex, .flex_direction = .column, .align_items = .center, .width = .{ .px = 58 } };
    const nav_s: Computed = .{ .display = .flex, .flex_direction = .column, .position = .relative };
    const btn_s: Computed = .{ .width = .{ .px = 42 }, .height = .{ .px = 42 }, .position = .relative };
    const tip_s: Computed = .{ .position = .absolute, .width = .{ .px = 80 }, .height = .{ .px = 10 } };
    const rail = try t.add(&rail_s, null);
    const nav_n = try t.add(&nav_s, null);
    const btn = try t.add(&btn_s, null);
    const tip = try t.add(&tip_s, null);
    try t.setChildren(rail, &.{nav_n});
    try t.setChildren(nav_n, &.{btn});
    try t.setChildren(btn, &.{tip});
    try t.compute(rail, .{ 500, 500 }, null);
    try expectRect(&t, nav_n, 8, 0, 42, 42);
}

test "a filled block keeps its max-width, a single flex line its min-height, abspos centers in flex" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const root_s: Computed = .{ .width = .{ .px = 300 } };
    const page_s: Computed = .{ .max_width = .{ .px = 200 }, .height = .{ .px = 10 }, .margin = .{ .top = .zero, .right = .auto_, .bottom = .zero, .left = .auto_ } };
    const bar_s: Computed = .{ .display = .flex, .align_items = .center, .min_height = .{ .px = 60 }, .padding = .{ .top = .{ .px = 10 }, .right = .zero, .bottom = .{ .px = 6 }, .left = .zero } };
    const item_s: Computed = .{ .width = .{ .px = 20 }, .height = .{ .px = 34 } };
    const btn_s: Computed = .{ .display = .flex, .justify_content = .center, .align_items = .center, .position = .relative, .width = .{ .px = 38 }, .height = .{ .px = 38 } };
    const icon_s: Computed = .{ .position = .absolute, .width = .{ .px = 18 }, .height = .{ .px = 18 } };
    const root = try t.add(&root_s, null);
    const page = try t.add(&page_s, null);
    const bar = try t.add(&bar_s, null);
    const item = try t.add(&item_s, null);
    const btn = try t.add(&btn_s, null);
    const icon = try t.add(&icon_s, null);
    try t.setChildren(root, &.{ page, bar, btn });
    try t.setChildren(bar, &.{item});
    try t.setChildren(btn, &.{icon});
    try t.compute(root, .{ 300, 500 }, null);
    try expectRect(&t, page, 50, 0, 200, 10);
    try expectRect(&t, bar, 0, 10, 300, 60);
    try expectRect(&t, item, 0, 15, 20, 34);
    try expectRect(&t, icon, 10, 10, 18, 18);
}

test "baseline alignment in a row" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    var big: Baseline = .{ .size = .{ 100, 40 }, .baseline = 30 };
    var small: Baseline = .{ .size = .{ 50, 12 }, .baseline = 9 };
    const row_s: Computed = .{ .display = .flex, .align_items = .baseline };
    const row = try t.add(&row_s, null);
    const a = try t.add(&.{}, big.leaf());
    const b = try t.add(&.{}, small.leaf());
    try t.setChildren(row, &.{ a, b });
    try t.compute(row, .{ 400, 100 }, null);
    try expectRect(&t, a, 0, 0, 100, 40);
    try expectRect(&t, b, 100, 21, 50, 12);
    try testing.expectEqual(@as(?f32, 30), t.nodes.items(.baseline)[row]);
}

test "boxes lined up by their baselines make their line as tall as they reach" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    // One hangs 20 below the line, the other rises 30 above it: 50 together.
    var low: Baseline = .{ .size = .{ 20, 30 }, .baseline = 10 };
    var high: Baseline = .{ .size = .{ 20, 30 }, .baseline = 30 };
    const wrap: Computed = .{ .display = .flex, .align_items = .baseline };
    const root = try t.add(&.{}, null);
    const row = try t.add(&wrap, null);
    const a = try t.add(&.{}, low.leaf());
    const b = try t.add(&.{}, high.leaf());
    try t.setChildren(row, &.{ a, b });
    try t.setChildren(root, &.{row});
    try t.compute(root, .{ 200, 200 }, null);
    try expectRect(&t, row, 0, 0, 200, 50);
    try expectRect(&t, a, 0, 20, 20, 30);
    try expectRect(&t, b, 20, 0, 20, 30);
}

test "auto margins take no less than nothing, and a box no less than its padding" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const auto_x: Computed = .{ .width = px(100), .height = px(10), .margin = .{ .top = .zero, .right = .auto_, .bottom = .zero, .left = .auto_ } };
    const padded: Computed = .{ .height = px(10), .padding = .{ .top = .zero, .right = px(40), .bottom = .zero, .left = px(40) } };
    const root = try t.add(&.{ .width = px(60) }, null);
    const wide = try t.add(&auto_x, null);
    const pad = try t.add(&padded, null);
    try t.setChildren(root, &.{ wide, pad });
    try t.compute(root, .{ 200, 200 }, null);
    try expectRect(&t, wide, 0, 0, 100, 10);
    try expectRect(&t, pad, 0, 10, 80, 10);
}

test "grid items are placed by their order" {
    try expectGrid(.{
        .display = .grid,
        .grid_template_columns = &.{ .{ .len = px(40) }, .{ .len = px(40) } },
        .width = px(80),
    }, &.{
        .{ .height = px(10), .order = 1 },
        .{ .height = px(10) },
    }, &.{}, &.{
        .{ 40, 0, 40, 10 },
        .{ 0, 0, 40, 10 },
    });
}

const Baseline = struct {
    size: [2]f32,
    baseline: f32,

    fn measure(ctx: *anyopaque, _: ?*const anyopaque, _: [2]?f32, _: [2]Avail) Error![2]f32 {
        const b: *Baseline = @ptrCast(@alignCast(ctx));
        return b.size;
    }
    fn first(ctx: *anyopaque, _: ?*const anyopaque, _: f32) Error!?[2]f32 {
        const b: *Baseline = @ptrCast(@alignCast(ctx));
        return @splat(b.baseline);
    }
    fn leaf(b: *Baseline) Measure {
        return .{ .ctx = b, .f = measure, .baseline = first };
    }
};

test "empty grid lays out without underflow" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const g = try t.add(&.{ .display = .grid }, null);
    try t.compute(g, .{ 400, 300 }, null);
    try expectRect(&t, g, 0, 0, 400, 300);
}

test "row-locked grid items overflow explicit columns into implicit tracks" {
    try expectGrid(.{
        .display = .grid,
        .grid_template_columns = &.{ .{ .len = px(40) }, .{ .len = px(40) } },
        .grid_auto_columns = &.{.{ .len = px(40) }},
        .width = px(200),
    }, &.{
        .{ .height = px(10), .grid_row = .{ .start = 1 } },
        .{ .height = px(10), .grid_row = .{ .start = 1 } },
        .{ .height = px(10), .grid_row = .{ .start = 1 } },
    }, &.{}, &.{
        .{ 0, 0, 40, 10 },
        .{ 40, 0, 40, 10 },
        .{ 80, 0, 40, 10 },
    });
}

test "per-node cache rotates across all slots without thrashing slot 0" {
    const Counter = struct {
        calls: u32 = 0,
        fn measure(ctx: *anyopaque, _: ?*const anyopaque, known: [2]?f32, avail: [2]Avail) Error![2]f32 {
            const c: *@This() = @ptrCast(@alignCast(ctx));
            c.calls += 1;
            return .{ known[0] orelse (avail[0].value() orelse 10), known[1] orelse 10 };
        }
    };
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    var counter: Counter = .{};
    const n = try t.add(&.{}, .{ .ctx = &counter, .f = Counter.measure });
    for (0..10) |i| {
        const w: f32 = @floatFromInt(100 + i);
        _ = try t.layout(n, .{ null, null }, .{ null, null }, .{ .{ .definite = w }, .max_content }, .size);
    }
    try testing.expectEqual(@as(u32, 10), counter.calls);
    for (2..10) |i| {
        const w: f32 = @floatFromInt(100 + i);
        const got = try t.layout(n, .{ null, null }, .{ null, null }, .{ .{ .definite = w }, .max_content }, .size);
        try testing.expectEqual(w, got[0]);
    }
    try testing.expectEqual(@as(u32, 10), counter.calls);
}

test "transformed ancestor establishes containing block for absolute and fixed children" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const root_s: Computed = .{ .width = px(400), .height = px(300) };
    const box_s: Computed = .{ .width = px(200), .height = px(100), .transform = .{ .sx = 0.5, .sy = 0.5 } };
    const abs_s: Computed = .{ .position = .absolute, .inset = .{ .top = px(5), .right = px(10), .bottom = .auto_, .left = .auto_ }, .width = px(20), .height = px(10) };
    const fix_s: Computed = .{ .position = .fixed, .inset = .{ .top = .auto_, .right = .auto_, .bottom = px(5), .left = px(10) }, .width = px(20), .height = px(10) };
    const root = try t.add(&root_s, null);
    const box = try t.add(&box_s, null);
    const abs = try t.add(&abs_s, null);
    const fix = try t.add(&fix_s, null);
    try t.setChildren(root, &.{box});
    try t.setChildren(box, &.{ abs, fix });
    try t.compute(root, .{ 400, 300 }, null);
    try expectRect(&t, abs, 170, 5, 20, 10);
    try expectRect(&t, fix, 10, 85, 20, 10);
}

test "dirty subtree invalidation skips clean sibling subtrees on re-compute" {
    const Counter = struct {
        calls: u32 = 0,
        w: f32 = 50,
        fn measure(ctx: *anyopaque, _: ?*const anyopaque, known: [2]?f32, _: [2]Avail) Error![2]f32 {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.calls += 1;
            return .{ known[0] orelse self.w, known[1] orelse 20 };
        }
    };
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    var clean_c: Counter = .{ .w = 40 };
    var dirty_c: Counter = .{ .w = 60 };
    const root_s: Computed = .{ .display = .flex, .width = px(300), .height = px(100) };
    const box_s: Computed = .{ .display = .flex };
    const leaf_s: Computed = .{};
    const leaf_grown: Computed = .{ .min_width = px(120) };

    const root = try t.add(&root_s, null);
    const clean_branch = try t.add(&box_s, null);
    const dirty_branch = try t.add(&box_s, null);
    const clean_leaf = try t.add(&leaf_s, .{ .ctx = &clean_c, .f = Counter.measure });
    const dirty_leaf = try t.add(&leaf_s, .{ .ctx = &dirty_c, .f = Counter.measure });
    try t.setChildren(clean_branch, &.{clean_leaf});
    try t.setChildren(dirty_branch, &.{dirty_leaf});
    try t.setChildren(root, &.{ clean_branch, dirty_branch });

    try t.compute(root, .{ 300, 100 }, null);
    const calls_after_first = clean_c.calls;
    try testing.expect(calls_after_first > 0);
    try expectRect(&t, dirty_leaf, 0, 0, 60, 100);

    t.setStyle(dirty_leaf, &leaf_grown);
    t.markDirty(dirty_leaf);
    try t.compute(root, .{ 300, 100 }, null);
    try testing.expectEqual(calls_after_first, clean_c.calls);
    try expectRect(&t, dirty_leaf, 0, 0, 120, 100);
}

test "an absolute box's height limits set its width by its aspect ratio" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const root_s: Computed = .{ .position = .relative, .width = .{ .px = 100 }, .height = .{ .px = 100 } };
    const box_s: Computed = .{ .position = .absolute, .aspect_ratio = 1.5, .min_height = .{ .px = 60 }, .inset = .{ .top = .auto_, .right = .{ .px = 34 }, .bottom = .auto_, .left = .{ .px = 54 } } };
    const root = try t.add(&root_s, null);
    const box = try t.add(&box_s, null);
    try t.setChildren(root, &.{box});
    try t.compute(root, .{ 100, 100 }, null);
    try expectRect(&t, box, 54, 0, 90, 60);
}

test "nested absolute inside absolute still lays out with has_abs pruning" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const root_s: Computed = .{ .width = px(400), .height = px(300) };
    const outer_s: Computed = .{ .position = .absolute, .inset = .{ .top = px(20), .right = .auto_, .bottom = .auto_, .left = px(30) }, .width = px(200), .height = px(100) };
    const mid_s: Computed = .{ .width = px(100), .height = px(50) };
    const inner_s: Computed = .{ .position = .absolute, .inset = .{ .top = .auto_, .right = px(5), .bottom = px(5), .left = .auto_ }, .width = px(20), .height = px(10) };

    const root = try t.add(&root_s, null);
    const outer = try t.add(&outer_s, null);
    const mid = try t.add(&mid_s, null);
    const inner = try t.add(&inner_s, null);
    const plain = try t.add(&mid_s, null);
    try t.setChildren(mid, &.{inner});
    try t.setChildren(outer, &.{mid});
    try t.setChildren(root, &.{ plain, outer });

    try t.compute(root, .{ 400, 300 }, null);
    try testing.expect(!t.nodes.items(.has_abs)[plain]);
    try testing.expect(t.nodes.items(.has_abs)[outer]);
    try expectRect(&t, outer, 30, 20, 200, 100);
    // Relative to `outer` (whose origin is 30,20) via containing block `outer` (200x100):
    try expectRect(&t, inner, 175, 85, 20, 10);
}

test "content-box sizes get the padding and border added, as do their limits and flex basis" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const pad: style.Computed.Sides(Length) = .all(.{ .px = 10 });
    const root_s: Computed = .{ .display = .flex, .width = .{ .px = 500 }, .align_items = .start };
    const sized: Computed = .{ .box_sizing = .content_box, .width = .{ .px = 100 }, .height = .{ .px = 50 }, .padding = pad, .border = .all(1), .flex_shrink = 0 };
    const capped: Computed = .{ .box_sizing = .content_box, .flex_grow = 1, .max_width = .{ .px = 100 }, .padding = pad };
    const based: Computed = .{ .box_sizing = .content_box, .flex_basis = .{ .px = 40 }, .flex_shrink = 0, .padding = pad };
    const border_box: Computed = .{ .width = .{ .px = 100 }, .padding = pad, .flex_shrink = 0 };
    const root = try t.add(&root_s, null);
    const a = try t.add(&sized, null);
    const b = try t.add(&capped, null);
    const c = try t.add(&based, null);
    const d = try t.add(&border_box, null);
    try t.setChildren(root, &.{ a, b, c, d });
    try t.compute(root, .{ 500, 100 }, null);
    try testing.expectEqual(@as(f32, 122), t.rect(a).w);
    try testing.expectEqual(@as(f32, 72), t.rect(a).h);
    try testing.expectEqual(@as(f32, 120), t.rect(b).w);
    try testing.expectEqual(@as(f32, 60), t.rect(c).w);
    try testing.expectEqual(@as(f32, 100), t.rect(d).w);
}

test "aspect-ratio gives an auto axis from the other, through the content box when asked" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const root_s: Computed = .{ .display = .flex, .flex_direction = .column, .align_items = .start, .width = .{ .px = 300 } };
    // Width given: height from it.
    const a_s: Computed = .{ .width = .{ .px = 300 }, .aspect_ratio = 1.5 };
    // Height given: width from it.
    const b_s: Computed = .{ .height = .{ .px = 50 }, .aspect_ratio = 2 };
    // Content box: the 20 px of padding sits outside the ratio.
    const c_s: Computed = .{ .width = .{ .px = 120 }, .aspect_ratio = 2, .box_sizing = .content_box, .padding = .all(.{ .px = 10 }) };
    // Capped by max-height, as CSS transfers it.
    const d_s: Computed = .{ .width = .{ .px = 200 }, .aspect_ratio = 1, .max_height = .{ .px = 80 } };
    const root = try t.add(&root_s, null);
    const a = try t.add(&a_s, null);
    const b = try t.add(&b_s, null);
    const c = try t.add(&c_s, null);
    const d = try t.add(&d_s, null);
    try t.setChildren(root, &.{ a, b, c, d });
    try t.compute(root, .{ 300, 1000 }, null);
    try expectRect(&t, a, 0, 0, 300, 200);
    try expectRect(&t, b, 0, 200, 100, 50);
    try expectRect(&t, c, 0, 250, 140, 80);
    try expectRect(&t, d, 0, 330, 200, 80);

    // A block that fills its width takes its height from it.
    var u: Tree = .init(testing.allocator);
    defer u.deinit();
    const blk_s: Computed = .{};
    const e_s: Computed = .{ .aspect_ratio = 16.0 / 9.0 };
    const blk = try u.add(&blk_s, null);
    const e = try u.add(&e_s, null);
    try u.setChildren(blk, &.{e});
    try u.compute(blk, .{ 320, 500 }, null);
    try expectRect(&u, e, 0, 0, 320, 180);
}

test "min-content, max-content and fit-content widths, and fit-content grid tracks" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    // Six 20 px words: 20 at the least, 120 on one line.
    var w1: Words = .{ .word = 20, .count = 6 };
    var w2: Words = .{ .word = 20, .count = 6 };
    var w3: Words = .{ .word = 20, .count = 6 };
    var w4: Words = .{ .word = 20, .count = 6 };
    const root_s: Computed = .{ .width = .{ .px = 90 } };
    const min_s: Computed = .{ .width = .{ .content = .min } };
    const max_s: Computed = .{ .width = .{ .content = .max } };
    const fit_s: Computed = .{ .width = .{ .content = .fit } };
    const to_s: Computed = .{ .width = .{ .content = .fit_to, .px = 50 } };
    const root = try t.add(&root_s, null);
    const a = try t.add(&min_s, w1.leaf());
    const b = try t.add(&max_s, w2.leaf());
    const c = try t.add(&fit_s, w3.leaf());
    const d = try t.add(&to_s, w4.leaf());
    try t.setChildren(root, &.{ a, b, c, d });
    try t.compute(root, .{ 500, 500 }, null);
    try expectRect(&t, a, 0, 0, 20, 60);
    try expectRect(&t, b, 0, 60, 120, 10);
    // As wide as the 90 there is, four words a line; and at most 50, two a line.
    try expectRect(&t, c, 0, 70, 90, 20);
    try expectRect(&t, d, 0, 90, 50, 30);

    // In a flex column that would stretch it, the keyword still sizes it, and its height
    // follows: six words, one a line.
    var f: Tree = .init(testing.allocator);
    defer f.deinit();
    var w6: Words = .{ .word = 20, .count = 6 };
    const col_s: Computed = .{ .display = .flex, .flex_direction = .column, .width = .{ .px = 300 } };
    const fc = try f.add(&col_s, null);
    const fi = try f.add(&min_s, w6.leaf());
    try f.setChildren(fc, &.{fi});
    try f.compute(fc, .{ 300, 300 }, null);
    try expectRect(&f, fi, 0, 0, 20, 60);

    // A fit-content(100px) track: its content's 120 is capped at 100; the 1fr takes the rest.
    var g: Tree = .init(testing.allocator);
    defer g.deinit();
    var w5: Words = .{ .word = 20, .count = 6 };
    const cols = [_]Computed.Track{ .{ .fit_content = .{ .px = 100 } }, .{ .fr = 1 } };
    const grid_s: Computed = .{ .display = .grid, .width = .{ .px = 400 }, .grid_template_columns = &cols };
    const item_s: Computed = .{};
    const other_s: Computed = .{};
    const gr = try g.add(&grid_s, null);
    const gi = try g.add(&item_s, w5.leaf());
    const go = try g.add(&other_s, null);
    try g.setChildren(gr, &.{ gi, go });
    try g.compute(gr, .{ 400, 400 }, null);
    try testing.expectEqual(@as(f32, 100), g.rect(gi).w);
    try testing.expectEqual(@as(f32, 100), g.rect(go).x);
}

/// A tree of `n` boxes, blocks, flex rows and inline ones, each under an earlier one, the
/// same for the same seed.
fn randomTree(t: *Tree, styles: []Computed, seed: u64) !NodeId {
    var prng: std.Random.DefaultPrng = .init(seed);
    const r = prng.random();
    var kids: [40]std.ArrayList(NodeId) = @splat(.empty);
    defer for (&kids) |*k| k.deinit(testing.allocator);
    for (styles, 0..) |*s, i| {
        s.* = .{ .display = ([_]style.Display{ .block, .flex, .inline_flex, .inline_block })[r.uintLessThan(usize, 4)] };
        if (r.boolean()) s.width = .{ .px = r.float(f32) * 120 };
        if (r.boolean()) s.height = .{ .px = r.float(f32) * 40 };
        if (r.uintLessThan(u8, 3) == 0) s.padding = .all(.{ .px = 4 });
        const id = try t.add(s, null);
        if (i > 0) try kids[r.uintLessThan(usize, i)].append(testing.allocator, id);
    }
    for (0..styles.len) |i| try t.setChildren(@intCast(i), kids[i].items);
    return 0;
}

test "laying out again at another size matches laying out afresh, with boxes inline" {
    for (0..60) |seed| {
        var styles: [40]Computed = undefined;
        var t: Tree = .init(testing.allocator);
        defer t.deinit();
        const root = try randomTree(&t, &styles, seed);
        var prng: std.Random.DefaultPrng = .init(seed);
        const r = prng.random();
        for (0..4) |_| {
            const size: [2]f32 = .{ 40 + r.float(f32) * 400, 300 };
            t.markDirty(r.uintLessThan(NodeId, styles.len));
            try t.compute(root, size, null);
            var again: [40]Computed = undefined;
            var f: Tree = .init(testing.allocator);
            defer f.deinit();
            const fresh_root = try randomTree(&f, &again, seed);
            try f.compute(fresh_root, size, null);
            for (0..styles.len) |i| {
                const a = t.rect(@intCast(i));
                const b = f.rect(@intCast(i));
                testing.expectEqual(b, a) catch |err| {
                    std.debug.print("seed {d}, box {d}\n", .{ seed, i });
                    return err;
                };
            }
        }
    }
}

test "inline boxes nested deep are laid out a few times each, and take a line each at their smallest" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const root_s: Computed = .{};
    const flex_s: Computed = .{ .display = .inline_flex };
    const block_s: Computed = .{ .display = .inline_block };
    const leaf_s: Computed = .{ .display = .inline_block, .width = .{ .px = 30 }, .height = .{ .px = 10 } };
    const root = try t.add(&root_s, null);
    var up = root;
    // Were each level to lay out the next twice, this would not end.
    for (0..60) |i| {
        const id = try t.add(if (i % 2 == 0) &flex_s else &block_s, null);
        try t.setChildren(up, &.{id});
        up = id;
    }
    const a = try t.add(&leaf_s, null);
    const b = try t.add(&leaf_s, null);
    try t.setChildren(up, &.{ a, b });
    try t.compute(root, .{ 500, 500 }, null);
    try testing.expectEqual(@as(f32, 60), t.rect(up).w);
    const small = try t.layout(up, .{ null, null }, .{ null, null }, .{ .min_content, .max_content }, .size);
    try testing.expectEqual(@as(f32, 30), small[0]);
}

test "blocks nested deep take their margins out in one go" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const root_s: Computed = .{};
    var box: Computed = .{};
    box.margin.top = .{ .px = 7 };
    box.margin.bottom = .{ .px = 5 };
    // Twice: around something, which stops the margins, and around nothing, which does not.
    for ([_]f32{ 10, 0 }) |h| {
        t.reset();
        const leaf_s: Computed = .{ .height = .{ .px = h } };
        const root = try t.add(&root_s, null);
        var up = root;
        // Were each level to look through all those in it, this would not end.
        for (0..500) |_| {
            const id = try t.add(&box, null);
            try t.setChildren(up, &.{id});
            up = id;
        }
        const end = try t.add(&leaf_s, null);
        try t.setChildren(up, &.{end});
        const after = try t.add(&leaf_s, null);
        const first = t.childrenOf(root)[0];
        try t.setChildren(root, &.{ first, after });
        try t.compute(root, .{ 500, 500 }, null);
        try testing.expectEqual(@as(f32, if (h > 0) 7 + 10 + 5 else 7), t.rect(after).y);
    }
}

test "negative margins pull blocks together" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const root_s: Computed = .{};
    const box = struct {
        fn f(above: f32, below: f32) Computed {
            return .{ .height = .{ .px = 20 }, .margin = .{ .top = .{ .px = above }, .right = .zero, .bottom = .{ .px = below }, .left = .zero } };
        }
    }.f;
    const styles = [_]Computed{ box(0, 0), box(-10, 12), box(-4, -6), box(-9, 0) };
    const root = try t.add(&root_s, null);
    var ids: [4]NodeId = undefined;
    for (&styles, &ids) |*s, *id| id.* = try t.add(s, null);
    try t.setChildren(root, &ids);
    try t.compute(root, .{ 100, 200 }, null);
    // 20 - 10; then 12 and -4 meet as 8; then -6 and -9 as -9.
    for ([_]f32{ 0, 10, 38, 49 }, ids) |y, id| try testing.expectEqual(y, t.rect(id).y);
}

test "a grid item's percentages are of its area, and its margins count once" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const grid_s: Computed = .{ .display = .grid, .width = .{ .px = 400 }, .height = .{ .px = 100 }, .grid_template_columns = &.{ .{ .len = .{ .px = 200 } }, .{ .fr = 1 } } };
    const half_s: Computed = .{ .width = .{ .pct = 50 }, .height = .{ .pct = 50 }, .margin = .{ .top = .zero, .right = .zero, .bottom = .zero, .left = .{ .pct = 10 } } };
    // A column of items that wraps when its height falls short.
    const tall_s: Computed = .{ .justify_self = .start, .margin = .{ .top = .{ .px = 20 }, .right = .zero, .bottom = .{ .px = 20 }, .left = .zero }, .display = .flex, .flex_direction = .column };
    const kid_s: Computed = .{ .width = .{ .px = 30 }, .height = .{ .pct = 100 } };
    const g = try t.add(&grid_s, null);
    const half = try t.add(&half_s, null);
    const tall = try t.add(&tall_s, null);
    const kid = try t.add(&kid_s, null);
    try t.setChildren(tall, &.{kid});
    try t.setChildren(g, &.{ half, tall });
    try t.compute(g, .{ 400, 100 }, null);
    try expectRect(&t, half, 20, 0, 100, 50);
    try expectRect(&t, tall, 200, 20, 30, 60);
    try testing.expectEqual(@as(f32, 60), t.rect(kid).h);
}

test "auto margins center an absolute box between its insets; what a hidden root holds is not placed" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const root_s: Computed = .{ .position = .relative };
    const zero: @FieldType(Computed, "inset") = .{ .top = .zero, .right = .zero, .bottom = .zero, .left = .zero };
    const mid_s: Computed = .{ .position = .absolute, .inset = zero, .width = .{ .px = 100 }, .height = .{ .px = 50 }, .margin = .all(.auto_) };
    const end_s: Computed = .{ .position = .absolute, .inset = zero, .width = .{ .px = 100 }, .height = .{ .px = 50 }, .margin = .{ .top = .zero, .right = .{ .px = 5 }, .bottom = .zero, .left = .auto_ } };
    const wide_s: Computed = .{ .position = .absolute, .inset = zero, .width = .{ .px = 600 }, .height = .{ .px = 50 }, .margin = .all(.auto_) };
    const root = try t.add(&root_s, null);
    const ids = [_]NodeId{ try t.add(&mid_s, null), try t.add(&end_s, null), try t.add(&wide_s, null) };
    try t.setChildren(root, &ids);
    try t.compute(root, .{ 400, 300 }, null);
    try expectRect(&t, ids[0], 150, 125, 100, 50);
    try expectRect(&t, ids[1], 295, 0, 100, 50);
    try expectRect(&t, ids[2], 0, 125, 600, 50);

    const none_s: Computed = .{ .display = .none };
    const none = try t.add(&none_s, null);
    const under = try t.add(&mid_s, null);
    try t.setChildren(none, &.{under});
    try t.compute(none, .{ 400, 300 }, null);
    try testing.expectEqual(Rect{}, t.rect(under));
}

test "a box scrolls to the absolute boxes it holds from the first pass, and to no fixed one" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const root_s: Computed = .{};
    const box_s: Computed = .{ .position = .relative, .width = .{ .px = 100 }, .height = .{ .px = 100 }, .overflow_y = .auto };
    const wrap_s: Computed = .{ .height = .{ .px = 10 } };
    const abs_s: Computed = .{ .position = .absolute, .inset = .{ .top = .{ .px = 240 }, .right = .auto_, .bottom = .auto_, .left = .{ .px = 10 } }, .width = .{ .px = 20 }, .height = .{ .px = 60 } };
    const fixed_s: Computed = .{ .position = .fixed, .inset = .{ .top = .{ .px = 900 }, .right = .auto_, .bottom = .auto_, .left = .{ .px = 0 } }, .width = .{ .px = 500 }, .height = .{ .px = 60 } };
    const root = try t.add(&root_s, null);
    const box = try t.add(&box_s, null);
    const wrap = try t.add(&wrap_s, null);
    const abs = try t.add(&abs_s, null);
    const fixed = try t.add(&fixed_s, null);
    try t.setChildren(wrap, &.{ abs, fixed });
    try t.setChildren(box, &.{wrap});
    try t.setChildren(root, &.{box});
    for (0..2) |_| {
        try t.compute(root, .{ 400, 300 }, null);
        try testing.expectEqual([2]f32{ 100, 300 }, t.contentSize(box));
        t.markDirty(box);
    }
}

test "a grid line far past the others takes bounded memory" {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    const grid_s: Computed = .{ .display = .grid };
    const far_s: Computed = .{ .grid_column = .{ .start = 32767 }, .grid_row = .{ .start = 32767, .span = 32767 } };
    const g = try t.add(&grid_s, null);
    const far = try t.add(&far_s, null);
    try t.setChildren(g, &.{far});
    try t.compute(g, .{ 400, 300 }, null);
    try testing.expect(t.scratch.queryCapacity() < 64 << 20);
}

/// A tree of boxes and where a browser puts them, each from its parent.
const Placing = struct {
    style: Computed,
    at: [4]f32,
    kids: []const Placing = &.{},

    fn build(p: *const Placing, t: *Tree, ids: *std.ArrayList(NodeId)) !NodeId {
        const id = try t.add(&p.style, null);
        try ids.append(testing.allocator, id);
        var kids: [4]NodeId = undefined;
        for (p.kids, 0..) |*k, i| kids[i] = try k.build(t, ids);
        try t.setChildren(id, kids[0..p.kids.len]);
        return id;
    }

    fn check(p: *const Placing, t: *const Tree, ids: []const NodeId, at: *usize) !void {
        const r = t.rect(ids[at.*]);
        at.* += 1;
        try testing.expectEqual(p.at, [4]f32{ r.x, r.y, r.w, r.h });
        for (p.kids) |*k| try k.check(t, ids, at);
    }
};

fn expectPlacing(p: Placing) !void {
    var t: Tree = .init(testing.allocator);
    defer t.deinit();
    var ids: std.ArrayList(NodeId) = .empty;
    defer ids.deinit(testing.allocator);
    const root_s: Computed = .{};
    const root = try t.add(&root_s, null);
    try t.setChildren(root, &.{try p.build(&t, &ids)});
    try t.compute(root, .{ 400, 300 }, null);
    var at: usize = 0;
    try p.check(&t, ids.items, &at);
}

fn boxOf(w: f32, h: f32) Computed {
    return .{ .width = .{ .px = w }, .height = .{ .px = h } };
}

fn with(base: Computed, comptime change: anytype) Computed {
    var s = base;
    inline for (@typeInfo(@TypeOf(change)).@"struct".field_names) |f| @field(s, f) = @field(change, f);
    return s;
}

fn padLeft(v: f32) @FieldType(Computed, "padding") {
    var p: @FieldType(Computed, "padding") = .all(.zero);
    p.left = .{ .px = v };
    return p;
}

fn oneMargin(comptime side: @EnumLiteral(), l: Length) @FieldType(Computed, "margin") {
    var m: @FieldType(Computed, "margin") = .all(.zero);
    @field(m, @tagName(side)) = l;
    return m;
}

test "sized flex items shrink to their content, in proportion to their content" {
    const line: Computed = .{ .display = .flex, .width = .{ .px = 100 } };
    try expectPlacing(.{ .style = line, .at = .{ 0, 0, 100, 10 }, .kids = &.{
        .{ .style = boxOf(160, 10), .at = .{ 0, 0, 100, 10 } },
    } });
    try expectPlacing(.{ .style = line, .at = .{ 0, 0, 100, 10 }, .kids = &.{
        .{ .style = boxOf(80, 10), .at = .{ 0, 0, 40, 10 } },
        .{ .style = boxOf(120, 10), .at = .{ 40, 0, 60, 10 } },
    } });
    // No smaller than what is in it.
    try expectPlacing(.{ .style = line, .at = .{ 0, 0, 100, 10 }, .kids = &.{
        .{ .style = boxOf(80, 10), .at = .{ 0, 0, 70, 10 }, .kids = &.{.{ .style = boxOf(70, 10), .at = .{ 0, 0, 70, 10 } }} },
        .{ .style = boxOf(120, 10), .at = .{ 70, 0, 30, 10 } },
    } });
    // 60 and 100 of content shrink 100 in all.
    const padded = with(boxOf(100, 10), .{ .min_width = Length.zero, .padding = padLeft(40) });
    try expectPlacing(.{ .style = line, .at = .{ 0, 0, 100, 10 }, .kids = &.{
        .{ .style = padded, .at = .{ 0, 0, 62.5, 10 } },
        .{ .style = with(boxOf(100, 10), .{ .min_width = Length.zero }), .at = .{ 62.5, 0, 37.5, 10 } },
    } });
}

test "margins stay on their sides when an axis is reversed" {
    const back: Computed = .{ .display = .flex, .flex_direction = .row_reverse, .width = .{ .px = 100 } };
    try expectPlacing(.{ .style = back, .at = .{ 0, 0, 100, 10 }, .kids = &.{
        .{ .style = with(boxOf(20, 10), .{ .margin = oneMargin(.left, .{ .px = 15 }) }), .at = .{ 80, 0, 20, 10 } },
        .{ .style = boxOf(20, 10), .at = .{ 45, 0, 20, 10 } },
    } });
    try expectPlacing(.{ .style = back, .at = .{ 0, 0, 100, 10 }, .kids = &.{
        .{ .style = with(boxOf(20, 10), .{ .margin = oneMargin(.left, .auto_) }), .at = .{ 80, 0, 20, 10 } },
    } });
    const up = with(boxOf(50, 100), .{ .display = .flex, .flex_wrap = .wrap_reverse, .align_content = .start });
    try expectPlacing(.{ .style = up, .at = .{ 0, 0, 50, 100 }, .kids = &.{
        .{ .style = with(boxOf(20, 10), .{ .margin = oneMargin(.top, .{ .px = 15 }) }), .at = .{ 0, 90, 20, 10 } },
    } });
}

test "what does not fit spills past the end, not the start, with space around" {
    for ([_]style.Justify{ .space_around, .space_evenly, .space_between }) |j| {
        var line: Computed = .{ .display = .flex, .justify_content = j, .width = .{ .px = 100 } };
        const kids: []const Placing = &.{.{ .style = with(boxOf(160, 10), .{ .flex_shrink = 0 }), .at = .{ 0, 0, 160, 10 } }};
        try expectPlacing(.{ .style = line, .at = .{ 0, 0, 100, 10 }, .kids = kids });
        line.display = .grid;
        line.grid_template_columns = &.{.{ .len = .{ .px = 160 } }};
        try expectPlacing(.{ .style = line, .at = .{ 0, 0, 100, 10 }, .kids = kids });
    }
}

test "an absolute box without insets starts where it would in flow" {
    const loose = with(boxOf(10, 10), .{ .position = .absolute });
    try expectPlacing(.{ .style = .{ .padding = .all(.{ .px = 5 }) }, .at = .{ 0, 0, 400, 30 }, .kids = &.{
        .{ .style = with(boxOf(50, 20), .{ .margin = oneMargin(.bottom, .{ .px = 0 }) }), .at = .{ 5, 5, 50, 20 } },
        .{ .style = loose, .at = .{ 5, 25, 10, 10 } },
    } });
    const strut: Computed = .{ .font_size = 0 };
    try expectPlacing(.{ .style = strut, .at = .{ 0, 0, 400, 20 }, .kids = &.{
        .{ .style = with(boxOf(50, 20), .{ .display = .inline_block }), .at = .{ 0, 0, 50, 20 } },
        .{ .style = with(loose, .{ .display = .inline_block }), .at = .{ 50, 0, 10, 10 } },
        .{ .style = loose, .at = .{ 0, 20, 10, 10 } },
    } });
}

test "an empty block's margins collapse through it" {
    try expectPlacing(.{ .style = .{}, .at = .{ 0, 0, 400, 42 }, .kids = &.{
        .{ .style = boxOf(50, 20), .at = .{ 0, 0, 50, 20 } },
        .{ .style = .{ .margin = .{ .top = .{ .px = 12 }, .right = .zero, .bottom = .{ .px = 8 }, .left = .zero } }, .at = .{ 0, 32, 400, 0 } },
        .{ .style = with(boxOf(50, 10), .{ .margin = oneMargin(.top, .{ .px = 5 }) }), .at = .{ 0, 32, 50, 10 } },
    } });
}

test "an inline block is as wide as its content, and sits by its last line" {
    const strut: Computed = .{ .font_size = 0 };
    const cell = with(boxOf(30, 10), .{ .display = .inline_block });
    try expectPlacing(.{ .style = strut, .at = .{ 0, 0, 400, 20 }, .kids = &.{
        .{ .style = .{ .display = .inline_block, .font_size = 0 }, .at = .{ 0, 0, 40, 20 }, .kids = &.{
            .{ .style = boxOf(40, 10), .at = .{ 0, 0, 40, 10 } },
            .{ .style = .{ .font_size = 0 }, .at = .{ 0, 10, 40, 10 }, .kids = &.{.{ .style = cell, .at = .{ 0, 0, 30, 10 } }} },
        } },
        .{ .style = cell, .at = .{ 40, 10, 30, 10 } },
    } });
}

test "percentages of a height that is only the content's are of nothing" {
    try expectPlacing(.{ .style = .{ .display = .flex, .align_items = .center }, .at = .{ 0, 0, 400, 26 }, .kids = &.{
        .{ .style = .{}, .at = .{ 0, 0, 10, 26 }, .kids = &.{
            .{ .style = boxOf(10, 26), .at = .{ 0, 0, 10, 26 } },
            .{ .style = .{ .height = .{ .pct = 70 } }, .at = .{ 0, 26, 10, 0 } },
        } },
    } });
}

test "a grid shares out the room its min height leaves, and spans among flexible columns by their share" {
    try expectPlacing(.{ .style = .{ .display = .grid, .min_height = .{ .px = 50 } }, .at = .{ 0, 0, 400, 50 }, .kids = &.{
        .{ .style = .{}, .at = .{ 0, 0, 400, 50 } },
    } });
    const spans: Computed = .{ .display = .grid, .width = .{ .px = 90 }, .grid_template_columns = &.{ .{ .fr = 2 }, .{ .fr = 1 } } };
    try expectPlacing(.{ .style = spans, .at = .{ 0, 0, 90, 10 }, .kids = &.{
        .{ .style = .{ .grid_column = .{ .span = 2 } }, .at = .{ 0, 0, 90, 10 }, .kids = &.{.{ .style = boxOf(120, 10), .at = .{ 0, 0, 120, 10 } }} },
    } });
}
