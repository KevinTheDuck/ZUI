//! Rows and columns that share out their room, as CSS flexbox does.

const std = @import("std");
const stableSort = @import("core").stableSort;
const style = @import("style");
const Tree = @import("Tree.zig");
const Computed = style.Computed;

const Avail = Tree.Avail;
const Cached = Tree.Cached;
const Error = Tree.Error;
const Mode = Tree.Mode;
const NodeId = Tree.NodeId;
const Rect = Tree.Rect;
const along = Tree.along;
const autoOffset = Tree.autoOffset;
const bottom = Tree.bottom;
const cache_slots = Tree.cache_slots;
const clamp = Tree.clamp;
const endSide = Tree.endSide;
const fillWidth = Tree.fillWidth;
const inFlow = @import("block.zig").inFlow;
const inf = Tree.inf;
const left = Tree.left;
const margins = Tree.margins;
const marginsAlong = Tree.marginsAlong;
const minMax = Tree.minMax;
const offsetRelative = @import("block.zig").offsetRelative;
const paddingBorder = Tree.paddingBorder;
const percentHeight = @import("block.zig").percentHeight;
const ratioAcross = Tree.ratioAcross;
const sizeAt = Tree.sizeAt;
const sizeOf = Tree.sizeOf;
const specified = Tree.specified;
const startSide = Tree.startSide;
const styled = Tree.styled;
const top = Tree.top;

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

pub fn flex(t: *Tree, id: NodeId, known: [2]?f32, cb: [2]?f32, avail: [2]Avail, mode: Mode) Error![2]f32 {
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
        const cross_known = itemCrossKnown(t, it, s, inner, basis, ca) orelse if (row or (cs.aspect_ratio == 0 and stretches(cs, it, s, ca))) null else blk: {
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
            try contentAlong(t, it.id, ma, cross_size, basis, probe_avail)
        else if (limitedAlong(cs, ma) and cs.aspect_ratio == 0 and sizeOf(cs, ma).content == .none)
            // Its limits hold what it comes to, not what it starts from.
            try contentAlong(t, it.id, ma, cross_size, basis, probe_avail)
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
                if (it.base >= spec) it.min_on_shrink = spec else it.main_mm[0] = @min(spec, it.main_mm[1], try minAlong(t, it.id, ma, cross_size, basis, probe_avail));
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
            const outer = marginsAlong(it.margin, ma) + if (row) try rowContribution(t, it, s, inner, basis, inner_avail) else it.hypo;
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
            const min = @min(spec, it.main_mm[1], try minAlong(t, it.id, ma, cross_size, basis, room));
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
        takeBaseline(t, id, if (items.len > 0) items[if (reversed) line.end - 1 else line.start].id else null);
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
        break :blk (try t.layout(it.id, .{ null, itemCrossKnown(t, it, s, inner, basis, 1) }, basis, avail, .size))[0];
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
    const content = try contentAlong(t, id, axis, known, cb, avail);
    if (s.aspect_ratio == 0) return content;
    const across = 1 - axis;
    const pb = paddingBorder(s, cb[0]);
    const mm = minMax(s, across, cb[across], pb);
    return if (known[across]) |k| ratioAcross(s, k, across, pb) else clamp(content, .{ ratioAcross(s, mm[0], across, pb), ratioAcross(s, mm[1], across, pb) });
}

/// The size on `axis` of what is in a box, whatever size and limits its style gives it.
pub fn contentAlong(t: *Tree, id: NodeId, axis: u1, known: [2]?f32, cb: [2]?f32, avail: [2]Avail) Error!f32 {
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
pub fn takeBaseline(t: *Tree, id: NodeId, first: ?NodeId) void {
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
pub fn distribute(j: style.Justify, free: f32, n: usize) [2]f32 {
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

const Length = style.Length;
const testing = std.testing;
const Words = Tree.Words;
const expectRect = Tree.expectRect;
const Placing = Tree.Placing;
const expectPlacing = Tree.expectPlacing;
const boxOf = Tree.boxOf;
const with = Tree.with;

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

fn padLeft(v: f32) @FieldType(Computed, "padding") {
    var p: @FieldType(Computed, "padding") = .all(.zero);
    p.left = .{ .px = v };
    return p;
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
