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

/// A flex container being laid out: what its steps share.
const Flex = struct {
    t: *Tree,
    s: *const Computed,
    row: bool,
    /// The axis its lines run along, and the one across.
    ma: u1,
    ca: u1,
    pb: [4]f32,
    /// The box it is in, where known.
    cb: [2]?f32,
    /// Its content box, where known, and the room for it.
    inner: [2]?f32,
    inner_avail: [2]Avail,
    /// What percentages in it are of.
    basis: [2]?f32,
    gap_main: f32,
    gap_cross: f32,

    /// The children it lays out, in order.
    fn collect(f: *const Flex, id: NodeId) Error![]Item {
        var list: std.ArrayList(Item) = .empty;
        try list.ensureTotalCapacityPrecise(f.t.scratch.allocator(), f.t.childrenOf(id).len);
        var ordered = true;
        for (f.t.childrenOf(id)) |child| {
            const cs = f.t.nodes.items(.style)[child];
            if (!inFlow(cs)) continue;
            if (cs.order != 0) ordered = false;
            const cpb = paddingBorder(cs, f.inner[0]);
            list.appendAssumeCapacity(.{
                .id = child,
                .order = cs.order,
                .margin = margins(cs, f.inner[0]),
                .pb = cpb,
                .main_mm = minMax(cs, f.ma, f.basis[f.ma], cpb),
                .cross_mm = minMax(cs, f.ca, f.basis[f.ca], cpb),
            });
        }
        if (!ordered) stableSort(Item, list.items, struct {
            fn lt(_: void, a: Item, b: Item) bool {
                return a.order < b.order;
            }
        }.lt);
        return list.items;
    }

    /// What each item starts from, before the room is shared: its base size and limits along the line.
    fn baseSizes(f: *const Flex, items: []Item) Error!void {
        const content_avail: Avail = if (f.inner_avail[f.ma] == .min_content) .min_content else .max_content;
        for (items) |*it| {
            const cs = f.styleOf(it);
            // In a column, an item that does not stretch is as wide as its content, which its
            // height follows. In one that wraps, none stretches before the columns are known.
            const cross_known = f.crossKnown(it) orelse if (f.row or (cs.aspect_ratio == 0 and f.stretches(it) and !f.wraps())) null else blk: {
                const w = try f.t.shrinkToFit(it.id, f.basis, .{ f.inner_avail[0].minus(marginsAlong(it.margin, 0)), .max_content }) orelse break :blk null;
                break :blk clamp(w, it.cross_mm);
            };
            it.across = cross_known;
            var cross_size: [2]?f32 = undefined;
            cross_size[f.ma] = null;
            cross_size[f.ca] = cross_known;
            var probe_avail: [2]Avail = undefined;
            probe_avail[f.ma] = content_avail;
            probe_avail[f.ca] = f.roomAcross(it, cross_known);
            const from = if (!cs.flex_basis.auto) specified(cs, cs.flex_basis, f.ma, f.basis[f.ma], it.pb) else sizeAt(cs, f.ma, f.basis[f.ma], it.pb);
            it.settled = f.basis[f.ma] != null or from != null;
            it.base = if (from) |b|
                @max(b, along(it.pb, f.ma))
            else if (!cs.flex_basis.auto)
                // A percentage of an unknown size is as `content`, past the item's own size.
                try unlimitedAlong(f.t, it.id, f.ma, cross_size, f.basis, probe_avail)
            else if (limitedAlong(cs, f.ma) and sizeOf(cs, f.ma).content == .none)
                // Its limits hold what it comes to, not what it starts from.
                try unlimitedAlong(f.t, it.id, f.ma, cross_size, f.basis, probe_avail)
            else
                (try f.t.layout(it.id, cross_size, f.basis, probe_avail, .size))[f.ma];
            // The automatic minimum of a flex item that does not clip: its min-content size, or its
            // specified size if smaller.
            const min_len = if (f.ma == 0) cs.min_width else cs.min_height;
            const clips = (if (f.ma == 0) cs.overflow_x else cs.overflow_y) != .visible;
            if (min_len.auto and !clips) {
                probe_avail[f.ma] = .min_content;
                if (sizeAt(cs, f.ma, f.basis[f.ma], it.pb)) |spec| {
                    // No more than its size, so it only matters once the item has to shrink.
                    if (it.base >= spec) it.min_on_shrink = spec else it.main_mm[0] = @min(spec, it.main_mm[1], try minAlong(f.t, it.id, f.ma, cross_size, f.basis, probe_avail));
                } else if (content_avail == .max_content and cs.flex_basis.auto and cs.aspect_ratio == 0 and sizeOf(cs, f.ma).content == .none and f.t.nodes.items(.measure)[it.id] != null and f.t.nodes.items(.count)[it.id] == 0) {
                    // What is measured, as text, starts from its most, which its least is within.
                    it.min_on_shrink = inf;
                } else it.main_mm[0] = @min(it.main_mm[1], (try f.t.layout(it.id, cross_size, f.basis, probe_avail, .size))[f.ma]);
            }
            it.main_mm[0] = @max(it.main_mm[0], along(it.pb, f.ma));
            it.hypo = clamp(it.base, it.main_mm);
        }
    }

    /// How long the lines are when the box is not told: the content's, fitted to what is available.
    fn mainOfContent(f: *const Flex, items: []const Item) Error!f32 {
        if (f.inner[f.ma]) |v| return v;
        if (!f.row and f.s.flex_wrap != .nowrap) {
            // As tall as its longest column, which its max height wraps.
            const limit = f.columnLimit();
            var longest: f32 = 0;
            var used: f32 = 0;
            for (items, 0..) |*it, i| {
                const outer = it.hypo + marginsAlong(it.margin, f.ma);
                if (i > 0 and used + f.gap_main + outer > limit) {
                    longest = @max(longest, used);
                    used = outer;
                } else used += outer + if (i > 0) f.gap_main else 0;
            }
            longest = @max(longest, used);
            return clamp(longest + along(f.pb, f.ma), minMax(f.s, f.ma, f.cb[f.ma], f.pb)) - along(f.pb, f.ma);
        }
        var sum: f32 = 0;
        var widest: f32 = 0;
        for (items, 0..) |*it, i| {
            const outer = marginsAlong(it.margin, f.ma) + if (f.row) try f.rowContribution(it) else it.hypo;
            sum += outer + if (i > 0) f.gap_main else 0;
            // A line of its own holds an item by its width or its content's least, whatever its base size.
            const own = if (!f.row or f.s.flex_wrap == .nowrap) 0 else clamp(styled(f.styleOf(it), 0, null, f.basis[0]) orelse
                (try f.t.layout(it.id, .{ null, null }, f.basis, .{ .min_content, .max_content }, .size))[0], it.main_mm);
            widest = @max(widest, own + marginsAlong(it.margin, f.ma));
        }
        const want = if (f.s.flex_wrap == .nowrap) sum else if (f.inner_avail[f.ma] == .min_content) widest else @max(sum, if (items.len > 0) widest else 0);
        const fitted = if (f.row) @min(want, f.inner_avail[f.ma].value() orelse inf) else want;
        return clamp(fitted + along(f.pb, f.ma), minMax(f.s, f.ma, f.cb[f.ma], f.pb)) - along(f.pb, f.ma);
    }

    /// How tall a column may be before it breaks: not only as its content is.
    fn columnLimit(f: *const Flex) f32 {
        return f.basis[1] orelse minMax(f.s, 1, f.cb[1], f.pb)[1] - along(f.pb, 1);
    }

    /// Breaks the items into lines no longer than `limit`; one, if they do not wrap.
    fn breakLines(f: *const Flex, items: []const Item, limit: f32) Error![]Line {
        var lines: std.ArrayList(Line) = .empty;
        var start: usize = 0;
        var used: f32 = 0;
        for (items, 0..) |*it, i| {
            const outer = it.hypo + marginsAlong(it.margin, f.ma);
            if (f.s.flex_wrap != .nowrap and i > start and used + f.gap_main + outer > limit + 0.001) {
                try lines.append(f.t.scratch.allocator(), .{ .start = start, .end = i });
                start = i;
                used = outer;
            } else used += outer + if (i > start) f.gap_main else 0;
        }
        try lines.append(f.t.scratch.allocator(), .{ .start = start, .end = items.len });
        return lines.items;
    }

    /// Grows or shrinks the items of a line to fill it.
    fn shareLine(f: *const Flex, line_items: []Item, main_inner: f32) Error!void {
        var hypo: f32 = f.gap_main * @as(f32, @floatFromInt(line_items.len -| 1));
        for (line_items) |*it| hypo += it.hypo + marginsAlong(it.margin, f.ma);
        if (hypo > main_inner) for (line_items) |*it| {
            const spec = it.min_on_shrink orelse continue;
            if (f.styleOf(it).flex_shrink == 0) continue;
            var cross_size: [2]?f32 = .{ null, null };
            cross_size[f.ca] = it.across;
            var room: [2]Avail = .{ .min_content, .min_content };
            room[f.ca] = f.roomAcross(it, it.across);
            const min = @min(spec, it.main_mm[1], try minAlong(f.t, it.id, f.ma, cross_size, f.basis, room));
            it.main_mm[0] = @max(min, along(it.pb, f.ma));
        };
        resolveFlexible(line_items, f.t, f.ma, main_inner, f.gap_main);
    }

    /// The size of an item across its line, before it is stretched.
    fn crossOf(f: *const Flex, it: *const Item, offered: Avail) Error!f32 {
        const cs = f.styleOf(it);
        if (sizeAt(cs, f.ca, f.basis[f.ca], it.pb)) |c| return clamp(@max(c, along(it.pb, f.ca)), it.cross_mm);
        var known: [2]?f32 = undefined;
        // Stretched to a width that is only its content's, which is not of its height.
        known[f.ma] = if (!f.row and cs.aspect_ratio > 0 and f.inner[0] == null) null else it.main;
        known[f.ca] = null;
        var avail: [2]Avail = undefined;
        avail[f.ma] = if (f.row or it.settled) .{ .definite = it.main } else .max_content;
        const room = offered.minus(marginsAlong(it.margin, f.ca));
        // In a wrapping column, a line is as wide as its items want to be.
        if ((f.stretches(it) and (f.row or !f.wraps())) or room != .definite) {
            avail[f.ca] = room;
            return clamp((try f.t.layout(it.id, known, f.basis, avail, .size))[f.ca], it.cross_mm);
        }
        // Fit-content: the content's size, within what the line offers.
        avail[f.ca] = .max_content;
        const most = (try f.t.layout(it.id, known, f.basis, avail, .size))[f.ca];
        if (most <= room.definite) return clamp(most, it.cross_mm);
        avail[f.ca] = .min_content;
        const least = (try f.t.layout(it.id, known, f.basis, avail, .size))[f.ca];
        return clamp(@min(most, @max(room.definite, least)), it.cross_mm);
    }

    /// Sizes the items of a line across it, and returns how much of the box the line takes.
    fn sizeAcross(f: *const Flex, items: []Item) Error!f32 {
        var most: f32 = 0;
        for (items) |*it| {
            it.cross = try f.crossOf(it, f.inner_avail[f.ca]);
            most = @max(most, it.cross + marginsAlong(it.margin, f.ca));
        }
        // Boxes lined up by their baselines reach as far as the most above and below it do.
        if (f.ma == 0) {
            var above: f32 = 0;
            var below: f32 = -inf;
            for (items) |*it| if (f.isBaseline(it)) {
                const known_item: [2]?f32 = .{ it.main, it.cross };
                const b = try f.t.probeBaseline(it.id, known_item, f.basis, .{ .{ .definite = it.main }, if (f.stretches(it)) .{ .definite = it.cross } else .max_content }) orelse it.cross;
                above = @max(above, b + it.margin[top].?);
                below = @max(below, it.cross - b + it.margin[bottom].?);
            };
            most = @max(most, above + below);
        }
        return most;
    }

    /// The size across the lines when the box is not told: theirs.
    fn crossOfLines(f: *const Flex, lines: []const Line) f32 {
        if (f.inner[f.ca]) |v| return v;
        var sum: f32 = 0;
        for (lines, 0..) |l, i| sum += l.cross + if (i > 0) f.gap_cross else 0;
        // Columns are as narrow as one item, as browsers have it.
        if (!f.row and f.s.flex_wrap != .nowrap and f.inner_avail[0] == .min_content) {
            sum = 0;
            for (lines) |l| sum = @max(sum, l.cross);
        }
        return clamp(sum + along(f.pb, f.ca), minMax(f.s, f.ca, f.cb[f.ca], f.pb)) - along(f.pb, f.ca);
    }

    /// Spreads the lines over the box, by `align-content`.
    fn alignLines(f: *const Flex, lines: []Line, cross_inner: f32) void {
        var sum: f32 = 0;
        for (lines, 0..) |l, i| sum += l.cross + if (i > 0) f.gap_cross else 0;
        var free = cross_inner - sum;
        const n: f32 = @floatFromInt(lines.len);
        if (f.s.flex_wrap == .nowrap) free = 0;
        if (f.s.align_content == .stretch and free > 0) {
            for (lines) |*l| l.cross += free / n;
            free = 0;
        }
        const d = distribute(f.s.align_content, free, lines.len);
        const spills = free < 0 and (f.s.align_content == .space_around or f.s.align_content == .space_evenly);
        var pos = if (spills and f.s.flex_wrap == .wrap_reverse) free else d[0];
        for (lines) |*l| {
            l.pos = pos;
            pos += l.cross + f.gap_cross + d[1];
        }
    }

    /// Gives stretched items the size of their line across.
    fn stretch(f: *const Flex, line: Line, line_items: []Item) void {
        for (line_items) |*it| if (f.stretches(it)) {
            it.cross = clamp(@max(line.cross - marginsAlong(it.margin, f.ca), along(it.pb, f.ca)), it.cross_mm);
        };
    }

    /// Lets the items of a column that do not stretch be as wide as the column has room for, which
    /// a wider one of them may have made more than the box has.
    fn widen(f: *const Flex, line: Line, line_items: []Item) Error!void {
        for (line_items) |*it| if (!f.stretches(it) and it.cross + marginsAlong(it.margin, f.ca) < line.cross) {
            it.cross = try f.crossOf(it, .{ .definite = line.cross });
        };
    }

    /// Places the items of a line: along it by auto margins, then `justify-content`; across it by auto
    /// margins, then `align-self`.
    fn alignItems(f: *const Flex, line: Line, line_items: []Item, main_inner: f32, cross_inner: f32) void {
        var used: f32 = 0;
        var autos: f32 = 0;
        for (line_items, 0..) |*it, i| {
            used += it.outerMain(f.ma) + if (i > 0) f.gap_main else 0;
            if (it.margin[startSide(f.ma)] == null) autos += 1;
            if (it.margin[endSide(f.ma)] == null) autos += 1;
        }
        var free = main_inner - used;
        const auto_margin: f32 = if (free > 0 and autos > 0) free / autos else 0;
        if (autos > 0 and free > 0) free = 0;
        const d = distribute(f.s.justify_content, free, line_items.len);
        // Reversed, an axis starts at the far side, margins and all.
        const reverse = f.reversed();
        const up = f.s.flex_wrap == .wrap_reverse;
        const spills = free < 0 and (f.s.justify_content == .space_around or f.s.justify_content == .space_evenly);
        // What does not fit spills past the end of the box, whichever way it runs.
        var pos = if (spills and reverse) free else d[0];
        for (line_items) |*it| {
            const ms = it.margin[if (reverse) endSide(f.ma) else startSide(f.ma)] orelse auto_margin;
            const me = it.margin[if (reverse) startSide(f.ma) else endSide(f.ma)] orelse auto_margin;
            pos += ms;
            it.pos_main = if (reverse) main_inner - pos - it.main else pos;
            pos += it.main + me + f.gap_main + d[1];

            const cfree = line.cross - it.cross - marginsAlong(it.margin, f.ca);
            const cms = it.margin[if (up) endSide(f.ca) else startSide(f.ca)];
            const cme = it.margin[if (up) startSide(f.ca) else endSide(f.ca)];
            const off = (cms orelse 0) + (autoOffset(cms, cme, cfree) orelse switch (f.alignment(it)) {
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

    /// Lays out what is in the items, where they were placed.
    fn place(f: *const Flex, items: []const Item, out: [2]f32) Error!void {
        for (items) |*it| {
            var k: [2]?f32 = undefined;
            k[f.ma] = it.main;
            k[f.ca] = it.cross;
            const settled = if (f.row) f.stretches(it) or sizeAt(f.styleOf(it), 1, f.basis[1], it.pb) != null else it.settled;
            const got = try f.t.layout(it.id, k, f.basis, .{ .{ .definite = k[0].? }, if (settled) .{ .definite = k[1].? } else .max_content }, .place);
            var r: Rect = .{ .w = got[0], .h = got[1] };
            const xy: [2]f32 = if (f.ma == 0) .{ it.pos_main, it.pos_cross } else .{ it.pos_cross, it.pos_main };
            r.x = f.pb[left] + xy[0];
            r.y = f.pb[top] + xy[1];
            offsetRelative(&r, f.styleOf(it), .{ out[0] - along(f.pb, 0), f.basis[1] });
            f.t.nodes.items(.rect)[it.id] = r;
        }
    }

    /// Moves the items of a row aligned to `baseline` down, so that their first baselines meet the
    /// lowest one in the line.
    fn meetBaselines(f: *const Flex, items: []const Item) void {
        var lowest: ?f32 = null;
        for (items) |*it| if (f.isBaseline(it)) {
            const b = f.t.nodes.items(.baseline)[it.id] orelse it.cross;
            const at = b + (it.margin[top] orelse 0);
            lowest = if (lowest) |l| @max(l, at) else at;
        };
        const low = lowest orelse return;
        for (items) |*it| if (f.isBaseline(it)) {
            const b = f.t.nodes.items(.baseline)[it.id] orelse it.cross;
            f.t.nodes.items(.rect)[it.id].y += low - (b + (it.margin[top] orelse 0));
        };
    }

    /// What an item adds to a row as wide as its content: its own width or its content's, which
    /// its base size holds unless it can grow or shrink from it.
    fn rowContribution(f: *const Flex, it: *const Item) Error!f32 {
        const cs = f.styleOf(it);
        const w = styled(cs, 0, null, f.inner[0]) orelse blk: {
            const across = f.crossKnown(it);
            const avail: [2]Avail = .{ if (f.inner_avail[0] == .min_content) .min_content else .max_content, f.roomAcross(it, across) };
            break :blk (try f.t.layout(it.id, .{ null, across }, f.basis, avail, .size))[0];
        };
        // A percentage it cannot have yet holds nothing.
        if (!cs.flex_basis.auto and cs.flex_basis.definite(f.basis[0]) == null) return clamp(w, it.main_mm);
        const grown = if (cs.flex_grow == 0) @min(w, it.base) else w;
        return clamp(if (cs.flex_shrink == 0) @max(grown, it.base) else grown, it.main_mm);
    }

    /// The room across for an item, all of it its own where its height is known.
    fn roomAcross(f: *const Flex, it: *const Item, known: ?f32) Avail {
        if (f.row) if (known) |h| return .{ .definite = h };
        return f.inner_avail[f.ca].minus(marginsAlong(it.margin, f.ca));
    }

    /// The cross size an item is laid out at while finding its main size: its own, or the line's
    /// when it will stretch in a container of known cross size.
    fn crossKnown(f: *const Flex, it: *const Item) ?f32 {
        const cs = f.styleOf(it);
        if (sizeAt(cs, f.ca, f.basis[f.ca], it.pb)) |c| return clamp(@max(c, along(it.pb, f.ca)), it.cross_mm);
        if (f.alignment(it) != .stretch or f.s.flex_wrap != .nowrap) return null;
        // A content keyword sizes it, not the line.
        if (sizeOf(cs, f.ca).content != .none) return null;
        if (it.margin[startSide(f.ca)] == null or it.margin[endSide(f.ca)] == null) return null;
        // Nor does a height that is only the content's.
        if (f.ca == 1 and f.basis[1] == null) return null;
        const c = f.inner[f.ca] orelse return null;
        return clamp(@max(c - marginsAlong(it.margin, f.ca), along(it.pb, f.ca)), it.cross_mm);
    }

    fn styleOf(f: *const Flex, it: *const Item) *const Computed {
        return f.t.nodes.items(.style)[it.id];
    }

    fn alignment(f: *const Flex, it: *const Item) @FieldType(Computed, "align_items") {
        const own = f.styleOf(it).align_self;
        return if (own == .auto) f.s.align_items else own;
    }

    fn stretches(f: *const Flex, it: *const Item) bool {
        return f.alignment(it) == .stretch and sizeOf(f.styleOf(it), f.ca).auto and it.margin[startSide(f.ca)] != null and it.margin[endSide(f.ca)] != null;
    }

    fn isBaseline(f: *const Flex, it: *const Item) bool {
        return f.alignment(it) == .baseline and it.margin[top] != null and it.margin[bottom] != null;
    }

    fn wraps(f: *const Flex) bool {
        return f.s.flex_wrap != .nowrap;
    }

    fn reversed(f: *const Flex) bool {
        return f.s.flex_direction == .row_reverse or f.s.flex_direction == .column_reverse;
    }
};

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
    const f: Flex = .{ .t = t, .s = s, .row = row, .ma = ma, .ca = ca, .pb = pb, .cb = cb, .inner = inner, .inner_avail = inner_avail, .basis = basis, .gap_main = gap_main, .gap_cross = gap_cross };

    const items = try f.collect(id);
    try f.baseSizes(items);
    const main_inner = @max(0, try f.mainOfContent(items));
    const lines = try f.breakLines(items, if (row) main_inner else f.columnLimit());
    for (lines) |*line| {
        const line_items = items[line.start..line.end];
        try f.shareLine(line_items, main_inner);
        line.cross = try f.sizeAcross(line_items);
    }
    // A single line takes the container's cross size, within its min and max.
    const single = s.flex_wrap == .nowrap;
    const cross_inner = @max(0, f.crossOfLines(lines));
    if (single) lines[0].cross = cross_inner;
    f.alignLines(lines, cross_inner);
    for (lines) |line| {
        const line_items = items[line.start..line.end];
        if (!row and f.wraps()) try f.widen(line, line_items);
        f.stretch(line, line_items);
        f.alignItems(line, line_items, main_inner, cross_inner);
    }

    var out: [2]f32 = undefined;
    out[ma] = size[ma] orelse main_inner + along(pb, ma);
    out[ca] = size[ca] orelse cross_inner + along(pb, ca);
    if (mode == .place) {
        try f.place(items, out);
        if (row) for (lines) |line| f.meetBaselines(items[line.start..line.end]);
        // The container's baseline is its first item's, or, as CSS synthesizes one for an
        // item without, that item's bottom edge: a button holding only an icon sits on a line
        // by the icon's bottom.
        const line = lines[if (s.flex_wrap == .wrap_reverse) lines.len - 1 else 0];
        takeBaseline(t, id, if (items.len > 0) items[if (f.reversed()) line.end - 1 else line.start].id else null);
        t.setContent(id, pb, out);
    }
    return out;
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
    return sizeWithout(t, id, axis, true, known, cb, avail);
}

/// As `contentAlong`, or by its aspect ratio if it has one.
fn unlimitedAlong(t: *Tree, id: NodeId, axis: u1, known: [2]?f32, cb: [2]?f32, avail: [2]Avail) Error!f32 {
    return sizeWithout(t, id, axis, false, known, cb, avail);
}

fn sizeWithout(t: *Tree, id: NodeId, axis: u1, no_ratio: bool, known: [2]?f32, cb: [2]?f32, avail: [2]Avail) Error!f32 {
    const s = t.nodes.items(.style)[id];
    if ((no_ratio or s.aspect_ratio == 0) and t.nodes.items(.count)[id] == 0 and t.nodes.items(.measure)[id] == null) return along(paddingBorder(s, cb[0]), axis);
    var unsized = s.*;
    if (axis == 0) {
        unsized.width = .auto_;
        unsized.min_width = .auto_;
        unsized.max_width = .auto_;
    } else {
        unsized.height = .auto_;
        unsized.min_height = .auto_;
        // Where its height breaks its columns, they are as tall as that makes them.
        unsized.max_height = if (!wrapsColumns(s)) .auto_ else if (s.height.auto) s.max_height else s.height;
    }
    if (no_ratio) unsized.aspect_ratio = 0;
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

/// Whether its least or most size can hold what is in it. A least of 0 never does.
fn limitedAlong(s: *const Computed, axis: u1) bool {
    const min, const max = if (axis == 0) .{ s.min_width, s.max_width } else .{ s.min_height, s.max_height };
    return !max.auto or !(min.auto or std.meta.eql(min, .zero));
}

/// Whether how tall its content is depends on where its max height breaks it into columns.
pub fn wrapsColumns(s: *const Computed) bool {
    return (s.display == .flex or s.display == .inline_flex) and s.flex_wrap != .nowrap and (s.flex_direction == .column or s.flex_direction == .column_reverse);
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
const oneMargin = Tree.oneMargin;
const px = Tree.px;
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

const columns_wrap: Computed = .{ .display = .flex, .flex_direction = .column, .flex_wrap = .wrap };

test "in a wrapping column, a box that does not stretch is as wide as its column lets it be" {
    // The 60 wide one makes the column wide enough for the two boxes to stay on one line.
    try expectPlacing(.{ .style = with(columns_wrap, .{ .width = px(30), .align_items = .start }), .at = .{ 0, 0, 30, 20 }, .kids = &.{
        .{ .style = .{ .display = .flex, .flex_wrap = .wrap }, .at = .{ 0, 0, 50, 10 }, .kids = &.{
            .{ .style = boxOf(20, 0), .at = .{ 0, 0, 20, 0 } },
            .{ .style = boxOf(30, 10), .at = .{ 20, 0, 30, 10 } },
        } },
        .{ .style = boxOf(60, 10), .at = .{ 0, 10, 60, 10 } },
    } });
}

test "in a wrapping column, a box is as tall as its own width makes it, not the column's" {
    try expectPlacing(.{ .style = columns_wrap, .at = .{ 0, 0, 400, 0 }, .kids = &.{
        .{ .style = .{}, .at = .{ 0, 0, 400, 0 }, .kids = &.{.{ .style = .{ .aspect_ratio = 2 }, .at = .{ 0, 0, 400, 200 } }} },
    } });
}

test "a column as tall as its content does not break by a negative margin" {
    try expectPlacing(.{ .style = columns_wrap, .at = .{ 0, 0, 400, 40 }, .kids = &.{
        .{ .style = boxOf(20, 50), .at = .{ 0, 0, 20, 50 } },
        .{ .style = with(boxOf(20, 0), .{ .margin = oneMargin(.bottom, px(-10)) }), .at = .{ 0, 50, 20, 0 } },
    } });
}

test "a max height breaks a column into shorter ones, as tall as the tallest" {
    const inner = with(columns_wrap, .{ .max_height = px(70) });
    try expectPlacing(.{ .style = .{ .display = .flex, .flex_direction = .column }, .at = .{ 0, 0, 400, 40 }, .kids = &.{
        .{ .style = inner, .at = .{ 0, 0, 400, 40 }, .kids = &.{
            .{ .style = boxOf(20, 40), .at = .{ 0, 0, 20, 40 } },
            .{ .style = boxOf(20, 35), .at = .{ 200, 0, 20, 35 } },
        } },
    } });
}

test "a flex basis that is a percentage of an unknown height is the content's" {
    // The height by its ratio is content; percentages in it are of nothing.
    try expectPlacing(.{ .style = .{ .display = .flex, .flex_direction = .column }, .at = .{ 0, 0, 400, 230 }, .kids = &.{
        .{ .style = .{ .aspect_ratio = 2, .flex_basis = .{ .pct = 40 } }, .at = .{ 0, 0, 400, 200 } },
        .{ .style = .{ .height = px(90), .flex_basis = .{ .pct = 40 } }, .at = .{ 0, 200, 400, 30 }, .kids = &.{
            .{ .style = .{ .height = .{ .pct = 50 } }, .at = .{ 0, 0, 400, 0 } },
            .{ .style = .{ .height = px(30) }, .at = .{ 0, 0, 400, 30 } },
        } },
    } });
}

test "boxes shrink from the height their ratio gives, not from its limit" {
    try expectPlacing(.{ .style = .{ .display = .flex, .flex_direction = .column, .height = px(100) }, .at = .{ 0, 0, 400, 100 }, .kids = &.{
        .{ .style = .{ .height = px(50) }, .at = .{ 0, 0, 400, 20 } },
        .{ .style = .{ .aspect_ratio = 2, .min_height = .zero, .max_height = px(120) }, .at = .{ 0, 20, 400, 80 } },
    } });
}
