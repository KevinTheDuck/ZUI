//! Grids: placing the items, sizing the tracks, as CSS grid does.

const std = @import("std");
const stableSort = @import("core").stableSort;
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
const clamp = Tree.clamp;
const distribute = @import("flex.zig").distribute;
const endSide = Tree.endSide;
const fillWidth = Tree.fillWidth;
const finish = Tree.finish;
const inFlow = @import("block.zig").inFlow;
const inf = Tree.inf;
const left = Tree.left;
const margins = Tree.margins;
const marginsAlong = Tree.marginsAlong;
const minMax = Tree.minMax;
const offsetRelative = @import("block.zig").offsetRelative;
const paddingBorder = Tree.paddingBorder;
const percentHeight = @import("block.zig").percentHeight;
const wrapsColumns = @import("flex.zig").wrapsColumns;
const sizeAt = Tree.sizeAt;
const sizeOf = Tree.sizeOf;
const startSide = Tree.startSide;
const styled = Tree.styled;
const top = Tree.top;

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
        known[oa] = if (by_height) clamp(room, minMax(cs, 1, a.cb[1], a.pb)) else stretchedSize(t, a, oa, room) orelse if (oa == 0) try t.shrinkToFit(a.id, a.cb, .{ .{ .definite = room }, .max_content }) else null;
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
                space += try contribution(t, a, axis, step.contribution(), o);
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
        // By their factors with what they have already, where one that has more keeps it.
        var total = space;
        for (tracks) |tr| total += if (tr.flexible()) tr.base else 0;
        for (0..tracks.len) |_| {
            var factors: f32 = 0;
            var rest = total;
            for (tracks, share) |tr, x| {
                if (tr.flexible() and x == 0) factors += tr.max.fr else if (tr.flexible()) rest -= tr.base;
            }
            if (factors == 0) break;
            const fr = rest / factors;
            const over = for (tracks, share) |tr, *x| {
                if (tr.flexible() and x.* == 0 and tr.max.fr > 0 and tr.base > fr * tr.max.fr) {
                    x.* = -1;
                    break true;
                }
            } else false;
            if (over) continue;
            for (tracks, share) |tr, *x| {
                if (tr.flexible() and x.* == 0) x.* = fr * tr.max.fr - tr.base;
            }
            break;
        }
        for (share) |*x| x.* = @max(0, x.*);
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
            .min_content => tr.base = @max(tr.base, try contribution(t, a, axis, .min_content, o)),
            .max_content => tr.base = @max(tr.base, try contribution(t, a, axis, .max_content, o)),
            .auto => tr.base = @max(tr.base, try contribution(t, a, axis, .minimum, o)),
            else => {},
        }
        const limit = &content_limit[a.start[axis]];
        switch (tr.max) {
            .min_content => limit.* = @max(limit.* orelse 0, try contribution(t, a, axis, .min_content, o)),
            .max_content, .auto => limit.* = @max(limit.* orelse 0, try contribution(t, a, axis, sizing_kind, o)),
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
    try sizeSpanned(t, tracks, areas, axis, avail, gap, other, other_gap);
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
                const want = try contribution(t, a, axis, sizing_kind, o) - fixed;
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

/// Gives the items the widths of their areas, which their percentages are of.
fn settleWidths(t: *const Tree, areas: []Area, cols: []const GridTrack, gap: f32) void {
    for (areas) |*a| {
        const cs = t.nodes.items(.style)[a.id];
        a.cb[0] = spanSize(cols, a.start[0], a.span[0], gap);
        a.margin = margins(cs, a.cb[0]);
        a.pb = paddingBorder(cs, a.cb[0]);
    }
}

fn sizeRows(t: *Tree, s: *const Computed, rows: []GridTrack, areas: []Area, cols: []const GridTrack, height: ?f32, cb: [2]?f32, pb: [4]f32, avail: Avail, gaps: [2]f32) Error!void {
    const stretch = s.align_content == .stretch;
    try sizeTracks(t, rows, areas, 1, height, avail, gaps[1], cols, gaps[0], stretch);
    if (height != null) return;
    // The room a min height leaves is shared out, as a set height's is.
    const total = spanSize(rows, 0, @intCast(rows.len), gaps[1]) + along(pb, 1);
    const limited = clamp(total, minMax(s, 1, cb[1], pb));
    if (limited > total) try sizeTracks(t, rows, areas, 1, limited - along(pb, 1), avail, gaps[1], cols, gaps[0], stretch);
}

/// Whether how wide its content makes a box can depend on its height: by its own style, or that
/// of what a flex box stretches to it.
fn widthByHeight(t: *const Tree, id: NodeId) bool {
    const s = t.nodes.items(.style)[id];
    if (s.aspect_ratio > 0 or s.height.relative() or wrapsColumns(s)) return true;
    if (s.display != .flex and s.display != .inline_flex) return false;
    return for (t.childrenOf(id)) |k| {
        if (t.nodes.items(.style)[k].aspect_ratio > 0) break true;
    } else false;
}

pub fn grid(t: *Tree, id: NodeId, known: [2]?f32, cb: [2]?f32, avail: [2]Avail, mode: Mode) Error![2]f32 {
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
    try placeItems(t, areas, s, &counts);
    const cols = try gridTracks(t, s.grid_template_columns, s.grid_auto_columns, counts[0], inner[0]);
    const rows = try gridTracks(t, s.grid_template_rows, s.grid_auto_rows, counts[1], inner[1]);
    for (areas) |*a| {
        var h = gaps[1] * @as(f32, @floatFromInt(a.span[1] - 1));
        for (rows[a.start[1]..][0..a.span[1]]) |r| {
            if (r.min != .len or r.max != .len) break;
            h += r.min.len.definite(inner[1]).?;
        } else a.set_height = h;
    }
    try sizeTracks(t, cols, areas, 0, inner[0], inner_avail[0], gaps[0], null, gaps[1], s.justify_content == .stretch);
    settleWidths(t, areas, cols, gaps[0]);
    // A height that was only the content's makes the same rows again.
    const height = if (percentHeight(s, known, cb, avail, pb) != null) inner[1] else for (s.grid_template_rows) |r| {
        if (r != .fr and r != .auto and r != .min_content and r != .max_content) break inner[1];
    } else null;
    try sizeRows(t, s, rows, areas, cols, height, cb, pb, inner_avail[1], gaps);
    // Once more where a width follows from a height, now that those are known.
    if (for (areas) |a| {
        if (widthByHeight(t, a.id)) break true;
    } else false) {
        for (areas) |*a| {
            const cs = t.nodes.items(.style)[a.id];
            a.cb = .{ null, spanSize(rows, a.start[1], a.span[1], gaps[1]) };
            a.margin = margins(cs, null);
            a.pb = paddingBorder(cs, null);
        }
        try sizeTracks(t, cols, areas, 0, inner[0], inner_avail[0], gaps[0], rows, gaps[1], s.justify_content == .stretch);
        for (areas) |*a| a.cb[1] = null;
        settleWidths(t, areas, cols, gaps[0]);
        try sizeRows(t, s, rows, areas, cols, height, cb, pb, inner_avail[1], gaps);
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
                    k[i] = stretchedSize(t, a, ax, room[i]);
                }
            }
            if (k[0] == null) {
                // Shrink to fit the area.
                const max_c = try contribution(t, a, 0, .max_content, a.cb[1]) - marginsAlong(a.margin, 0);
                const min_c = try contribution(t, a, 0, .min_content, a.cb[1]) - marginsAlong(a.margin, 0);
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

const testing = std.testing;
const Measure = Tree.Measure;
const Words = Tree.Words;
const expectRect = Tree.expectRect;
const px = Tree.px;
const expectPlacing = Tree.expectPlacing;
const boxOf = Tree.boxOf;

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

test "a grid shares out the room its min height leaves, and spans among flexible columns by their share" {
    try expectPlacing(.{ .style = .{ .display = .grid, .min_height = .{ .px = 50 } }, .at = .{ 0, 0, 400, 50 }, .kids = &.{
        .{ .style = .{}, .at = .{ 0, 0, 400, 50 } },
    } });
    const spans: Computed = .{ .display = .grid, .width = .{ .px = 90 }, .grid_template_columns = &.{ .{ .fr = 2 }, .{ .fr = 1 } } };
    try expectPlacing(.{ .style = spans, .at = .{ 0, 0, 90, 10 }, .kids = &.{
        .{ .style = .{ .grid_column = .{ .span = 2 } }, .at = .{ 0, 0, 90, 10 }, .kids = &.{.{ .style = boxOf(120, 10), .at = .{ 0, 0, 120, 10 } }} },
    } });
}

test "columns are sized again once rows are, for items as wide as their height makes them" {
    const square: Computed = .{ .aspect_ratio = 1.5 };
    // The second column has the 18 that 12 of height make, and the first the rest.
    try expectPlacing(.{ .style = .{ .display = .grid, .grid_template_columns = &.{ .{ .fr = 1 }, .min_content } }, .at = .{ 0, 0, 400, 12 }, .kids = &.{
        .{ .style = .{ .height = .{ .px = 12 } }, .at = .{ 0, 0, 382, 12 } },
        .{ .style = square, .at = .{ 382, 0, 18, 12 } },
    } });
    try expectPlacing(.{ .style = .{ .display = .grid, .grid_template_columns = &.{ .{ .fr = 1 }, .min_content } }, .at = .{ 0, 0, 400, 12 }, .kids = &.{
        .{ .style = .{ .height = .{ .px = 12 } }, .at = .{ 0, 0, 382, 12 } },
        .{ .style = .{ .display = .flex }, .at = .{ 382, 0, 18, 12 }, .kids = &.{.{ .style = square, .at = .{ 0, 0, 18, 12 } }} },
    } });
}

test "an item over flexible columns grows them to their shares, not past what one has" {
    const columns: Computed = .{ .display = .grid, .grid_template_columns = &.{ .{ .fr = 2 }, .{ .fr = 2 } } };
    try expectPlacing(.{ .style = .{ .display = .flex }, .at = .{ 0, 0, 400, 20 }, .kids = &.{
        .{ .style = columns, .at = .{ 0, 0, 130, 20 }, .kids = &.{
            .{ .style = .{ .width = px(130), .height = px(10), .grid_column = .{ .span = 2 } }, .at = .{ 0, 0, 130, 10 } },
            .{ .style = boxOf(4, 10), .at = .{ 0, 10, 4, 10 } },
        } },
    } });
}
