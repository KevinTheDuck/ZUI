//! One frame of an element tree: styles computed down the tree, a layout tree built from them
//! and laid out (text measured through the text cache), bounds made absolute, then painted
//! into the scene in CSS paint order, recording where each box can be hit. The hit records
//! point into the tree, so the frame arena lives until the next `layoutTree`.

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const text = @import("text");
const style = @import("style");
const layout = @import("layout");
const Element = @import("Element.zig");
const paint_box = @import("paint.zig");
const Scroll = @import("Scroll.zig");
const Scene = scene.Scene;

const Frame = @This();

gpa: std.mem.Allocator,
tree: layout.Tree,
/// The painted boxes, in paint order: the last one containing a point is on top.
hits: std.ArrayList(Hit) = .empty,
next_order: u32 = 0,
/// Scroll positions of the containers without a handle of their own, by global id; dropped
/// when a layout no longer has the container.
scrolls: std.AutoHashMapUnmanaged(u64, Kept) = .empty,
/// This frame's scroll containers, in tree order.
scrollers: std.ArrayList(*Element) = .empty,
layouts: u32 = 0,
/// A smooth scroll is under way: draw another frame.
animating: bool = false,
/// Device pixels per logical pixel at the last layout.
scale: f32 = 1,
/// The document's scroll: the viewport scrolls when the root is larger than the window, as a
/// page does past `html` and `body`, with Chromium's own scrollbars.
viewport: Scroll = .{},
/// The window's size at the last layout, the viewport's bounds.
viewport_size: [2]f32 = .{ 0, 0 },
/// Hit entries painted out of tree order, whose parent entry is known once the frame is done.
adopted: std.ArrayList(struct { u32, *const Element }) = .empty,

const Kept = struct { scroll: Scroll = .{}, seen: u32 = 0 };

pub const Hit = struct {
    el: *const Element,
    /// The nearest painted ancestor's index, or `no_parent`.
    parent: u32,
    /// The border box (snapped as painted) and its corner radii, before transforms.
    bounds: scene.Bounds,
    radii: scene.Corners,
    /// From window coordinates to the box's.
    inverse: scene.Transform,
    /// Ancestors' overflow clips, in window coordinates.
    clip: ?scene.Bounds,

    /// The point, in window coordinates, in the box's own coordinates.
    pub fn local(self: Hit, x: f32, y: f32) [2]f32 {
        return self.inverse.apply(x, y);
    }

    pub fn contains(self: Hit, x: f32, y: f32) bool {
        if (self.clip) |cl| if (x < cl.x or y < cl.y or x >= cl.x + cl.w or y >= cl.y + cl.h) return false;
        const p = self.local(x, y);
        return roundedContains(self.bounds, self.radii, p[0], p[1]);
    }
};

pub const no_parent = std.math.maxInt(u32);

pub const Error = error{ OutOfMemory, FontLoad, UnknownFamily, MeasureFailed };

pub const Env = struct {
    /// Owns text layouts in `texts`.
    gpa: std.mem.Allocator,
    /// The frame arena.
    arena: std.mem.Allocator,
    theme: *const style.Theme,
    fonts: *text.Fonts,
    texts: *text.Cache,
    /// For elements none of whose `font` families is registered.
    default_family: text.Fonts.FamilyId,
    /// The window's logical size.
    viewport: [2]f32,
    /// Device pixels per logical pixel.
    scale: f32 = 1,
    /// The frame's time, which smooth scrolls move to.
    now_ms: i64 = 0,
    states: ?States = null,
    views: ?Views = null,
};

/// Resolves view elements to their views' roots, rendering the views that changed; null for
/// a view that no longer exists.
pub const Views = struct {
    ctx: *anyopaque,
    f: *const fn (ctx: *anyopaque, id: u64) Error!?*Element,
};

/// The interaction states (hover, active, focus) of an element, by its global id and focus.
pub const States = struct {
    ctx: *anyopaque,
    f: *const fn (ctx: *anyopaque, el: *const Element) style.Style.States,
};

pub fn init(gpa: std.mem.Allocator) Frame {
    return .{ .gpa = gpa, .tree = .init(gpa) };
}

pub fn deinit(self: *Frame) void {
    self.hits.deinit(self.gpa);
    self.scrolls.deinit(self.gpa);
    self.scrollers.deinit(self.gpa);
    self.adopted.deinit(self.gpa);
    self.tree.deinit();
}

/// Styles and lays out the tree under `root`, which fills the viewport.
pub fn layoutTree(self: *Frame, root: *Element, env: *const Env) Error!void {
    self.hits.clearRetainingCapacity();
    self.scrollers.clearRetainingCapacity();
    self.next_order = 0;
    self.animating = false;
    self.scale = env.scale;
    self.layouts +%= 1;
    self.tree.reset();
    _ = try self.styleTree(root, null, 0, env);
    self.viewport_size = env.viewport;
    try self.tree.compute(root.node, self.viewportClient());
    // Room was kept for the bars that showed last frame; when the content now needs others,
    // lay out again with those, as Chromium does when a scrollbar appears.
    var passes: u8 = 0;
    while (passes < 3) : (passes += 1) {
        const inner = self.updateBars();
        const outer = self.updateViewport(root);
        if (!inner and !outer) break;
        try self.tree.compute(root.node, self.viewportClient());
    }
    {
        const v = &self.viewport;
        const r = self.tree.rect(root.node);
        v.client = self.viewportClient();
        v.max = .{ @max(0, r.w - v.client[0]), @max(0, r.h - v.client[1]) };
        if (!v.bars[0]) v.max[0] = 0;
        if (!v.bars[1]) v.max[1] = 0;
        v.clamp();
        if (v.step(env.now_ms)) self.animating = true;
        v.clamp();
    }
    for (self.scrollers.items) |el| {
        const s = self.scrollOf(el);
        const r = self.tree.rect(el.node);
        const c = &el.computed;
        s.client = .{
            @max(0, r.w - c.border.left - c.border.right - c.gutter[0]),
            @max(0, r.h - c.border.top - c.border.bottom - c.gutter[1]),
        };
        const content = self.tree.contentSize(el.node);
        s.max = .{
            if (c.overflow_x.scrolls()) @max(0, content[0] - s.client[0]) else 0,
            if (c.overflow_y.scrolls()) @max(0, content[1] - s.client[1]) else 0,
        };
        s.clamp();
        if (s.step(env.now_ms)) self.animating = true;
        s.clamp();
    }
    var it = self.scrolls.iterator();
    while (it.next()) |e| if (e.value_ptr.seen != self.layouts) {
        self.scrolls.removeByPtr(e.key_ptr);
        it = self.scrolls.iterator();
    };
    const o = self.viewport.offset;
    const off: [2]f32 = .{ @round(o[0] * env.scale) / env.scale, @round(o[1] * env.scale) / env.scale };
    self.place(root, .{ -off[0], -off[1] }, off, env.scale);
}

/// The viewport's content area: the window beside its scrollbars.
fn viewportClient(self: *const Frame) [2]f32 {
    const size = viewport_scrollbar.size;
    return .{
        @max(0, self.viewport_size[0] - if (self.viewport.bars[1]) size else 0),
        @max(0, self.viewport_size[1] - if (self.viewport.bars[0]) size else 0),
    };
}

pub const viewport_scrollbar: style.Computed.Scrollbar = style.Computed.Scrollbar.chromium;

/// Which bars the viewport needs for the layout just made; whether that changed. An axis
/// the root clips does not scroll, as the root's overflow passes to the viewport.
fn updateViewport(self: *Frame, root: *const Element) bool {
    const r = self.tree.rect(root.node);
    const c = &root.computed;
    const size = viewport_scrollbar.size;
    var want: [2]bool = .{ false, false };
    // Each bar narrows the room for the other.
    for (0..2) |_| {
        const room: [2]f32 = .{
            self.viewport_size[0] - if (want[1]) size else 0,
            self.viewport_size[1] - if (want[0]) size else 0,
        };
        want = .{
            c.overflow_x == .visible and r.w > room[0] + 0.5,
            c.overflow_y == .visible and r.h > room[1] + 0.5,
        };
    }
    if (want[0] == self.viewport.bars[0] and want[1] == self.viewport.bars[1]) return false;
    self.viewport.bars = want;
    return true;
}

/// Whether a point is on the viewport's scrollbars, which cover the page.
pub fn onViewportBar(self: *const Frame, x: f32, y: f32) bool {
    const client = self.viewportClient();
    return (self.viewport.bars[1] and x >= client[0]) or (self.viewport.bars[0] and y >= client[1]);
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
/// box shows as `how` says; smoothly with `kind`, else at once. Whether anything moved.
pub fn scrollIntoView(self: *Frame, i: u32, how: Align, kind: ?Scroll.Kind, now_ms: i64) bool {
    var r = self.hits.items[i].bounds;
    var moved = false;
    var j = self.hits.items[i].parent;
    while (j != no_parent) : (j = self.hits.items[j].parent) {
        const h = self.hits.items[j];
        if (!isScroller(&h.el.computed)) continue;
        const border = paint_box.borderWidths(&h.el.computed, self.scale);
        const s = self.scrollOf(h.el);
        moved = reveal(s, &r, .{ h.bounds.x + border.left, h.bounds.y + border.top }, how, kind, now_ms) or moved;
    }
    return reveal(&self.viewport, &r, .{ 0, 0 }, how, kind, now_ms) or moved;
}

/// Scrolls `s`, whose client box starts at `at`, to show `r`, and moves `r` with its content.
fn reveal(s: *Scroll, r: *scene.Bounds, at: [2]f32, how: Align, kind: ?Scroll.Kind, now_ms: i64) bool {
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
fn updateBars(self: *Frame) bool {
    var changed = false;
    for (self.scrollers.items) |el| {
        const s = self.scrollOf(el);
        const c = &el.computed;
        const r = self.tree.rect(el.node);
        const content = self.tree.contentSize(el.node);
        const client: [2]f32 = .{
            r.w - c.border.left - c.border.right - c.gutter[0],
            r.h - c.border.top - c.border.bottom - c.gutter[1],
        };
        var want: [2]bool = undefined;
        for (0..2) |i| {
            const o = if (i == 0) c.overflow_x else c.overflow_y;
            // Half a pixel of slack, as layout rounds.
            want[i] = o == .scroll or (o == .auto and content[i] > client[i] + 0.5);
        }
        if (want[0] != s.bars[0] or want[1] != s.bars[1]) {
            s.bars = want;
            setGutter(el, s);
            changed = true;
        }
    }
    return changed;
}

/// The vertical bar takes room on the right, the horizontal one at the bottom.
fn setGutter(el: *Element, s: *const Scroll) void {
    const size = el.computed.scrollbar.size;
    el.computed.gutter = .{ if (s.bars[1]) size else 0, if (s.bars[0]) size else 0 };
}

fn mix(a: u64, b: u64) u64 {
    var h = std.hash.Wyhash.init(a);
    h.update(std.mem.asBytes(&b));
    return h.final();
}

fn styleTree(self: *Frame, el: *Element, parent: ?*const Element, index: u32, env: *const Env) Error!layout.NodeId {
    // Positional ids are tagged apart from keys, so a key never equals an index.
    el.gid = mix(if (parent) |p| p.gid else 0, if (el.key != .none) @backingInt(el.key) else @as(u64, index) << 1);
    el.order = self.next_order;
    self.next_order += 1;
    var states: style.Style.States = .{ .selected = el.selected, .disabled = el.disabled };
    if (env.states) |s| {
        const got = s.f(s.ctx, el);
        states.hover = got.hover;
        states.active = got.active;
        states.focus_visible = got.focus_visible;
    }
    const cascaded = style.Style.cascade(el.class, el.style, states, env.viewport);
    el.computed = try style.Computed.compute(&cascaded, if (parent) |p| &p.computed else null, .{
        .theme = env.theme,
        .arena = env.arena,
        .viewport = env.viewport,
    });
    if (el.kind == .icon) {
        if (el.computed.width.auto) el.computed.width = .{ .px = el.icon_size };
        if (el.computed.height.auto) el.computed.height = .{ .px = el.icon_size };
    }
    if (isScroller(&el.computed)) {
        if (el.scroll == null) {
            const e = try self.scrolls.getOrPut(self.gpa, el.gid);
            if (!e.found_existing) e.value_ptr.* = .{};
            e.value_ptr.seen = self.layouts;
        }
        setGutter(el, self.scrollOf(el));
        try self.scrollers.append(self.gpa, el);
    }
    el.lines = null;
    var measure: ?layout.Measure = null;
    if (el.kind == .text) {
        const m = try env.arena.create(TextMeasure);
        m.* = .{ .el = el, .env = env };
        measure = .{ .ctx = m, .f = TextMeasure.measure, .baseline = TextMeasure.baseline };
    }
    el.node = try self.tree.add(&el.computed, measure);
    var raw = el.first;
    while (raw) |c| : (raw = c.next) if (c.kind == .view) {
        c.resolved = if (env.views) |v| try v.f(v.ctx, c.view) else null;
    };
    var n: usize = 0;
    var it = el.iterator();
    while (it.next()) |_| n += 1;
    const ids = try env.arena.alloc(layout.NodeId, n);
    it = el.iterator();
    var i: u32 = 0;
    while (it.next()) |c| : (i += 1) ids[i] = try self.styleTree(c, el, i, env);
    try self.tree.setChildren(el.node, ids);
    return el.node;
}

/// Makes bounds absolute. A scroll container moves its content by its offset, snapped to
/// device pixels; `scrolled` is the sum of the containers' offsets so far, which a fixed box
/// takes back.
fn place(self: *Frame, el: *Element, origin: [2]f32, scrolled: [2]f32, scale: f32) void {
    const r = self.tree.rect(el.node);
    el.bounds = .{ .x = origin[0] + r.x, .y = origin[1] + r.y, .w = r.w, .h = r.h };
    if (el.computed.position == .fixed) {
        el.bounds.x += scrolled[0];
        el.bounds.y += scrolled[1];
    }
    var off: [2]f32 = .{ 0, 0 };
    if (isScroller(&el.computed)) {
        const o = self.scrollOf(el).offset;
        off = .{ @round(o[0] * scale) / scale, @round(o[1] * scale) / scale };
    }
    var it = el.iterator();
    while (it.next()) |c| self.place(c, .{ el.bounds.x - off[0], el.bounds.y - off[1] }, .{ scrolled[0] + off[0], scrolled[1] + off[1] }, scale);
}

const TextMeasure = struct {
    el: *Element,
    env: *const Env,

    fn measure(ctx: *anyopaque, known: [2]?f32, avail: [2]layout.Avail) layout.Tree.Error![2]f32 {
        const m: *TextMeasure = @ptrCast(@alignCast(ctx));
        const width: ?f32 = known[0] orelse switch (avail[0]) {
            .definite => |d| d,
            .min_content => 0,
            .max_content => null,
        };
        const lines = textLayout(m.el, m.env, width) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.MeasureFailed,
        };
        return .{ known[0] orelse layoutUnit(lines.width), known[1] orelse lines.height };
    }

    fn baseline(ctx: *anyopaque, width: f32) layout.Tree.Error!?f32 {
        const m: *TextMeasure = @ptrCast(@alignCast(ctx));
        const lines = textLayout(m.el, m.env, width) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.MeasureFailed,
        };
        return if (lines.lines.items.len > 0) lines.lines.items[0].baseline else null;
    }
};

/// Blink sizes text in LayoutUnits of 1/64 px, rounding widths up.
fn layoutUnit(v: f32) f32 {
    return @ceil(v * 64) / 64;
}

fn textLayout(el: *const Element, env: *const Env, width: ?f32) Error!*const text.Layout {
    const c = &el.computed;
    const fam = for (c.font) |name| {
        if (env.fonts.family(name)) |f| break f;
    } else env.default_family;
    const s: text.Layout.Style = .{
        .font = try env.fonts.font(fam, c.weight),
        .size = c.font_size,
        .line_height = c.line_height,
        .letter_spacing = c.letter_spacing,
        .white_space = c.white_space,
    };
    return env.texts.get(env.gpa, env.fonts, el.text, s, .{
        .width = width,
        .max_lines = c.line_clamp,
        .ellipsis = c.text_overflow == .ellipsis,
        .scale = env.scale,
    });
}

/// Where a box paints: the transform and clip its ancestors set up.
const Place = struct {
    transform: scene.Transform = .identity,
    clip: ?scene.Bounds = null,
    parent: u32 = no_parent,
};

/// Paints the tree laid out by `layoutTree`.
pub fn paint(self: *Frame, root: *Element, env: *const Env, sc: *Scene, atlas: scene.Atlas) Error!void {
    self.hits.clearRetainingCapacity();
    self.adopted.clearRetainingCapacity();
    try self.paintElement(root, env, sc, atlas, .{}, true);
    for (self.adopted.items) |a| self.hits.items[a[0]].parent = a[1].hit;
    try paintBars(&self.viewport, viewport_scrollbar, sc, env.gpa, self.viewportBounds(), .{}, env.scale);
}

/// A box its stacking context paints out of tree order: positioned, or a context itself.
const Layered = struct {
    el: *Element,
    parent: *const Element,
    level: i32,
    context: bool,
    /// The clips of its ancestors within the context, outermost first, in the context's space.
    clips: []const Clip,
};

const Clip = struct { bounds: scene.Bounds, radii: scene.Corners };

/// Where a box paints: snapped to device pixels unless a transform moves it.
fn paintBounds(el: *const Element, scale: f32) scene.Bounds {
    return if (el.computed.transform.isIdentity()) paint_box.snap(el.bounds, scale) else el.bounds;
}

/// What a box clips its content to: its padding box beside the scrollbars.
fn clipOf(c: *const style.Computed, b: scene.Bounds, scale: f32) ?Clip {
    if (c.overflow_x == .visible and c.overflow_y == .visible) return null;
    var border = paint_box.borderWidths(c, scale);
    const radii = paint_box.radii(c, b.w, b.h).fit(b.w, b.h).inner(border);
    border.right += c.gutter[0];
    border.bottom += c.gutter[1];
    return .{
        .bounds = .{ .x = b.x + border.left, .y = b.y + border.top, .w = @max(0, b.w - border.left - border.right), .h = @max(0, b.h - border.top - border.bottom) },
        .radii = radii,
    };
}

/// Whether a box starts a stacking context: what it paints stays between its own background
/// and what paints after it.
fn isContext(el: *const Element, in_flex_or_grid: bool) bool {
    const c = &el.computed;
    return (c.position != .static and c.z != null) or c.position == .fixed or c.position == .sticky or
        (in_flex_or_grid and c.z != null) or c.opacity < 1 or !c.transform.isIdentity() or c.backdrop_blur > 0;
}

fn stacksItems(c: *const style.Computed) bool {
    return c.display == .flex or c.display == .inline_flex or c.display == .grid or c.display == .inline_grid;
}

/// The boxes a context paints by stack level, in tree order: those in its subtree that are
/// not inside a nested context.
fn collectLayers(list: *std.ArrayList(Layered), arena: std.mem.Allocator, el: *Element, clips: []const Clip, scale: f32) Error!void {
    var inner = clips;
    if (clipOf(&el.computed, paintBounds(el, scale), scale)) |cl| {
        const more = try arena.alloc(Clip, clips.len + 1);
        @memcpy(more[0..clips.len], clips);
        more[clips.len] = cl;
        inner = more;
    }
    const stacks = stacksItems(&el.computed);
    var it = el.iterator();
    while (it.next()) |child| {
        if (child.computed.display == .none) continue;
        const context = isContext(child, stacks);
        const level = stackLevel(child, stacks, context);
        if (level != 0) try list.append(arena, .{ .el = child, .parent = el, .level = level, .context = context, .clips = inner });
        if (!context) try collectLayers(list, arena, child, inner, scale);
    }
}

/// Paints a layered box inside the clips its ancestors set, with the context's transform.
fn paintLayered(self: *Frame, l: Layered, env: *const Env, sc: *Scene, atlas: scene.Atlas, base: Place) Error!void {
    var at = base;
    for (l.clips) |cl| {
        try sc.pushClip(env.gpa, cl.bounds, cl.radii);
        const window = base.transform.mapBounds(cl.bounds);
        at.clip = if (at.clip) |outer| intersect(outer, window) else window;
    }
    defer for (l.clips) |_| sc.popClip();
    const index: u32 = @intCast(self.hits.items.len);
    try self.paintElement(l.el, env, sc, atlas, at, l.context);
    if (self.hits.items.len > index) try self.adopted.append(self.gpa, .{ index, l.parent });
}

/// What the window is at a point of its last frame: the region of the innermost box with one,
/// unless an interactive box comes first.
pub fn windowRegion(self: *const Frame, x: f32, y: f32) Element.WindowRegion {
    var i = self.hitTest(x, y) orelse return .none;
    while (i != no_parent) : (i = self.hits.items[i].parent) {
        const el = self.hits.items[i].el;
        if (el.window_region != .none) return el.window_region;
        const interactive = el.on_click != null or el.on_mouse_down != null or el.on_mouse_up != null or el.focus != .none;
        if (interactive) return .none;
    }
    return .none;
}

/// The index of the topmost box under the point that takes pointer events.
pub fn hitTest(self: *const Frame, x: f32, y: f32) ?u32 {
    if (self.onViewportBar(x, y)) return null;
    var i = self.hits.items.len;
    while (i > 0) {
        i -= 1;
        const h = self.hits.items[i];
        if (h.el.computed.pointer_events and h.contains(x, y)) return @intCast(i);
    }
    return null;
}

fn paintElement(self: *Frame, el: *Element, env: *const Env, sc: *Scene, atlas: scene.Atlas, at: Place, context: bool) Error!void {
    const c = &el.computed;
    if (c.display == .none) return;
    const gpa = env.gpa;
    const transformed = !c.transform.isIdentity();
    const b = paintBounds(el, env.scale);
    var here = at;
    if (transformed) {
        const t = (scene.Transform.translate(c.transform.x.of(el.bounds.w), c.transform.y.of(el.bounds.h))
            .mul(.scale(c.transform.sx, c.transform.sy))
            .mul(.rotate(std.math.degreesToRadians(c.transform.deg))))
            .around(el.bounds.x + el.bounds.w / 2, el.bounds.y + el.bounds.h / 2);
        try sc.pushTransform(gpa, t);
        here.transform = at.transform.mul(t);
    }
    defer if (transformed) sc.popTransform();
    const index: u32 = @intCast(self.hits.items.len);
    try self.hits.append(self.gpa, .{
        .el = el,
        .parent = at.parent,
        .bounds = b,
        .radii = paint_box.radii(c, b.w, b.h).fit(b.w, b.h),
        .inverse = here.transform.invert() orelse return,
        .clip = at.clip,
    });
    el.hit = index;
    here.parent = index;
    const layered = c.opacity < 1;
    if (layered) try sc.pushLayer(gpa, .{ .x = 0, .y = 0, .w = env.viewport[0], .h = env.viewport[1] }, c.opacity);

    if (c.backdrop_blur > 0) try sc.addBackdropBlur(gpa, b, paint_box.radii(c, b.w, b.h), c.backdrop_blur);
    try paint_box.box(sc, gpa, env.arena, atlas, c, b, env.scale);

    if (el.kind == .text and el.text.len > 0) {
        const pl = c.padding.left.of(0) + c.border.left;
        const pr = c.padding.right.of(0) + c.border.right;
        const pt = c.padding.top.of(0) + c.border.top;
        const width = @max(0, el.bounds.w - pl - pr);
        const lines = try textLayout(el, env, width);
        el.lines = lines;
        const @"align": f32 = switch (c.text_align) {
            .center => 0.5,
            .right, .end => 1,
            else => 0,
        };
        try lines.drawAligned(env.fonts, sc, gpa, atlas, .{ el.bounds.x + pl, el.bounds.y + pt }, c.color, width, @"align");
    }

    if (el.kind == .icon) if (el.icon) |ic| {
        const border = paint_box.borderWidths(c, env.scale);
        const pl = c.padding.left.of(b.w) + border.left;
        const pt = c.padding.top.of(b.w) + border.top;
        const content: scene.Bounds = .{
            .x = b.x + pl,
            .y = b.y + pt,
            .w = b.w - pl - c.padding.right.of(b.w) - border.right,
            .h = b.h - pt - c.padding.bottom.of(b.w) - border.bottom,
        };
        // An icon the atlas cannot take is left out, as text glyphs are.
        sc.addIcon(gpa, atlas, ic, content, c.color) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {},
        };
    };

    // A stacking context paints its layered boxes by level: negative ones under its content,
    // the rest over it.
    const base = here;
    var layers: std.ArrayList(Layered) = .empty;
    if (context) {
        try collectLayers(&layers, env.arena, el, &.{}, env.scale);
        std.sort.insertion(Layered, layers.items, {}, struct {
            fn lt(_: void, x: Layered, y: Layered) bool {
                return x.level < y.level;
            }
        }.lt);
    }
    var next: usize = 0;
    while (next < layers.items.len and layers.items[next].level < 0) : (next += 1)
        try self.paintLayered(layers.items[next], env, sc, atlas, base);

    const clip = clipOf(c, b, env.scale);
    if (clip) |cl| {
        try sc.pushClip(gpa, cl.bounds, cl.radii);
        const window = here.transform.mapBounds(cl.bounds);
        here.clip = if (at.clip) |outer| intersect(outer, window) else window;
    }
    const stacks = stacksItems(c);
    var it = el.iterator();
    while (it.next()) |child| {
        if (stackLevel(child, stacks, isContext(child, stacks)) == 0) try self.paintElement(child, env, sc, atlas, here, false);
    }
    if (clip != null) sc.popClip();
    for (layers.items[next..]) |l| try self.paintLayered(l, env, sc, atlas, base);
    if (isScroller(c)) try paintBars(self.scrollOf(el), c.scrollbar, sc, gpa, b, paint_box.borderWidths(c, env.scale), env.scale);
    try paint_box.outline(sc, gpa, c, b, env.scale);
    if (layered) try sc.popLayer(gpa);
}

/// A container's scrollbars: the track, then the thumb inset from its part and rounded.
/// A container's scrollbars: the track, then the thumb inset from its part and rounded, and
/// arrow buttons where the style has them.
fn paintBars(s: *const Scroll, sb: style.Computed.Scrollbar, sc: *Scene, gpa: std.mem.Allocator, b: scene.Bounds, border: scene.Edges, scale: f32) !void {
    for ([_]u1{ 1, 0 }) |axis| {
        const bar = s.bar(axis, b, border, sb) orelse continue;
        if (sb.track.a > 0) try sc.addQuad(gpa, bar.track, .{ .background = sb.track });
        const held: ?Scroll.Part = if (s.pressed) |p| (if (p.axis == axis) p.part else null) else null;
        if (sb.buttons > 0) for (bar.buttons, 0..) |button, end| {
            const pressed = held == @as(Scroll.Part, if (end == 1) .forward else .back);
            try paintArrow(sc, gpa, button, axis, end == 1, if (pressed) sb.arrow_pressed orelse sb.arrow else sb.arrow, pressed, scale);
        };
        const thumb = if (held == .thumb) sb.thumb_pressed orelse sb.thumb else sb.thumb;
        if (thumb.a <= 0) continue;
        const k = sb.thumb_inset;
        // With buttons the thumb meets them; without, it is inset all round.
        const along: f32 = if (sb.buttons > 0) 0 else k;
        const t: scene.Bounds = if (axis == 1)
            .{ .x = bar.thumb.x + k, .y = bar.thumb.y + along, .w = bar.thumb.w - 2 * k, .h = bar.thumb.h - 2 * along }
        else
            .{ .x = bar.thumb.x + along, .y = bar.thumb.y + k, .w = bar.thumb.w - 2 * along, .h = bar.thumb.h - 2 * k };
        if (t.w <= 0 or t.h <= 0) continue;
        const r = @max(0, sb.thumb_radius - k);
        try sc.addQuad(gpa, t, .{ .background = thumb, .corner_radii = (scene.Corners{ .top_left = r, .top_right = r, .bottom_right = r, .bottom_left = r }).fit(t.w, t.h) });
    }
    // Where both bars meet, the corner takes the track's color.
    if (sb.buttons > 0 and s.bars[0] and s.bars[1] and sb.track.a > 0) {
        try sc.addQuad(gpa, .{ .x = b.x + b.w - border.right - sb.size, .y = b.y + b.h - border.bottom - sb.size, .w = sb.size, .h = sb.size }, .{ .background = sb.track });
    }
}

/// An arrow button's triangle as Chromium draws it (`NativeThemeFluent::GetArrowRect` and
/// `NativeThemeBase::PathForArrow`), in device pixels: a square 9 px across at 1x, kept the
/// parity of the bar so it lands on whole pixels, moved a pixel away from the thumb, and a
/// triangle in it filled where pixel centers fall inside, unsmoothed. Pressed, it is 7 px.
fn paintArrow(sc: *Scene, gpa: std.mem.Allocator, button: scene.Bounds, axis: u1, end: bool, color: @FieldType(style.Computed.Scrollbar, "arrow"), pressed: bool, scale: f32) !void {
    if (color.a <= 0) return;
    const bx = @round(button.x * scale);
    const by = @round(button.y * scale);
    const bw = @round(button.w * scale);
    const bh = @round(button.h * scale);
    const short = @min(bw, bh);
    const long = @max(bw, bh);
    const k = long / 18;
    var side = @ceil(@as(f32, if (pressed) 7 else 9) * k);
    side += @mod(short - side, 2);
    var x = @floor(bx + (bw - side) / 2);
    var y = @floor(by + (bh - side) / 2);
    const nudge = @round(k) * @as(f32, if (end) 1 else -1);
    if (axis == 1) y += nudge else x += nudge;
    // Along the bar: where the base and the point are.
    const reach = @floor(@round(side) / 2) + 1;
    const base: f32, const point: f32 = if (axis == 1) blk: {
        // Pointing up; down flips about the square's middle.
        const b = y + side - @floor(reach / 2) + 1;
        const p = b - reach;
        const mid = y + side / 2;
        break :blk if (end) .{ 2 * mid - b, 2 * mid - p } else .{ b, p };
    } else blk: {
        // Pointing right; left flips.
        const b = x + @floor(reach / 2);
        const p = b + reach;
        const mid = x + side / 2;
        break :blk if (end) .{ b, p } else .{ 2 * mid - b, 2 * mid - p };
    };
    const across0 = if (axis == 1) x else y;
    const lo = @min(base, point);
    const hi = @max(base, point);
    var row = @floor(lo);
    while (row < hi) : (row += 1) {
        const c = row + 0.5;
        if (c < lo or c > hi) continue;
        // The triangle's width at this row, from the full side at the base to none at the point.
        const half = side / 2 * (1 - @abs(c - base) / reach);
        const first = @ceil(across0 + side / 2 - half - 0.5);
        const last = @floor(across0 + side / 2 + half - 0.5);
        if (last < first) continue;
        const q: scene.Bounds = if (axis == 1)
            .{ .x = first / scale, .y = row / scale, .w = (last + 1 - first) / scale, .h = 1 / scale }
        else
            .{ .x = row / scale, .y = first / scale, .w = 1 / scale, .h = (last + 1 - first) / scale };
        try sc.addQuad(gpa, q, .{ .background = color });
    }
}

fn intersect(a: scene.Bounds, b: scene.Bounds) scene.Bounds {
    const x0 = @max(a.x, b.x);
    const y0 = @max(a.y, b.y);
    return .{ .x = x0, .y = y0, .w = @max(0, @min(a.x + a.w, b.x + b.w) - x0), .h = @max(0, @min(a.y + a.h, b.y + b.h) - y0) };
}

/// Whether (x, y) is inside the rounded rectangle, as Chromium hit-tests `border-radius`.
fn roundedContains(b: scene.Bounds, r: scene.Corners, x: f32, y: f32) bool {
    if (x < b.x or y < b.y or x >= b.x + b.w or y >= b.y + b.h) return false;
    const corners = [4]struct { f32, f32, f32 }{
        .{ r.top_left, b.x + r.top_left, b.y + r.top_left },
        .{ r.top_right, b.x + b.w - r.top_right, b.y + r.top_right },
        .{ r.bottom_right, b.x + b.w - r.bottom_right, b.y + b.h - r.bottom_right },
        .{ r.bottom_left, b.x + r.bottom_left, b.y + b.h - r.bottom_left },
    };
    for (corners, 0..) |k, i| {
        const rad, const cx, const cy = k;
        if (rad <= 0) continue;
        const outside_x = if (i == 0 or i == 3) x < cx else x > cx;
        const outside_y = if (i < 2) y < cy else y > cy;
        if (outside_x and outside_y and (x - cx) * (x - cx) + (y - cy) * (y - cy) > rad * rad) return false;
    }
    return true;
}

/// CSS paint order in a stacking context: negative z-index, then boxes in flow, then
/// positioned boxes and contexts by z-index, each in tree order. Zero is in flow.
fn stackLevel(el: *const Element, in_flex_or_grid: bool, context: bool) i32 {
    const c = &el.computed;
    if (c.position != .static or (in_flex_or_grid and c.z != null)) return @as(i32, c.z orelse 0) * 2 + 1;
    return if (context) 1 else 0;
}

const testing = std.testing;

test "a tree is styled, laid out and painted" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var fonts = try text.Fonts.init(gpa);
    defer fonts.deinit();
    const outfit = try fonts.addFamily("Outfit", @import("bundled_fonts").outfit);
    var texts: text.Cache = .{};
    defer texts.deinit(gpa);
    const theme: style.Theme = .{};
    const env: Env = .{
        .gpa = gpa,
        .arena = arena.allocator(),
        .theme = &theme,
        .fonts = &fonts,
        .texts = &texts,
        .default_family = outfit,
        .viewport = .{ 400, 300 },
    };
    const ui = @import("ui.zig");
    var b: ui.Build = .{ .arena = arena.allocator() };
    const row: style.Style = .{ .display = .flex, .gap = .px(8), .padding = .all(.px(10)), .align_items = .center };
    const chip: style.Style = .{ .padding = .xy(.px(10), .px(4)), .background = &.{.color(.hex("#1b1b1b"))}, .radius = .all(.px(999)), .border = .all(1, .hex("#333333")) };
    const root = ui.div(&b, .{ .style = .{ .font = .{ .stack = &.{"Outfit"} }, .font_size = .px(14), .color = .hex("#f2f2f2") } })
        .child(ui.div(&b, .{ .style = row })
        .child(ui.text(&b, .{ .class = &.{chip} }, "Intro"))
        .child(ui.text(&b, .{ .class = &.{chip}, .key = .of("b") }, "Pointers and references"))
        .child(ui.icon(&b, .{}, &check, 16))
        .child(ui.icon(&b, .{ .style = .{ .width = .px(20) } }, &check, 16)));
    try testing.expect(!b.failed);

    var frame: Frame = .init(gpa);
    defer frame.deinit();
    try frame.layoutTree(root, &env);
    const r = root.first.?;
    const a = r.first.?;
    const second = a.next.?;
    try testing.expectEqual(@as(f32, 10), a.bounds.x);
    try testing.expectEqual(a.bounds.x + a.bounds.w + 8, second.bounds.x);
    // A chip is its text plus padding and border, and the row centers them.
    try testing.expect(a.bounds.w > 20 + 2 and second.bounds.w > a.bounds.w);
    try testing.expectEqual(a.bounds.y, second.bounds.y);
    try testing.expect(a.gid != second.gid and a.gid != r.gid);
    // Icons take their size unless styled.
    const icon = second.next.?;
    try testing.expectEqual(@as(f32, 16), icon.bounds.w);
    try testing.expectEqual(@as(f32, 16), icon.bounds.h);
    try testing.expectEqual(@as(f32, 20), icon.next.?.bounds.w);
}

const check: scene.Icon = .{ .parts = &.{.{ .d = "M5 12.5l4.5 4.5L19 7.5", .stroke = 1.7 }} };

test "positioned boxes stack in their context, not among siblings" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var fonts = try text.Fonts.init(gpa);
    defer fonts.deinit();
    var texts: text.Cache = .{};
    defer texts.deinit(gpa);
    const theme: style.Theme = .{};
    const env: Env = .{
        .gpa = gpa,
        .arena = arena.allocator(),
        .theme = &theme,
        .fonts = &fonts,
        .texts = &texts,
        .default_family = undefined,
        .viewport = .{ 400, 300 },
    };
    const ui = @import("ui.zig");
    var b: ui.Build = .{ .arena = arena.allocator() };
    const cover: style.Style = .{ .position = .absolute, .z = 10, .inset = .{ .left = .zero, .top = .zero }, .width = .px(100), .height = .px(100) };
    // The drawer is in a relative box without a z-index, which starts no context, so its
    // z-index 72 is above the cover's 10. Under an opacity, which starts a context at level
    // zero, the same z-index stays below.
    const drawer = ui.div(&b, .{ .style = .{ .position = .fixed, .z = 72, .inset = .{ .left = .zero, .top = .zero }, .width = .px(50), .height = .px(100) } });
    const bar = ui.div(&b, .{ .style = .{ .position = .relative, .z = 6, .height = .px(100) } });
    const faded_drawer = ui.div(&b, .{ .style = .{ .position = .absolute, .z = 72, .inset = .{ .left = .px(60), .top = .zero }, .width = .px(30), .height = .px(50) } });
    const root = ui.div(&b, .{})
        .child(ui.div(&b, .{ .style = .{ .position = .relative, .height = .px(0) } }).child(drawer))
        .child(bar)
        .child(ui.div(&b, .{ .style = .{ .position = .relative, .opacity = 0.5, .inset = .{ .top = .px(-100) } } }).child(ui.div(&b, .{ .style = .{ .position = .relative, .height = .px(100) } }).child(faded_drawer)))
        .child(ui.div(&b, .{ .style = cover }));
    try testing.expect(!b.failed);
    var frame: Frame = .init(gpa);
    defer frame.deinit();
    try frame.layoutTree(root, &env);
    var sc: Scene = .{};
    defer sc.deinit(gpa);
    try frame.paint(root, &env, &sc, undefined);
    const at = frame.hitTest(20, 80).?;
    try testing.expectEqual(drawer, frame.hits.items[at].el);
    // Painted out of tree order, it still bubbles to its parent.
    try testing.expectEqual(root.first.?, frame.hits.items[frame.hits.items[at].parent].el);
    try testing.expectEqual(root.last.?, frame.hits.items[frame.hitTest(70, 20).?].el);
    try testing.expectEqual(bar, frame.hits.items[frame.hitTest(200, 80).?].el);
    try testing.expect(faded_drawer.hit < frame.hitTest(70, 20).?);
}
