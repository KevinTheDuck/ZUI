//! Boxes in the flow of a block: margins that collapse, and lines of inline boxes.

const std = @import("std");
const style = @import("style");
const Tree = @import("Tree.zig");
const Computed = style.Computed;

const Avail = Tree.Avail;
const Error = Tree.Error;
const Mode = Tree.Mode;
const NodeId = Tree.NodeId;
const Rect = Tree.Rect;
const acrossLimits = Tree.acrossLimits;
const along = Tree.along;
const autoOffset = Tree.autoOffset;
const base_slots = Tree.base_slots;
const bottom = Tree.bottom;
const clamp = Tree.clamp;
const fillWidth = Tree.fillWidth;
const finish = Tree.finish;
const inf = Tree.inf;
const left = Tree.left;
const margins = Tree.margins;
const marginsAlong = Tree.marginsAlong;
const minMax = Tree.minMax;
const no_node = Tree.no_node;
const paddingBorder = Tree.paddingBorder;
const right = Tree.right;
const styled = Tree.styled;
const top = Tree.top;

/// The margins in a block that its edges let out, known once it is sized.
pub const Passing = struct {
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

pub fn inFlow(s: *const Computed) bool {
    return s.display != .none and s.position != .absolute and s.position != .fixed;
}

/// What percentages of heights in a box are of: its height, unless that is only what its
/// content came to, which the box is placed at with no room offered.
pub fn percentHeight(s: *const Computed, known: [2]?f32, cb: [2]?f32, avail: [2]Avail, pb: [4]f32) ?f32 {
    if (known[1] != null and avail[1] != .definite) return null;
    const h = known[1] orelse styled(s, 1, cb[1], cb[0]) orelse return null;
    return @max(0, h - along(pb, 1));
}

pub fn blockLevel(d: style.Display) bool {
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
pub fn offsetRelative(r: *Rect, s: *const Computed, cb: [2]?f32) void {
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

pub fn block(t: *Tree, id: NodeId, known: [2]?f32, cb: [2]?f32, avail: [2]Avail, mode: Mode) Error![2]f32 {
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
    var outside = passesMargin(t, id, top);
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
            try inlineLines(t, id, kids[k..end], s, pb, .{ inner_w, cb_h }, child_avail_w, mode, &y, &widest);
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
        margin.join(outerMargin(t, child, top, inner_w));
        const at = if (outside) y else y + margin.sum();
        const through = t.nodes.items(.margins)[child].through;
        if (through) margin.join(outerMargin(t, child, bottom, inner_w));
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
            const clips = cs.overflow_x != .visible or cs.overflow_y != .visible;
            // A block that clips has its last line at its bottom, wherever it is scrolled.
            if (clips and cs.display == .block) {
                t.nodes.items(.last_baseline)[id] = r.y + r.h + (m[bottom] orelse 0);
            } else if (t.nodes.items(.last_baseline)[child]) |b| t.nodes.items(.last_baseline)[id] = r.y + if (clips) std.math.clamp(b, 0, r.h) else b;
        }
        if (through) continue;
        if (outside) passing.above = margin;
        y = at + size[1];
        margin = outerMargin(t, child, bottom, inner_w);
        outside = false;
    }
    const tall = @max(0, y) + along(pb, 1);
    passing.open = percentHeight(s, known, cb, avail, pb) == null and s.aspect_ratio == 0 and tall >= minMax(s, 1, cb[1], pb)[0];
    t.nodes.items(.margins)[id] = passing;
    const passes = passesMargin(t, id, bottom);
    // In a box its content is too tall for, the margins past it are lost.
    if (passes and tall <= minMax(s, 1, cb[1], pb)[1]) passing.below = margin;
    if (outside) {
        passing.above = margin;
        const flat = (if (s.aspect_ratio > 0) height else s.height.definite(cb[1])) == 0 and s.padding.bottom.px == 0 and s.padding.bottom.pct == 0 and s.border.bottom == 0;
        passing.through = (flat or passes) and s.min_height.px == 0 and s.min_height.pct == 0;
    }
    t.nodes.items(.margins)[id] = passing;
    if (!outside and !passes) y += margin.sum();
    const w = width orelse finish(s, 0, widest, pb, cb);
    const h = height orelse finish(s, 1, y, pb, cb);
    if (mode == .place) setContent(t, id, pb, .{ w, h });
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
pub fn probeBaseline(t: *Tree, id: NodeId, known: [2]?f32, cb: [2]?f32, avail: [2]Avail) Error!?f32 {
    const n = t.nodes.items(.based)[id];
    for (t.nodes.items(.bases)[id][0..n]) |b| {
        if (std.meta.eql(b.known, known) and std.meta.eql(b.cb, cb) and std.meta.eql(b.avail, avail)) return b.at;
    }
    _ = try t.layout(id, known, cb, avail, .place);
    const at = lineBaseline(t, id);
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
pub fn shrinkToFit(t: *Tree, id: NodeId, cb: [2]?f32, avail: [2]Avail) Error!?f32 {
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
        const fitted: [2]?f32 = .{ try shrinkToFit(t, child, inner, child_avail), null };
        // The room it was fitted to is of no more matter: whatever it was, it is laid out once.
        if (fitted[0]) |w| child_avail[0] = .{ .definite = w };
        const size = try t.layout(child, fitted, inner, child_avail, mode);
        const base = (if (mode == .place) lineBaseline(t, child) else try probeBaseline(t, child, fitted, inner, child_avail)) orelse size[1] + m[bottom];
        try items.append(t.scratch.allocator(), .{ .id = child, .size = size, .m = m, .base = base, .asc = m[top] + base, .desc = size[1] - base + m[bottom] });
    }
    const strut = strutOf(t, s);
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
            // One pulled over the box before it does not make the line shorter.
            widest.* = @max(widest.*, outer);
        }
        widest.* = @max(widest.*, line_w);
        var asc = strut[0];
        var desc = strut[1];
        for (items.items[first..end]) |it| {
            asc = @max(asc, it.asc);
            desc = @max(desc, it.desc);
        }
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
/// after them where it clips or scrolls, so that scrolling ends past the last one's. What spills
/// from the children counts as well, without the padding.
pub fn setContent(t: *Tree, id: NodeId, pb: [4]f32, size: [2]f32) void {
    const styles = t.nodes.items(.style);
    const rects = t.nodes.items(.rect);
    const s = styles[id];
    const clips = s.overflow_x != .visible or s.overflow_y != .visible;
    const basis = @max(0, size[0] - along(pb, 0));
    var reach: [2]f32 = .{ 0, 0 };
    var spilled = Tree.nowhere;
    for (t.childrenOf(id)) |child| {
        // Absolute boxes, and children with some in them, add theirs once those are placed.
        if (!inFlow(styles[child])) continue;
        const cr = rects[child];
        const after: [2]f32 = if (clips) .{ margins(styles[child], basis)[right] orelse 0, outerMargin(t, child, bottom, basis).sum() } else .{ 0, 0 };
        reach[0] = @max(reach[0], cr.x + cr.w + @max(0, after[0]) - s.border.left);
        reach[1] = @max(reach[1], cr.y + cr.h + @max(0, after[1]) - s.border.top);
        const far = if (t.nodes.items(.has_abs)[child]) Tree.nowhere else t.reachOf(child);
        spilled[0] = @max(spilled[0], cr.x + far[0]);
        spilled[1] = @max(spilled[1], cr.y + far[1]);
    }
    const end: [2]f32 = .{ s.border.right + s.gutter[0], s.border.bottom + s.gutter[1] };
    const inner: [2]f32 = .{ size[0] - s.border.left - end[0], size[1] - s.border.top - end[1] };
    t.nodes.items(.content)[id] = .{
        @max(inner[0], reach[0] + pb[right] - end[0], spilled[0] - s.border.left),
        @max(inner[1], reach[1] + pb[bottom] - end[1], spilled[1] - s.border.top),
    };
    t.nodes.items(.reach)[id] = spilled;
}

/// Has `id` reach as far as `child` does, whose border box starts at `at` in `id`'s.
pub fn addReach(t: *Tree, id: NodeId, child: NodeId, at: [2]f32) void {
    const border = t.nodes.items(.style)[id].border;
    const far = t.reachOf(child);
    const content = &t.nodes.items(.content)[id];
    const reach = &t.nodes.items(.reach)[id];
    for (0..2, [2]f32{ border.left, border.top }) |i, edge| {
        content[i] = @max(content[i], at[i] + far[i] - edge);
        reach[i] = @max(reach[i], at[i] + far[i]);
    }
}

const testing = std.testing;
const Measure = Tree.Measure;
const expectRect = Tree.expectRect;
const px = Tree.px;
const expectPlacing = Tree.expectPlacing;
const boxOf = Tree.boxOf;
const with = Tree.with;
const oneMargin = Tree.oneMargin;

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

test "a negative margin on a line does not make a box narrower than what it pulls" {
    try expectPlacing(.{ .style = .{ .display = .flex }, .at = .{ 0, 0, 400, 10 }, .kids = &.{
        .{ .style = .{ .font_size = 0 }, .at = .{ 0, 0, 20, 10 }, .kids = &.{
            .{ .style = with(boxOf(20, 10), .{ .display = .inline_block }), .at = .{ 0, 0, 20, 10 } },
            .{ .style = with(boxOf(5, 10), .{ .display = .inline_block, .margin = oneMargin(.left, px(-10)) }), .at = .{ 10, 0, 5, 10 } },
        } },
    } });
}

test "margins past the bottom of a box cut short by its max height are lost" {
    for ([_]f32{ 12, -12 }) |m| {
        try expectPlacing(.{ .style = .{}, .at = .{ 0, 0, 400, 50 }, .kids = &.{
            .{ .style = .{ .max_height = px(40) }, .at = .{ 0, 0, 400, 40 }, .kids = &.{
                .{ .style = .{ .height = px(60), .margin = oneMargin(.bottom, px(m)) }, .at = .{ 0, 0, 400, 60 } },
            } },
            .{ .style = .{ .height = px(10) }, .at = .{ 0, 40, 400, 10 } },
        } });
    }
}

test "a margin passes the bottom of a box whose content is pulled above it" {
    const pad: @FieldType(Computed, "padding") = .{ .top = px(16), .right = .zero, .bottom = .zero, .left = .zero };
    var pulled: Computed = .{ .overflow_x = .hidden, .overflow_y = .hidden, .margin = oneMargin(.top, px(-4)) };
    pulled.margin.bottom = px(-1);
    try expectPlacing(.{ .style = .{}, .at = .{ 0, 0, 400, 25 }, .kids = &.{
        .{ .style = .{ .padding = pad }, .at = .{ 0, 0, 400, 16 }, .kids = &.{.{ .style = pulled, .at = .{ 0, 12, 400, 0 } }} },
        .{ .style = .{ .height = px(10) }, .at = .{ 0, 15, 400, 10 } },
    } });
}

test "a box scrolls to what spills from the boxes in it, unless they clip it or it has no area" {
    const tall: Computed = .{ .width = .{ .px = 5 }, .height = .{ .px = 250 } };
    for ([_]struct { wrap: Computed, inner: Computed = tall, want: f32 }{
        // Without the padding at the end, which is of the boxes in it alone.
        .{ .wrap = .{ .height = .{ .px = 40 } }, .want = 260 },
        .{ .wrap = .{ .height = .{ .px = 40 }, .display = .flex }, .want = 260 },
        .{ .wrap = .{ .height = .{ .px = 40 }, .display = .grid }, .want = 260 },
        .{ .wrap = .{ .height = .{ .px = 40 }, .overflow_x = .hidden, .overflow_y = .hidden }, .want = 100 },
        .{ .wrap = .{ .height = .{ .px = 40 }, .position = .relative }, .inner = .{ .position = .absolute, .width = .{ .px = 5 }, .height = .{ .px = 150 }, .inset = .{ .top = .{ .px = 30 }, .right = .auto_, .bottom = .auto_, .left = .auto_ } }, .want = 190 },
        .{ .wrap = .{ .height = .{ .px = 40 } }, .inner = .{ .height = .{ .px = 250 }, .width = .zero }, .want = 100 },
    }) |c| {
        var t: Tree = .init(testing.allocator);
        defer t.deinit();
        const root = try t.add(&.{}, null);
        const scroll = try t.add(&.{ .height = .{ .px = 100 }, .padding = .all(.{ .px = 10 }), .overflow_y = .auto }, null);
        const outer = try t.add(&.{ .height = .{ .px = 20 } }, null);
        const wrap = try t.add(&c.wrap, null);
        const inner = try t.add(&c.inner, null);
        try t.setChildren(wrap, &.{inner});
        try t.setChildren(outer, &.{wrap});
        try t.setChildren(scroll, &.{outer});
        try t.setChildren(root, &.{scroll});
        for (0..2) |_| {
            try t.compute(root, .{ 100, 100 }, null);
            try testing.expectEqual(c.want, t.contentSize(scroll)[1]);
            t.markDirty(inner);
        }
    }
}
