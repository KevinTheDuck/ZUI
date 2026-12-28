//! CSS layout over a tree of computed styles, as Taffy lays it out: flexbox (CSS Flexible Box
//! Layout §9), grid (CSS Grid Layout §8 placement and §11 track sizing), block flow with margins collapsing between siblings and through a plain block's edges, relative offsets, and absolute
//! and fixed boxes placed against their containing block. Sizes are the border box's unless a
//! box has `box-sizing: content-box`, whose sizes get its padding and border added. Inline-level
//! boxes in block flow are laid out as blocks that shrink to fit; inline formatting is the text
//! system's.
//!
//! Sizes asked of a node more than once are cached on it, and a tree made again takes those of
//! the boxes that stay as they were (`keep.zig`).

const std = @import("std");
const style = @import("style");
const Computed = style.Computed;
const Length = style.Length;

const block_mod = @import("block.zig");
const flex_mod = @import("flex.zig");
const grid_mod = @import("grid.zig");
const absolute_mod = @import("absolute.zig");
const keep_mod = @import("keep.zig");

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
/// Kept for its memory: see `keep`.
known: keep_mod.Known = .empty,

pub const NodeId = u32;
pub const no_node: NodeId = std.math.maxInt(NodeId);
pub const Error = error{ OutOfMemory, MeasureFailed };

/// How much room an axis offers: a size, or none, asking for the smallest or largest size the
/// content wants.
pub const Avail = union(enum) {
    definite: f32,
    min_content,
    max_content,

    pub fn minus(a: Avail, x: f32) Avail {
        return switch (a) {
            .definite => |d| .{ .definite = @max(0, d - x) },
            else => a,
        };
    }

    pub fn value(a: Avail) ?f32 {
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
    /// How far what is in the box goes, from the border box's origin.
    reach: [2]f32 = nowhere,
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
    /// Of all its layout comes from, 0 when that is not known: see `keep`.
    sign: u128 = 0,
    /// How many nodes it and those in it are, when signed.
    span: u32 = 0,
};

pub const cache_slots = 8;
pub const Cached = struct { known: [2]?f32, cb: [2]?f32, avail: [2]Avail, size: [2]f32, margins: Passing };
pub const base_slots = 3;
const Base = struct { known: [2]?f32, cb: [2]?f32, avail: [2]Avail, at: ?f32 };
pub const Mode = enum { size, place };
pub const inf = std.math.inf(f32);

const Passing = block_mod.Passing;
const blockLevel = block_mod.blockLevel;
const block = block_mod.block;
pub const probeBaseline = block_mod.probeBaseline;
pub const shrinkToFit = block_mod.shrinkToFit;
pub const setContent = block_mod.setContent;
pub const addReach = block_mod.addReach;
const flex = flex_mod.flex;
const contentAlong = flex_mod.contentAlong;
pub const takeBaseline = flex_mod.takeBaseline;
const grid = grid_mod.grid;
const placeAbsolute = absolute_mod.placeAbsolute;
pub const sign = keep_mod.sign;
pub const keep = keep_mod.keep;
const TopLayer = absolute_mod.TopLayer;

pub fn init(gpa: std.mem.Allocator) Tree {
    return .{ .gpa = gpa, .scratch = .init(gpa) };
}

pub fn deinit(t: *Tree) void {
    t.nodes.deinit(t.gpa);
    t.children.deinit(t.gpa);
    t.scratch.deinit();
    t.known.deinit(t.gpa);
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
    const signs = t.nodes.items(.sign);
    var cur = id;
    while (cur != no_node) : (cur = parents[cur]) {
        if (dirty[cur] and cached[cur] == 0 and !placed[cur].valid and signs[cur] == 0) break;
        signs[cur] = 0;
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

/// How far `id` and what shows past its edges go, from its border box's origin. What a box
/// clips or scrolls stays in it, and boxes without an area count for nothing, as in browsers.
pub fn reachOf(t: *const Tree, id: NodeId) [2]f32 {
    const s = t.nodes.items(.style)[id];
    const r = t.rect(id);
    const far = t.nodes.items(.reach)[id];
    const own: [2]f32 = if (r.w > 0 and r.h > 0) .{ r.w, r.h } else nowhere;
    return .{
        if (s.overflow_x == .visible) @max(own[0], far[0]) else own[0],
        if (s.overflow_y == .visible) @max(own[1], far[1]) else own[1],
    };
}

pub const nowhere: [2]f32 = @splat(-std.math.inf(f32));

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

pub fn childrenOf(t: *const Tree, id: NodeId) []const NodeId {
    const first = t.nodes.items(.first)[id];
    const count = t.nodes.items(.count)[id];
    return t.children.items[first..][0..count];
}

pub fn layout(t: *Tree, id: NodeId, known_in: [2]?f32, cb_in: [2]?f32, avail_in: [2]Avail, mode: Mode) Error![2]f32 {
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

pub const top = 0;
pub const right = 1;
pub const bottom = 2;
pub const left = 3;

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
pub fn acrossLimits(s: *const Computed, w: f32, cb: [2]?f32, pb: [4]f32) f32 {
    if (!s.height.auto and s.height.definite(cb[1]) != null) return w;
    const h = minMax(s, 1, cb[1], pb);
    return clamp(clamp(w, .{ ratioAcross(s, h[0], 1, pb), ratioAcross(s, h[1], 1, pb) }), minMax(s, 0, cb[0], pb));
}

/// The size across from `size` on `axis` by the aspect ratio, which a `content-box` box
/// keeps for its content box.
pub fn ratioAcross(s: *const Computed, size: f32, axis: u1, pb: [4]f32) f32 {
    const r = s.aspect_ratio;
    if (s.box_sizing == .content_box) {
        const inner = @max(0, size - along(pb, axis));
        return (if (axis == 0) inner / r else inner * r) + along(pb, 1 - axis);
    }
    return if (axis == 0) size / r else size * r;
}

/// Padding and border in px; percentages of padding are of the containing block's width.
pub fn paddingBorder(s: *const Computed, cb_width: ?f32) [4]f32 {
    const w = cb_width orelse 0;
    return .{
        s.padding.top.of(w) + s.border.top,
        s.padding.right.of(w) + s.border.right + s.gutter[0],
        s.padding.bottom.of(w) + s.border.bottom + s.gutter[1],
        s.padding.left.of(w) + s.border.left,
    };
}

/// Margins in px, null where auto; percentages are of the containing block's width.
pub fn margins(s: *const Computed, cb_width: ?f32) [4]?f32 {
    const w = cb_width orelse 0;
    const m = [4]Length{ s.margin.top, s.margin.right, s.margin.bottom, s.margin.left };
    var out: [4]?f32 = undefined;
    for (m, &out) |l, *o| o.* = if (l.auto) null else l.of(w);
    return out;
}

pub fn startSide(axis: u1) usize {
    return if (axis == 0) left else top;
}

pub fn endSide(axis: u1) usize {
    return if (axis == 0) right else bottom;
}

pub fn along(e: [4]f32, axis: u1) f32 {
    return e[startSide(axis)] + e[endSide(axis)];
}

pub fn marginsAlong(m: [4]?f32, axis: u1) f32 {
    return (m[startSide(axis)] orelse 0) + (m[endSide(axis)] orelse 0);
}

pub fn sizeOf(s: *const Computed, axis: u1) Length {
    return if (axis == 0) s.width else s.height;
}

/// A size the style gives, as the border box's: `content-box` sizes have the padding and
/// border `pb` added.
pub fn specified(s: *const Computed, len: Length, axis: u1, basis: ?f32, pb: [4]f32) ?f32 {
    const v = len.definite(basis) orelse return null;
    return if (s.box_sizing == .content_box) v + along(pb, axis) else v;
}

/// The width or height the style gives, as the border box's.
pub fn sizeAt(s: *const Computed, axis: u1, basis: ?f32, pb: [4]f32) ?f32 {
    return specified(s, sizeOf(s, axis), axis, basis, pb);
}

/// The min and max sizes of an axis, as the border box's, neither below its padding and border.
pub fn minMax(s: *const Computed, axis: u1, basis: ?f32, pb: [4]f32) [2]f32 {
    const min = if (axis == 0) s.min_width else s.min_height;
    const max = if (axis == 0) s.max_width else s.max_height;
    const least = along(pb, axis);
    return .{ @max(least, specified(s, min, axis, basis, pb) orelse 0), @max(least, specified(s, max, axis, basis, pb) orelse inf) };
}

/// CSS clamping: the minimum wins over the maximum.
pub fn clamp(v: f32, mm: [2]f32) f32 {
    return @max(mm[0], @min(v, mm[1]));
}

/// The size the style gives an axis, clamped, and never below its padding and border.
pub fn styled(s: *const Computed, axis: u1, basis: ?f32, cb_width: ?f32) ?f32 {
    const pb = paddingBorder(s, cb_width);
    const v = sizeAt(s, axis, basis, pb) orelse return null;
    return @max(clamp(v, minMax(s, axis, basis, pb)), along(pb, axis));
}

/// The width of a box that fills `room`: within its min and max, and no less than its padding
/// and border.
pub fn fillWidth(s: *const Computed, room: f32, cb_width: ?f32, pb: [4]f32) f32 {
    return @max(clamp(room, minMax(s, 0, cb_width, pb)), along(pb, 0));
}

/// Where a box starts in the `free` space beside it by its auto margins, past its set ones;
/// null when it has none, and its alignment places it. A box larger than its room starts
/// where the room does, as CSS takes auto margins for zero there.
pub fn autoOffset(start: ?f32, end: ?f32, free: f32) ?f32 {
    if (start != null and end != null) return null;
    if (start != null) return 0;
    return @max(0, free) / @as(f32, if (end == null) 2 else 1);
}

pub fn finish(s: *const Computed, axis: u1, content: f32, pb: [4]f32, cb: [2]?f32) f32 {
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

const testing = std.testing;

/// A leaf of text-like content: words of `word` px that wrap.
pub const Words = struct {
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

    pub fn leaf(w: *Words) Measure {
        return .{ .ctx = w, .f = measure };
    }
};

pub fn expectRect(t: *const Tree, id: NodeId, x: f32, y: f32, w: f32, h: f32) !void {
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

pub fn px(v: f32) Length {
    return .{ .px = v };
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

/// A tree of boxes and where a browser puts them, each from its parent.
pub const Placing = struct {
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

pub fn expectPlacing(p: Placing) !void {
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

pub fn boxOf(w: f32, h: f32) Computed {
    return .{ .width = .{ .px = w }, .height = .{ .px = h } };
}

pub fn with(base: Computed, comptime change: anytype) Computed {
    var s = base;
    inline for (@typeInfo(@TypeOf(change)).@"struct".field_names) |f| @field(s, f) = @field(change, f);
    return s;
}

pub fn oneMargin(comptime side: @EnumLiteral(), l: Length) @FieldType(Computed, "margin") {
    var m: @FieldType(Computed, "margin") = .all(.zero);
    @field(m, @tagName(side)) = l;
    return m;
}

test "percentages of a height that is only the content's are of nothing" {
    try expectPlacing(.{ .style = .{ .display = .flex, .align_items = .center }, .at = .{ 0, 0, 400, 26 }, .kids = &.{
        .{ .style = .{}, .at = .{ 0, 0, 10, 26 }, .kids = &.{
            .{ .style = boxOf(10, 26), .at = .{ 0, 0, 10, 26 } },
            .{ .style = .{ .height = .{ .pct = 70 } }, .at = .{ 0, 26, 10, 0 } },
        } },
    } });
}
