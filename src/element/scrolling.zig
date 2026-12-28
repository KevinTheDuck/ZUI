//! Scroll containers and the viewport: their scroll states, the room their bars take and
//! the layout passes that make it, and scrolling a box into view.

const std = @import("std");
const scene = @import("scene");
const style = @import("style");
const Element = @import("Element.zig");
const paint_box = @import("paint.zig");
const Scroll = @import("Scroll.zig");
const Frame = @import("Frame.zig");
const TextInput = @import("TextInput.zig");

const Error = Frame.Error;
const no_parent = Frame.no_parent;

pub const Kept = struct { scroll: Scroll = .{}, seen: u32 = 0 };

pub const Scroller = struct {
    el: *Element,
    computed: *style.Computed,
    /// The pass that last found it: one whose box went with a view that rendered again is
    /// dropped without reading it.
    seen: u32 = 0,
};

/// A box with `on_resize`, and the pass that last found it, as a `Scroller`.
pub const Observed = struct {
    el: *Element,
    seen: u32 = 0,
};

pub fn dropUnseenScrollers(self: *Frame) void {
    var n: usize = 0;
    for (self.scrollers.items) |sc| if (sc.seen == self.visit_gen) {
        self.scrollers.items[n] = sc;
        n += 1;
    };
    self.scrollers.shrinkRetainingCapacity(n);
    n = 0;
    for (self.observed.items) |o| if (o.seen == self.visit_gen) {
        self.observed.items[n] = o;
        n += 1;
    };
    self.observed.shrinkRetainingCapacity(n);
}

pub fn touchScrollers(self: *Frame) error{OutOfMemory}!void {
    for (self.scrollers.items) |sc| {
        if (sc.el.scroll == null) {
            const e = try self.scrolls.getOrPut(self.gpa, sc.el.gid);
            if (!e.found_existing) e.value_ptr.* = .{};
            e.value_ptr.seen = self.visit_gen;
        }
    }
}

pub fn runLayoutPasses(self: *Frame, root: *Element) Error!void {
    try self.tree.compute(root.node, viewportClient(self), self.env);
    // Room was kept for the bars that showed last frame; when the content now needs others,
    // lay out again with those, as Chromium does when a scrollbar appears.
    var passes: u8 = 0;
    while (passes < 3) : (passes += 1) {
        const inner = try updateBars(self);
        const outer = updateViewport(self, root);
        if (!inner and !outer) break;
        if (outer) self.tree.markDirty(root.node);
        try self.tree.compute(root.node, viewportClient(self), self.env);
    }
    self.layouts +%= 1;
}

/// Lays out again if the text of an area, which edits change without a layout, now needs other
/// bars.
pub fn settleTexts(self: *Frame, root: *Element) Error!void {
    for (self.scrollers.items) |sc| {
        if (sc.el.kind == .input and TextInput.unsettled(sc.el)) break;
    } else return;
    if (!try updateBars(self)) return;
    try runLayoutPasses(self, root);
}

/// How big the content of `el` is, measured from its padding box: a text area's is its text.
pub fn contentOf(self: *Frame, el: *Element) Error![2]f32 {
    if (el.kind != .input or !el.data.input.multiline) return self.tree.contentSize(el.node);
    const c = el.computed;
    const r = self.tree.rect(el.node);
    const box = self.tree.contentBox(el.node);
    const size = try TextInput.sizeIn(el, self.env.?, box);
    return .{
        size[0] + r.w - c.border.left - c.border.right - c.gutter[0] - box[0],
        size[1] + r.h - c.border.top - c.border.bottom - c.gutter[1] - box[1],
    };
}

/// How far `content` goes past `room`, with half a pixel of slack, as layout rounds.
pub fn past(content: f32, room: f32) f32 {
    return if (content > room + 0.5) content - room else 0;
}

/// The room each of the page's bars takes from its content: none when they lie over it.
pub fn viewportGutter(self: *const Frame) f32 {
    return if (self.viewport_scrollbar.overlay) 0 else self.viewport_scrollbar.size;
}

/// The viewport's content area: the window beside its scrollbars.
pub fn viewportClient(self: *const Frame) [2]f32 {
    const size = viewportGutter(self);
    return .{
        @max(0, self.viewport_size[0] - if (self.viewport.bars[1]) size else 0),
        @max(0, self.viewport_size[1] - if (self.viewport.bars[0]) size else 0),
    };
}

pub const default_viewport_scrollbar: style.Computed.Scrollbar = style.Computed.Scrollbar.chromium;

/// The page's own bars: the theme's, else Chromium's. A root's `scrollbar` styles the bars
/// inside it, as `.app ::-webkit-scrollbar` does, not the page's.
pub fn resolveViewportScrollbar(env: *const Frame.Env, root_comp: *const style.Computed) style.Computed.Scrollbar {
    if (env.theme.viewport_scrollbar) |sb| return style.Computed.resolveScrollbar(sb, root_comp.color, root_comp.font_size, .{
        .theme = env.theme,
        .arena = env.arena,
        .viewport = env.viewport,
        .root_font_size = root_comp.font_size,
        .scale = env.scale,
    });
    return default_viewport_scrollbar;
}

/// Which bars the viewport needs for the layout just made; whether that changed. It scrolls to
/// what spills from the root as well. An axis the root clips does not scroll, as the root's
/// overflow passes to the viewport.
pub fn updateViewport(self: *Frame, root: *const Element) bool {
    const far = self.tree.reachOf(root.node);
    const c = root.computed;
    const size = viewportGutter(self);
    var want: [2]bool = .{ false, false };
    // Each bar narrows the room for the other.
    for (0..2) |_| {
        const room: [2]f32 = .{
            self.viewport_size[0] - if (want[1]) size else 0,
            self.viewport_size[1] - if (want[0]) size else 0,
        };
        want = .{
            c.overflow_x == .visible and past(far[0], room[0]) > 0,
            c.overflow_y == .visible and past(far[1], room[1]) > 0,
        };
    }
    if (want[0] == self.viewport.bars[0] and want[1] == self.viewport.bars[1]) return false;
    self.viewport.bars = want;
    return true;
}

/// Whether a point is on the viewport's scrollbars, which cover the page.
pub fn onViewportBar(self: *const Frame, x: f32, y: f32) bool {
    const size = self.viewport_scrollbar.size;
    if (x >= self.viewport_size[0] or y >= self.viewport_size[1] or self.popups.covers(x, y)) return false;
    return (self.viewport.bars[1] and x >= self.viewport_size[0] - size) or (self.viewport.bars[0] and y >= self.viewport_size[1] - size);
}

/// The viewport's bounds, for its bars.
pub fn viewportBounds(self: *const Frame) scene.Bounds {
    return .{ .x = 0, .y = 0, .w = self.viewport_size[0], .h = self.viewport_size[1] };
}

/// Where `scrollIntoView` puts a box along each axis, as CSS's `scrollIntoView` and Blink's
/// focus do: `center_if_needed` leaves a box that shows, brings a partly hidden one to the
/// nearest edge and centers a hidden one; `nearest` moves it the least.
pub const Align = enum { start, center, end, nearest, center_if_needed };

/// Scrolls the containers around hit `i`, innermost first, then the page, until its border
/// box shows as `how` says; smoothly with `kind`, else at once. Whether anything moved. An
/// overlay does not scroll with what it is in, so neither goes for it.
pub fn scrollIntoView(self: *Frame, i: u32, how: Align, kind: ?Scroll.Kind, now_ms: i64) bool {
    return scrollToShow(self, i, self.hits.items[i].bounds, how, kind, now_ms);
}

/// As `scrollIntoView`, for a part of the box, in the coordinates its bounds are in.
pub fn scrollToShow(self: *Frame, i: u32, part: scene.Bounds, how: Align, kind: ?Scroll.Kind, now_ms: i64) bool {
    var r = part;
    var moved = false;
    if (self.hits.items[i].el.overlay != null) return false;
    var j = self.hits.items[i].parent;
    while (j != no_parent) : (j = self.hits.items[j].parent) {
        const h = self.hits.items[j];
        if (isScroller(h.el.computed)) {
            const border = paint_box.borderWidths(h.el.computed);
            const s = scrollOf(self, h.el);
            moved = reveal(s, &r, .{ h.bounds.x + border.left, h.bounds.y + border.top }, how, kind, now_ms) or moved;
        }
        if (h.el.overlay != null) return moved;
    }
    return reveal(&self.viewport, &r, .{ 0, 0 }, how, kind, now_ms) or moved;
}

/// Scrolls `s`, whose client box starts at `at`, to show `r`, and moves `r` with its content.
pub fn reveal(s: *Scroll, r: *scene.Bounds, at: [2]f32, how: Align, kind: ?Scroll.Kind, now_ms: i64) bool {
    var dest = s.offset;
    for ([_]u1{ 0, 1 }) |axis| {
        if (s.max[axis] <= 0) continue;
        const lo = if (axis == 0) r.x else r.y;
        const len = if (axis == 0) r.w else r.h;
        const start = at[axis];
        const end = start + s.client[axis];
        const to_start = lo - start;
        const to_end = lo + len - end;
        const to_center = lo + len / 2 - (start + end) / 2;
        const nearest: f32 = if (to_start < 0 and to_end < 0)
            (if (len > s.client[axis]) to_end else to_start)
        else if (to_start > 0 and to_end > 0)
            (if (len > s.client[axis]) to_start else to_end)
        else
            0;
        const d: f32 = switch (how) {
            .start => to_start,
            .end => to_end,
            .center => to_center,
            .nearest => nearest,
            .center_if_needed => if (to_start >= 0 and to_end <= 0)
                0
            else if (lo + len <= start or lo >= end)
                to_center
            else
                nearest,
        };
        dest[axis] = std.math.clamp(s.offset[axis] + d, 0, s.max[axis]);
        const shift = dest[axis] - s.offset[axis];
        if (axis == 0) r.x -= shift else r.y -= shift;
    }
    if (dest[0] == s.offset[0] and dest[1] == s.offset[1]) return false;
    if (kind) |k| s.animateTo(dest, k, now_ms) else s.to(dest[0], dest[1]);
    return true;
}

/// The scroll state of a scroll container laid out this frame.
pub fn scrollOf(self: *Frame, el: *const Element) *Scroll {
    if (el.scroll) |s| return s;
    return &self.scrolls.getPtr(el.gid).?.scroll;
}

pub fn isScroller(c: *const style.Computed) bool {
    return c.display != .none and (c.overflow_x.scrolls() or c.overflow_y.scrolls());
}

/// Which bars each container needs for the layout just made; whether any changed.
pub fn updateBars(self: *Frame) Error!bool {
    var changed = false;
    for (self.scrollers.items) |sc| {
        const el = sc.el;
        const s = scrollOf(self, el);
        const c = sc.computed;
        const r = self.tree.rect(el.node);
        const content = try contentOf(self, el);
        const client: [2]f32 = .{
            @max(0, r.w - c.border.left - c.border.right - c.gutter[0]),
            @max(0, r.h - c.border.top - c.border.bottom - c.gutter[1]),
        };
        var want: [2]bool = undefined;
        for (0..2) |i| {
            const o = if (i == 0) c.overflow_x else c.overflow_y;
            want[i] = o == .scroll or (o == .auto and past(content[i], client[i]) > 0);
        }
        if (want[0] != s.bars[0] or want[1] != s.bars[1]) {
            s.bars = want;
            setGutter(c, s);
            self.tree.markDirty(el.node);
            changed = true;
        }
    }
    return changed;
}

/// The vertical bar takes room on the right, the horizontal one at the bottom.
pub fn setGutter(c: *style.Computed, s: *const Scroll) void {
    const size: f32 = if (c.scrollbar.overlay) 0 else c.scrollbar.size;
    c.gutter = .{ if (s.bars[1]) size else 0, if (s.bars[0]) size else 0 };
}
