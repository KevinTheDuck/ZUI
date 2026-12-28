//! Boxes out of the flow: absolute, fixed, and those in the top layer.

const style = @import("style");
const Tree = @import("Tree.zig");
const Avail = Tree.Avail;
const ratioAcross = Tree.ratioAcross;
const Computed = style.Computed;

const Error = Tree.Error;
const NodeId = Tree.NodeId;
const Rect = Tree.Rect;
const acrossLimits = Tree.acrossLimits;
const along = Tree.along;
const clamp = Tree.clamp;
const endSide = Tree.endSide;
const left = Tree.left;
const margins = Tree.margins;
const marginsAlong = Tree.marginsAlong;
const minMax = Tree.minMax;
const no_node = Tree.no_node;
const paddingBorder = Tree.paddingBorder;
const rect = Tree.rect;
const right = Tree.right;
const startSide = Tree.startSide;
const styled = Tree.styled;
const top = Tree.top;

/// Places absolute and fixed boxes against their containing block: the padding box of the
/// nearest positioned ancestor (or transformed/backdrop-blurred ancestor, which also traps
/// `position: fixed`), or the viewport. `origin` is `id`'s border box in viewport space.
pub fn placeAbsolute(t: *Tree, id: NodeId, origin: [2]f32, cb: Containing, fixed_cb: Containing, viewport: Rect, is_root: bool) Error!void {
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
    // Without where its absolute boxes were before.
    t.setContent(id, pb, .{ id_rect.w, id_rect.h });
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
        const box = if (!is_abs) own else if (cs.position == .fixed) child_fixed else own_cb;
        if (is_abs) try absolute(t, child, box.rect, staticPosition(t, id, child, origin, pb, if (box.id == id) padding_box else null), origin);
        if (t.nodes.items(.count)[child] > 0 and t.nodes.items(.has_abs)[child]) {
            const r = t.nodes.items(.rect)[child];
            try placeAbsolute(t, child, .{ origin[0] + r.x, origin[1] + r.y }, own_cb, child_fixed, viewport, false);
        }
        // The box that holds it scrolls to it.
        if (box.id != no_node) {
            const r = t.nodes.items(.rect)[child];
            const border = styles[box.id].border;
            t.addReach(box.id, child, .{ origin[0] + r.x - box.rect.x + border.left, origin[1] + r.y - box.rect.y + border.top });
        }
    }
}

pub const TopLayer = union(enum) { none, viewport, room: [2]f32 };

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
    // A width the ratio makes of the height between its insets, once limited, gives the height.
    if (s.aspect_ratio > 0 and known[0] == null and s.width.content == .none and styled(s, 1, cb.h, cb.w) == null) if (known[1]) |h| {
        const w = ratioAcross(s, h, 1, pb);
        known[0] = clamp(w, minMax(s, 0, cb.w, pb));
        if (known[0].? != w) known[1] = clamp(ratioAcross(s, known[0].?, 0, pb), minMax(s, 1, cb.h, pb));
    };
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
        const high: Avail = if (known[1]) |h| .{ .definite = h } else .max_content;
        const max_c = (try t.layout(id, .{ null, known[1] }, cbs, .{ .max_content, high }, .size))[0];
        const min_c = (try t.layout(id, .{ null, known[1] }, cbs, .{ .min_content, high }, .size))[0];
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

const std = @import("std");
const testing = std.testing;
const expectRect = Tree.expectRect;
const px = Tree.px;
const expectPlacing = Tree.expectPlacing;
const boxOf = Tree.boxOf;
const with = Tree.with;
const oneMargin = Tree.oneMargin;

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

test "between insets, a width its limits hold gives the height by the aspect ratio" {
    try expectPlacing(.{ .style = .{ .position = .relative, .height = px(200) }, .at = .{ 0, 0, 400, 200 }, .kids = &.{
        .{ .style = .{ .position = .absolute, .inset = .{ .top = px(0), .right = .auto_, .bottom = px(0), .left = .auto_ }, .aspect_ratio = 1.5, .max_width = px(150) }, .at = .{ 0, 0, 150, 100 } },
    } });
}

test "between insets, a box is as wide as the columns its height breaks" {
    const pinned: Computed = .{ .display = .flex, .flex_direction = .column, .flex_wrap = .wrap, .position = .absolute, .inset = .{ .top = px(0), .right = .auto_, .bottom = px(0), .left = .auto_ } };
    try expectPlacing(.{ .style = .{ .position = .relative, .height = px(100) }, .at = .{ 0, 0, 400, 100 }, .kids = &.{
        .{ .style = pinned, .at = .{ 0, 0, 30, 100 }, .kids = &.{
            .{ .style = boxOf(10, 40), .at = .{ 0, 0, 10, 40 } },
            .{ .style = .{ .width = px(20), .height = .{ .pct = 90 } }, .at = .{ 10, 0, 20, 90 } },
        } },
    } });
}
