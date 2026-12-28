//! Paints the laid-out tree into the scene in CSS paint order (stacking contexts, layers,
//! clips, opacity groups, scrollbars) and records where each box can be hit.

const std = @import("std");
const stableSort = @import("core").stableSort;
const scene = @import("scene");
const text = @import("text");
const style = @import("style");
const Element = @import("Element.zig");
const paint_box = @import("paint.zig");
const Scroll = @import("Scroll.zig");
const Frame = @import("Frame.zig");
const Scene = scene.Scene;
const in_motion = @import("in_motion.zig");
const scrolling = @import("scrolling.zig");
const Popups = @import("Popups.zig");
const styling = @import("styling.zig");
const svg_outlines = @import("svg_outlines.zig");
const text_boxes = @import("text_boxes.zig");
const rich_text = @import("rich_text.zig");
const TextInput = @import("TextInput.zig");
const image_boxes = @import("image_boxes.zig");
const Canvas = @import("Canvas.zig");

const isScroller = scrolling.isScroller;
const motionShows = in_motion.motionShows;
const onViewportBar = scrolling.onViewportBar;
const scrollOf = scrolling.scrollOf;
const svgTextIn = svg_outlines.svgTextIn;
const viewportBounds = scrolling.viewportBounds;
const Env = Frame.Env;
const Error = Frame.Error;
const no_parent = Frame.no_parent;

/// Where a box paints: the transform, clip and containing-block widths its ancestors set up.
pub const Place = struct {
    transform: scene.Transform = .identity,
    clip: ?scene.Bounds = null,
    /// The innermost clip with a shape: see `Frame.HitShape`.
    shape: u32 = Frame.no_shape,
    parent: u32 = no_parent,
    cb_width: f32 = 0,
    abs_cb_width: f32 = 0,
    fixed_cb_width: f32 = 0,
};

/// Paints the tree laid out by `layoutTree`.
pub fn paint(self: *Frame, root: *Element, env: *const Env, sc: *Scene, atlas: scene.Atlas) Error!void {
    self.hits.clearRetainingCapacity();
    self.adopted.clearRetainingCapacity();
    self.overlays.clearRetainingCapacity();
    self.overlay_hits.clearRetainingCapacity();
    self.popups.len = 0;
    self.regions.clearRetainingCapacity();
    self.carets.clearRetainingCapacity();
    self.region_lines.points.clearRetainingCapacity();
    self.region_lines.contours.clearRetainingCapacity();
    svg_outlines.trimSvgText(self);
    const top: Place = .{ .cb_width = env.viewport[0], .abs_cb_width = env.viewport[0], .fixed_cb_width = env.viewport[0] };
    try paintUnderSpill(root, env, sc);
    try paintElement(self, root, env, sc, atlas, top, true);
    // The top layer: overlays over everything, in tree order, those inside one after it.
    var i: usize = 0;
    while (i < self.overlays.items.len) : (i += 1) {
        const o, const parent = self.overlays.items[i];
        const index: u32 = @intCast(self.hits.items.len);
        var at = top;
        // Its parent's entry, which keys, focus and actions go on to (see `pointerParent`).
        if (parent.hit < index and self.hits.items[parent.hit].el == parent) at.parent = parent.hit;
        if (try Popups.open(self, o, at.parent, env, sc)) |p| {
            try p.scene.pushTransform(env.gpa, .translate(-p.bounds.x, -p.bounds.y));
            try paintElement(self, o, env, &p.scene, atlas, at, true);
            p.scene.popTransform();
            try p.scene.finish(env.gpa);
        } else try paintElement(self, o, env, sc, atlas, at, true);
        // Only the overlay's own entry: a hidden overlay may still paint visible children.
        if (self.hits.items.len > index and self.hits.items[index].el == o) try self.overlay_hits.append(self.gpa, index);
    }
    for (self.adopted.items) |a| {
        const p = a[1].hit;
        self.hits.items[a[0]].parent = if (p < self.hits.items.len and p != a[0]) p else Frame.no_parent;
    }
    try paintBars(&self.viewport, self.viewport_scrollbar, sc, atlas, env.gpa, viewportBounds(self), .{}, env.scale, env.now_ms);
    if (env.ghost) |g| try paintGhost(self, root, g, env, sc, atlas);
    // Motion out of sight waits: time moves it all the same once it shows again.
    if (!self.animating and motionShows(self, env.viewport, env.now_ms)) self.animating = true;
}

/// Fills the window past the root's edges, which shows where it scrolls to what spills from the
/// root, with the root's colors, as browsers do.
fn paintUnderSpill(root: *const Element, env: *const Env, sc: *Scene) Error!void {
    const b = root.bounds;
    const right = @max(0, b.x + b.w);
    const bottom = @max(0, b.y + b.h);
    const past = [_]scene.Bounds{
        .{ .x = 0, .y = bottom, .w = env.viewport[0], .h = env.viewport[1] - bottom },
        .{ .x = right, .y = 0, .w = env.viewport[0] - right, .h = bottom },
    };
    var i = root.computed.background.len;
    while (i > 0) {
        i -= 1;
        const color = switch (root.computed.background[i]) {
            .solid => |color| color,
            else => continue,
        };
        for (past) |p| if (p.w > 0 and p.h > 0) try sc.addQuad(env.gpa, paint_box.snap(p, env.scale), .{ .background = color });
    }
}

const ghost_opacity = 0.75;

/// Paints a copy of the dragged box where the pointer has taken it, as it looks when it is not
/// dragged. It is not there to the pointer.
fn paintGhost(self: *Frame, root: *Element, g: Frame.Ghost, env: *const Env, sc: *Scene, atlas: scene.Atlas) Error!void {
    const el, const parent = boxOf(root, null, g.gid) orelse return;
    if (!el.drag_ghost) return;
    const dragged = el.computed;
    defer el.computed = dragged;
    if (self.cached_styles.get(el)) |slot| {
        var states = slot.states;
        states.dragging = false;
        el.computed = (try styling.computeShared(self, el, parent, states, env, if (parent == null) 16 else self.root_font_size, slot.parent_inh_hash, 0)).computed;
    }
    const overlays = self.overlays.items.len;
    self.ghosting = true;
    defer self.ghosting = false;
    defer self.overlays.shrinkRetainingCapacity(overlays);
    const t = g.transform.mul(.translate(g.from[0] - el.bounds.x, g.from[1] - el.bounds.y));
    try sc.pushTransform(env.gpa, t);
    defer sc.popTransform();
    try sc.pushLayer(env.gpa, subtreeBounds(el, env.scale), ghost_opacity);
    const width = if (parent) |p| p.bounds.w else env.viewport[0];
    try paintElement(self, el, env, sc, atlas, .{ .transform = t, .cb_width = width, .abs_cb_width = width, .fixed_cb_width = width }, true);
    try sc.popLayer(env.gpa);
}

fn boxOf(el: *Element, parent: ?*const Element, gid: u64) ?struct { *Element, ?*const Element } {
    if (el.computed.display == .none) return null;
    if (el.gid == gid) return .{ el, parent };
    var it = el.iterator();
    while (it.next()) |child| if (boxOf(child, el, gid)) |found| return found;
    return null;
}

/// Where a flex box's text goes in its content box, and how wide it is: as in CSS, the text is
/// one anonymous flex item, its own size unless stretched across, which `justify-content` and
/// `align-items` place. Other boxes' text fills the content box.
fn anonymousItem(c: *const style.Computed, box: [2]f32, size: [2]f32) struct { at: [2]f32, width: f32 } {
    if (c.display != .flex and c.display != .inline_flex) return .{ .at = .{ 0, 0 }, .width = box[0] };
    const row = c.flex_direction == .row or c.flex_direction == .row_reverse;
    const reverse = c.flex_direction == .row_reverse or c.flex_direction == .column_reverse;
    const main: usize = if (row) 0 else 1;
    const cross = 1 - main;
    var justify: f32 = switch (c.justify_content) {
        .center, .space_around, .space_evenly => 0.5,
        .end => 1,
        else => 0,
    };
    if (reverse and justify != 0.5) justify = 1 - justify;
    const alignment: f32 = switch (c.align_items) {
        .center => 0.5,
        .end => 1,
        else => 0,
    };
    const stretched = c.align_items == .stretch or c.align_items == .auto;
    var item = size;
    if (stretched) item[cross] = box[cross];
    var at: [2]f32 = undefined;
    at[main] = (box[main] - item[main]) * justify;
    at[cross] = (box[cross] - item[cross]) * alignment;
    return .{ .at = at, .width = item[0] };
}

/// The part of a text box's lines a selection covers, snapped to device pixels, behind its
/// glyphs.
fn paintSelection(env: *const Env, sc: *Scene, lines: *const text.Layout, r: @import("selecting.zig").Range, origin: [2]f32, width: f32, alignment: style.TextAlign, color: @import("core").Color) Error!void {
    const len: u32 = @intCast(lines.text.items.len);
    var rects: std.ArrayList(scene.Bounds) = .empty;
    try lines.selectionRectsAligned(@min(r.start, len), @min(r.end, len), r.continues, width, alignment, &rects, env.arena);
    for (rects.items) |b| {
        const at: scene.Bounds = .{ .x = origin[0] + b.x, .y = origin[1] + b.y, .w = b.w, .h = b.h };
        try sc.addQuad(env.gpa, paint_box.snap(at, env.scale), .{ .background = color });
    }
}

/// A box its stacking context paints out of tree order: positioned, or a context itself.
pub const Layered = struct {
    el: *Element,
    parent: *const Element,
    level: i32,
    context: bool,
    /// The clips within the context of the boxes it is placed in, outermost first, in the
    /// context's space.
    clips: []const Clip,
    cb_width: f32,
    abs_cb_width: f32,
    fixed_cb_width: f32,
};

pub const Clip = struct { bounds: scene.Bounds, radii: scene.Corners };

/// What clips a box's children by how they are placed. A box that clips does not cut an
/// absolute box placed against one further out, as in CSS.
pub const Clips = struct { flow: []const Clip = &.{}, abs: []const Clip = &.{}, fixed: []const Clip = &.{} };

/// Where a box paints: snapped to device pixels unless a transform moves it.
pub fn paintBounds(el: *const Element, scale: f32) scene.Bounds {
    return if (el.computed.transform.isIdentity()) paint_box.snap(el.bounds, scale) else el.bounds;
}

/// What a box clips its content to: its padding box beside the scrollbars.
pub fn clipOf(c: *const style.Computed, b: scene.Bounds) ?Clip {
    if (c.overflow_x == .visible and c.overflow_y == .visible) return null;
    var border = paint_box.borderWidths(c);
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
pub fn isContext(el: *const Element, in_flex_or_grid: bool) bool {
    const c = el.computed;
    return (c.position != .static and c.z != null) or c.position == .fixed or c.position == .sticky or
        (in_flex_or_grid and c.z != null) or c.opacity < 1 or !c.transform.isIdentity() or c.backdrop_blur > 0 or c.clip_path != .none;
}

pub fn stacksItems(c: *const style.Computed) bool {
    return c.display == .flex or c.display == .inline_flex or c.display == .grid or c.display == .inline_grid;
}

pub fn contentWidth(el: *const Element, cb_width: f32) f32 {
    const c = el.computed;
    return @max(0, el.bounds.w - c.border.left - c.border.right - c.gutter[0] - c.padding.left.of(cb_width) - c.padding.right.of(cb_width));
}

pub fn paddingBoxWidth(el: *const Element) f32 {
    const c = el.computed;
    return @max(0, el.bounds.w - c.border.left - c.border.right - c.gutter[0]);
}

/// The boxes a context paints by stack level, in tree order: those in its subtree that are
/// not inside a nested context.
pub fn collectLayers(
    list: *std.ArrayList(Layered),
    arena: std.mem.Allocator,
    el: *Element,
    clips: Clips,
    cb_width: f32,
    abs_cb_width: f32,
    fixed_cb_width: f32,
    is_root: bool,
    scale: f32,
) Error!void {
    var flow = clips.flow;
    if (clipOf(el.computed, paintBounds(el, scale))) |cl| {
        const more = try arena.alloc(Clip, flow.len + 1);
        @memcpy(more[0..flow.len], flow);
        more[flow.len] = cl;
        flow = more;
    }
    const c = el.computed;
    const is_fixed_cb = !c.transform.isIdentity() or c.backdrop_blur > 0;
    const inner: Clips = .{
        .flow = flow,
        .abs = if (c.position != .static or is_fixed_cb or is_root) flow else clips.abs,
        .fixed = if (is_fixed_cb) flow else clips.fixed,
    };
    const el_inner = contentWidth(el, cb_width);
    const el_pad = paddingBoxWidth(el);
    const next_abs = if (c.position != .static or is_fixed_cb or is_root) el_pad else abs_cb_width;
    const next_fixed = if (is_fixed_cb) el_pad else fixed_cb_width;
    const stacks = stacksItems(c);
    var it = el.iterator();
    while (it.next()) |child| {
        if (child.computed.display == .none or child.overlay != null) continue;
        const context = isContext(child, stacks);
        const level = stackLevel(child, stacks, context);
        const child_cb, const child_clips = switch (child.computed.position) {
            .fixed => .{ next_fixed, inner.fixed },
            .absolute => .{ next_abs, inner.abs },
            else => .{ el_inner, inner.flow },
        };
        if (level != 0) try list.append(arena, .{
            .el = child,
            .parent = el,
            .level = level,
            .context = context,
            .clips = child_clips,
            .cb_width = child_cb,
            .abs_cb_width = next_abs,
            .fixed_cb_width = next_fixed,
        });
        const around: Clips = .{ .flow = child_clips, .abs = inner.abs, .fixed = inner.fixed };
        if (!context) try collectLayers(list, arena, child, around, child_cb, next_abs, next_fixed, false, scale);
    }
}

/// Narrows where boxes at `at` can be hit to a clip in its space.
fn clipHits(self: *Frame, at: *Place, cl: Clip) Error!void {
    const window = at.transform.mapBounds(cl.bounds);
    at.clip = if (at.clip) |outer| intersect(outer, window) else window;
    const r = cl.radii;
    const square = r.top_left <= 0 and r.top_right <= 0 and r.bottom_right <= 0 and r.bottom_left <= 0;
    if (square and at.transform.b == 0 and at.transform.c == 0) return;
    const inverse = at.transform.invert() orelse return;
    try addShape(self, at, .{ .inverse = inverse, .kind = .{ .box = .{ .bounds = cl.bounds, .radii = r } }, .parent = at.shape });
}

/// Narrows where boxes at `at` can be hit to the clip path `cp` of the box at `b`; `box` is
/// what `pushClipPath` gave for it.
fn shapeHits(self: *Frame, at: *Place, inverse: scene.Transform, cp: style.Computed.ClipPath, b: scene.Bounds, box: scene.Bounds) Error!void {
    var shape: Frame.HitShape = .{ .inverse = inverse, .kind = undefined, .parent = at.shape };
    switch (cp) {
        .none => return,
        .inset => |i| shape.kind = .{ .box = .{ .bounds = box, .radii = paint_box.insetRadii(i, box) } },
        .circle, .ellipse => shape.kind = .{ .ellipse = .{ .center = .{ box.x + box.w / 2, box.y + box.h / 2 }, .r = .{ box.w / 2, box.h / 2 } } },
        .polygon => |pts| {
            const first: u32 = @intCast(self.shape_points.items.len);
            for (pts) |q| try self.shape_points.append(self.gpa, .{ b.x + q[0].of(b.w), b.y + q[1].of(b.h) });
            shape.kind = .{ .polygon = .{ first, @intCast(pts.len) } };
        },
    }
    try addShape(self, at, shape);
}

fn addShape(self: *Frame, at: *Place, shape: Frame.HitShape) Error!void {
    try self.shapes.append(self.gpa, shape);
    at.shape = @intCast(self.shapes.items.len - 1);
}

/// Paints a layered box inside the clips its ancestors set, with the context's transform.
pub fn paintLayered(self: *Frame, l: Layered, env: *const Env, sc: *Scene, atlas: scene.Atlas, base: Place) Error!void {
    var at = base;
    at.cb_width = l.cb_width;
    at.abs_cb_width = l.abs_cb_width;
    at.fixed_cb_width = l.fixed_cb_width;
    for (l.clips) |cl| {
        try sc.pushClip(env.gpa, cl.bounds, cl.radii);
        try clipHits(self, &at, cl);
    }
    defer for (l.clips) |_| sc.popClip();
    const index: u32 = @intCast(self.hits.items.len);
    try paintElement(self, l.el, env, sc, atlas, at, l.context);
    if (self.hits.items.len > index) try self.adopted.append(self.gpa, .{ index, l.parent });
}

/// What the window is at a point of its last frame: the region of the innermost box with one,
/// unless an interactive box comes first.
pub fn windowRegion(self: *const Frame, x: f32, y: f32) Element.WindowRegion {
    var i = hitTest(self, x, y) orelse return .none;
    while (i != no_parent) : (i = pointerParent(self, i)) {
        const el = self.hits.items[i].el;
        if (el.window_region != .none) return el.window_region;
        const h = el.eventsOf();
        const interactive = h.on_click != null or h.on_double_click != null or h.on_mouse_down != null or h.on_mouse_up != null or h.drag != null or h.on_pan != null or h.on_long_press != null or el.focusKey() != .none;
        if (interactive) return .none;
    }
    return .none;
}

/// The box a pointer event at hit entry `i` bubbles to next. An overlay is where it stops:
/// it sits apart from its parent on screen, so a press in a menu is not a press on its
/// button. Keys, focus and actions go on to its parent.
pub fn pointerParent(self: *const Frame, i: u32) u32 {
    const h = self.hits.items[i];
    return if (h.el.overlay != null) no_parent else h.parent;
}

/// The index of the topmost box under the point that takes pointer events.
pub fn hitTest(self: *const Frame, x: f32, y: f32) ?u32 {
    if (onViewportBar(self, x, y)) return null;
    var i = self.hits.items.len;
    while (i > 0) {
        i -= 1;
        const h = self.hits.items[i];
        if (!h.el.leaving and h.el.computed.pointer_events and self.onHit(h, x, y)) return @intCast(i);
    }
    return null;
}

pub fn localTransformOf(el: *const Element) scene.Transform {
    return transformAt(el.computed.transform, el.bounds, el.computed.transform_origin);
}

/// Transform `t` of a box at `b`, about `origin` in it.
pub fn transformAt(t: style.Computed.Transform, b: scene.Bounds, origin: [2]style.Length) scene.Transform {
    return (scene.Transform.translate(t.x.of(b.w), t.y.of(b.h))
        .mul(.scale(t.sx, t.sy))
        .mul(.rotate(std.math.degreesToRadians(t.deg))))
        .around(b.x + origin[0].of(b.w), b.y + origin[1].of(b.h));
}

pub fn unionBounds(a: scene.Bounds, b: scene.Bounds) scene.Bounds {
    if (a.isEmpty()) return b;
    if (b.isEmpty()) return a;
    const x0 = @min(a.x, b.x);
    const y0 = @min(a.y, b.y);
    const x1 = @max(a.x + a.w, b.x + b.w);
    const y1 = @max(a.y + a.h, b.y + b.h);
    return .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
}

pub fn canFoldOpacity(el: *const Element) bool {
    var it = el.iterator();
    if (it.next() != null) return false;
    const c = el.computed;
    if (c.backdrop_blur > 0 or c.shadows.len > 0 or c.outline_width > 0 or isScroller(c)) return false;
    return switch (el.kind) {
        .div => c.background.len <= 1 and (c.background.len == 0 or c.background[0] != .svg),
        .icon, .image => c.background.len == 0 and c.border.top == 0 and c.border.right == 0 and c.border.bottom == 0 and c.border.left == 0,
        .text => !c.text_decoration.through and c.background.len == 0 and c.border.top == 0 and c.border.right == 0 and c.border.bottom == 0 and c.border.left == 0,
        // Span backgrounds and decorations overlap its glyphs.
        .none, .view, .input, .rich, .canvas, .surface => false,
    };
}

pub fn subtreeBounds(el: *const Element, scale: f32) scene.Bounds {
    const c = el.computed;
    var bounds = paintBounds(el, scale);
    for (c.shadows) |s| {
        if (!s.inset) {
            const sh = bounds.offset(s.x, s.y).outset(s.spread + 1.5 * s.blur);
            bounds = unionBounds(bounds, sh);
        }
    }
    if (c.outline_width > 0) {
        const w = @max(1, @floor(c.outline_width * scale)) / scale;
        bounds = unionBounds(bounds, bounds.outset(c.outline_offset + w));
    }
    const clips_children = c.overflow_x != .visible and c.overflow_y != .visible;
    if (!clips_children) {
        var it = el.iterator();
        while (it.next()) |child| {
            if (child.computed.display == .none or child.overlay != null) continue;
            var cb = subtreeBounds(child, scale);
            if (!child.computed.transform.isIdentity()) {
                cb = localTransformOf(child).mapBounds(cb);
            }
            bounds = unionBounds(bounds, cb);
        }
    }
    return bounds;
}

pub fn paintElement(self: *Frame, el: *Element, env: *const Env, sc: *Scene, atlas: scene.Atlas, at: Place, context: bool) Error!void {
    const c = el.computed;
    // Unpainted until it is: a box skipped keeps no entry of an earlier frame.
    if (!self.ghosting) el.hit = Frame.no_parent;
    if (c.display == .none) return;
    const gpa = env.gpa;
    const transformed = !c.transform.isIdentity();
    const b = paintBounds(el, env.scale);
    var here = at;
    if (transformed) {
        const t = localTransformOf(el);
        const moving = self.animations.movesTransform(el.gid, env.now_ms) or self.transitions.movesTransform(el.gid, env.now_ms);
        try sc.pushTransformMoving(gpa, t, moving);
        here.transform = at.transform.mul(t);
    }
    defer if (transformed) sc.popTransform();
    const inverse = here.transform.invert() orelse return keepOverlays(self, el);
    const shaped = c.clip_path != .none;
    if (shaped) {
        const box = try paint_box.pushClipPath(sc, gpa, env.arena, c.clip_path, b);
        try shapeHits(self, &here, inverse, c.clip_path, b, box);
        const window = here.transform.mapBounds(box);
        here.clip = if (here.clip) |outer| intersect(outer, window) else window;
    }
    defer if (shaped) sc.popClip();
    // Hidden, it is not there to the pointer or focus, and its children hang from its parent.
    const shown = c.visibility == .visible;
    if (shown and !self.ghosting) {
        const index: u32 = @intCast(self.hits.items.len);
        try self.hits.append(self.gpa, .{
            .el = el,
            .parent = at.parent,
            .bounds = b,
            .radii = paint_box.radii(c, b.w, b.h).fit(b.w, b.h),
            .inverse = inverse,
            .clip = here.clip,
            .shape = here.shape,
        });
        el.hit = index;
        here.parent = index;
    }
    const layered = c.opacity < 1;
    if (layered) {
        if (c.opacity <= 0 or canFoldOpacity(el)) {
            try sc.pushOpacity(gpa, c.opacity);
        } else {
            try sc.pushLayer(gpa, subtreeBounds(el, env.scale), c.opacity);
        }
    }

    if (shown and c.backdrop_blur > 0) try sc.addBackdropBlur(gpa, b, paint_box.radii(c, b.w, b.h), c.backdrop_blur);
    if (shown) try paint_box.box(sc, gpa, env.arena, atlas, try svgTextIn(self, c, env), b);

    const has_text = switch (el.kind) {
        .text => el.data.text.len > 0,
        .rich => el.data.rich.spans.len > 0,
        else => false,
    };
    if (shown and has_text) {
        const pl = c.padding.left.of(at.cb_width) + c.border.left;
        const pr = c.padding.right.of(at.cb_width) + c.border.right;
        const pt = c.padding.top.of(at.cb_width) + c.border.top;
        const pb = c.padding.bottom.of(at.cb_width) + c.border.bottom;
        const content_h = @max(0, el.bounds.h - pt - pb);
        const turned = text_boxes.turn(c.writing_mode, el.bounds.x + pl, el.bounds.y + pt, @max(0, el.bounds.w - pl - pr), content_h);
        // Turned, its lines are laid out across a frame of their own at the origin.
        if (turned) |t| try sc.pushTransform(gpa, .{ .a = t.a, .b = t.b, .c = t.c, .d = t.d, .tx = @round(t.tx * env.scale) / env.scale, .ty = @round(t.ty * env.scale) / env.scale });
        defer if (turned != null) sc.popTransform();
        const box_w = if (turned != null) content_h else @max(0, el.bounds.w - pl - pr);
        var origin: [2]f32 = if (turned != null) .{ 0, 0 } else .{ el.bounds.x + pl, el.bounds.y + pt };
        const lines = try text_boxes.linesAt(el, env, box_w);
        el.lines = lines;
        var width = box_w;
        if (turned == null) {
            const item = anonymousItem(c, .{ box_w, content_h }, .{ text_boxes.layoutUnit(lines.width), lines.height });
            origin[0] += item.at[0];
            origin[1] += item.at[1];
            width = item.width;
        }
        const at_text = origin;
        if (turned == null and el.hit < self.hits.items.len and self.hits.items[el.hit].el == el) self.hits.items[el.hit].text_at = .{ origin[0], origin[1], width };
        if (el.kind == .rich) {
            // Where a turned box's lines are, the pointer finds no links.
            el.data.rich.origin = if (turned != null) .{ std.math.inf(f32), 0 } else origin;
            el.data.rich.width = width;
            el.data.rich.alignment = c.text_align;
            try rich_text.paintBackgrounds(el, env, sc, lines, origin);
        }
        if (turned == null) if (env.selection) |h| if (h.of(el)) |r| try paintSelection(env, sc, lines, r, origin, width, c.text_align, c.selection_color orelse TextInput.default_selection);
        var k = c.text_shadows.len;
        while (k > 0) {
            k -= 1;
            const ts = c.text_shadows[k];
            try lines.drawShadow(env.fonts, sc, gpa, atlas, at_text, .{ .offset = .{ ts.x, ts.y }, .blur = ts.blur, .color = ts.color }, width, c.text_align);
        }
        try lines.drawAligned(env.fonts, sc, gpa, atlas, at_text, c.color, width, c.text_align);
        if (el.kind == .rich) try rich_text.paintDecorations(el, env, sc, lines, origin);
        if (c.text_decoration.any() and lines.lines.items.len > 0) {
            const thick = @max(1, @round(c.font_size / 14 * env.scale)) / env.scale;
            const fam = try env.fonts.resolveFamily(c.font, c.font_weight, env.default_family);
            const fnt = env.fonts.get(try env.fonts.fontStyled(fam, c.font_weight, c.font_style));
            const ascent = fnt.ascent * c.font_size / fnt.upem;
            const descent = fnt.descent * c.font_size / fnt.upem;
            for (lines.lines.items) |line| {
                if (line.width <= 0) continue;
                const dx = text.Layout.shift(line, width, c.text_align);
                const lx = @round((origin[0] + dx) * env.scale) / env.scale;
                const lw = @round(line.width * env.scale) / env.scale;
                const base_y = origin[1] + line.baseline;
                if (c.text_decoration.under) {
                    const uy = @round((base_y + @max(1, descent * 0.25)) * env.scale) / env.scale;
                    try sc.addQuad(gpa, .{ .x = lx, .y = uy, .w = lw, .h = thick }, .{ .background = c.color });
                }
                if (c.text_decoration.through) {
                    const my = @round((base_y - ascent * 0.35) * env.scale) / env.scale;
                    try sc.addQuad(gpa, .{ .x = lx, .y = my, .w = lw, .h = thick }, .{ .background = c.color });
                }
                if (c.text_decoration.over) {
                    const oy = @round((base_y - ascent) * env.scale) / env.scale;
                    try sc.addQuad(gpa, .{ .x = lx, .y = oy, .w = lw, .h = thick }, .{ .background = c.color });
                }
            }
        }
    }

    if (shown and el.kind == .input) try TextInput.paint(self, el, env, sc, atlas, at.cb_width, here.transform);

    if (shown and el.kind == .image) try image_boxes.paint(el, b, at.cb_width, env, &self.wake_ms, sc, atlas);

    if (shown and el.kind == .canvas) try Canvas.paint(self, el, b, at.cb_width, env, sc, atlas);

    if (shown and el.kind == .surface) try image_boxes.paintSurface(self, el, b, at.cb_width, env, sc);

    if (shown and el.kind == .icon) {
        const ic = el.data.icon.what;
        const content = paint_box.contentBox(c, b, at.cb_width);
        // An icon the atlas cannot take is left out, as text glyphs are.
        sc.addIconDashed(gpa, atlas, ic, content, c.color, .{ .array = c.stroke_dasharray, .offset = c.stroke_dashoffset }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {},
        };
    }

    // A stacking context paints its layered boxes by level: negative ones under its content,
    // the rest over it.
    const is_root = at.parent == no_parent;
    const is_fixed_cb = !c.transform.isIdentity() or c.backdrop_blur > 0;
    const el_pad = paddingBoxWidth(el);
    here.cb_width = contentWidth(el, at.cb_width);
    here.abs_cb_width = if (c.position != .static or is_fixed_cb or is_root) el_pad else at.abs_cb_width;
    here.fixed_cb_width = if (is_fixed_cb) el_pad else at.fixed_cb_width;
    const base = here;
    var layers: std.ArrayList(Layered) = .empty;
    if (context) {
        try collectLayers(&layers, env.arena, el, .{}, at.cb_width, at.abs_cb_width, at.fixed_cb_width, is_root, env.scale);
        stableSort(Layered, layers.items, struct {
            fn lt(_: void, x: Layered, y: Layered) bool {
                return x.level < y.level;
            }
        }.lt);
    }
    var next: usize = 0;
    while (next < layers.items.len and layers.items[next].level < 0) : (next += 1)
        try paintLayered(self, layers.items[next], env, sc, atlas, base);

    const clip = clipOf(c, b);
    if (clip) |cl| {
        try sc.pushClip(gpa, cl.bounds, cl.radii);
        try clipHits(self, &here, cl);
    }
    const stacks = stacksItems(c);
    var it = el.iterator();
    while (it.next()) |child| {
        if (child.overlay != null) {
            if (child.computed.display != .none) try self.overlays.append(self.gpa, .{ child, el });
            continue;
        }
        if (stackLevel(child, stacks, isContext(child, stacks)) == 0) try paintElement(self, child, env, sc, atlas, here, false);
    }
    if (clip != null) sc.popClip();
    for (layers.items[next..]) |l| try paintLayered(self, l, env, sc, atlas, base);
    if (shown and isScroller(c)) try paintBars(scrollOf(self, el), c.scrollbar, sc, atlas, gpa, b, paint_box.borderWidths(c), env.scale, env.now_ms);
    if (shown) try paint_box.outline(sc, gpa, c, b, env.scale);
    if (layered) try sc.popLayer(gpa);
}

/// Scaled to nothing, a box shows none of what is in it but overlays, which are outside its
/// transform.
fn keepOverlays(self: *Frame, el: *const Element) Error!void {
    var it = el.iterator();
    while (it.next()) |child| {
        if (!self.ghosting) child.hit = Frame.no_parent;
        if (child.computed.display == .none) continue;
        if (child.overlay != null) try self.overlays.append(self.gpa, .{ child, el }) else try keepOverlays(self, child);
    }
}

/// A container's scrollbars: the track, then the thumb inset from its part and rounded, and
/// arrow buttons where the style has them.
pub fn paintBars(s: *const Scroll, bars: style.Computed.Scrollbar, sc: *Scene, atlas: scene.Atlas, gpa: std.mem.Allocator, b: scene.Bounds, border: scene.Edges, scale: f32, now_ms: i64) Error!void {
    const alpha = s.shown(bars, now_ms);
    if (alpha <= 0) return;
    var sb = bars;
    if (alpha < 1) {
        sb.track.a *= alpha;
        sb.thumb.a *= alpha;
        sb.arrow.a *= alpha;
        if (sb.thumb_pressed) |*t| t.a *= alpha;
        if (sb.arrow_pressed) |*t| t.a *= alpha;
    }
    for ([_]u1{ 1, 0 }) |axis| {
        const bar = s.bar(axis, b, border, sb) orelse continue;
        if (sb.track.a > 0) try sc.addQuad(gpa, bar.track, .{ .background = sb.track });
        const held: ?Scroll.Part = if (s.pressed) |p| (if (p.axis == axis) p.part else null) else null;
        if (sb.buttons > 0) for (bar.buttons, 0..) |button, end| {
            const pressed = held == @as(Scroll.Part, if (end == 1) .forward else .back);
            try paintArrow(atlas, sc, gpa, button, axis, end == 1, if (pressed) sb.arrow_pressed orelse sb.arrow else sb.arrow, pressed, scale);
        };
        const thumb = if (held == .thumb) sb.thumb_pressed orelse sb.thumb else sb.thumb;
        if (thumb.a <= 0) continue;
        const k = sb.thumb_inset;
        // With buttons the thumb meets them; without, it is inset all round.
        const along: f32 = if (sb.buttons > 0) 0 else k;
        const t: scene.Bounds = if (axis == 1)
            .{ .x = bar.thumb.x + k, .y = bar.thumb.y + along, .w = @max(0, bar.thumb.w - 2 * k), .h = @max(0, bar.thumb.h - 2 * along) }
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

pub fn arrowMaskKey(side: u32, reach: u32, axis: u1, end: bool) u64 {
    var h = std.hash.Wyhash.init(0xa440_0001);
    h.update(std.mem.asBytes(&[_]u32{ side, reach, axis, @intFromBool(end) }));
    return h.final();
}

/// An arrow button's triangle as Chromium draws it (`NativeThemeFluent::GetArrowRect` and
/// `NativeThemeBase::PathForArrow`), cached as a single mono sprite in the atlas.
pub fn paintArrow(atlas: scene.Atlas, sc: *Scene, gpa: std.mem.Allocator, button: scene.Bounds, axis: u1, end: bool, color: @FieldType(style.Computed.Scrollbar, "arrow"), pressed: bool, scale: f32) Error!void {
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
    // Along the bar: where the base and the point are, relative to (x, y).
    const reach = @floor(@round(side) / 2) + 1;
    const rel_base: f32, const rel_point: f32 = if (axis == 1) blk: {
        const b = side - @floor(reach / 2) + 1;
        const p = b - reach;
        const mid = side / 2;
        break :blk if (end) .{ 2 * mid - b, 2 * mid - p } else .{ b, p };
    } else blk: {
        const b = @floor(reach / 2);
        const p = b + reach;
        const mid = side / 2;
        break :blk if (end) .{ b, p } else .{ 2 * mid - b, 2 * mid - p };
    };
    const rel_lo = @min(rel_base, rel_point);
    const rel_hi = @max(rel_base, rel_point);
    const along_start = @floor(rel_lo);
    const along_end = @ceil(rel_hi);
    if (along_end <= along_start or side <= 0) return;
    const side_i: u32 = @intFromFloat(side);
    const reach_i: u32 = @intFromFloat(reach);
    const along_i: u32 = @intFromFloat(along_end - along_start);
    const w_px: u32 = if (axis == 1) side_i else along_i;
    const h_px: u32 = if (axis == 1) along_i else side_i;
    const key: scene.Atlas.Key = .{ .kind = .mono, .id = arrowMaskKey(side_i, reach_i, axis, end) };
    const tile = atlas.get(key) orelse blk: {
        const len = @as(usize, w_px) * @as(usize, h_px);
        var stack_buf: [64 * 64]u8 = undefined;
        const heap_buf = if (len > stack_buf.len) try gpa.alloc(u8, len) else null;
        defer if (heap_buf) |hb| gpa.free(hb);
        const pixels = heap_buf orelse stack_buf[0..len];
        @memset(pixels, 0);
        var row = along_start;
        while (row < rel_hi) : (row += 1) {
            const c = row + 0.5;
            if (c < rel_lo or c > rel_hi) continue;
            // The triangle's width at this row, from the full side at the base to none at the point.
            const half = side / 2 * (1 - @abs(c - rel_base) / reach);
            const first = @max(0, @ceil(side / 2 - half - 0.5));
            const last = @min(side - 1, @floor(side / 2 + half - 0.5));
            if (last < first) continue;
            const ri: usize = @intFromFloat(row - along_start);
            const ci0: usize = @intFromFloat(first);
            const ci1: usize = @intFromFloat(last);
            var ci = ci0;
            while (ci <= ci1) : (ci += 1) {
                if (axis == 1) {
                    pixels[ri * w_px + ci] = 255;
                } else {
                    pixels[ci * w_px + ri] = 255;
                }
            }
        }
        break :blk atlas.insert(key, .{ .width = w_px, .height = h_px, .pixels = pixels, .origin = .{ 0, 0 } }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return,
        };
    };
    const x0_px = if (axis == 1) x else x + along_start;
    const y0_px = if (axis == 1) y + along_start else y;
    try sc.addMonoSprite(gpa, .{
        .x = x0_px / scale,
        .y = y0_px / scale,
        .w = @as(f32, @floatFromInt(w_px)) / scale,
        .h = @as(f32, @floatFromInt(h_px)) / scale,
    }, tile, color);
}

pub fn intersect(a: scene.Bounds, b: scene.Bounds) scene.Bounds {
    const x0 = @max(a.x, b.x);
    const y0 = @max(a.y, b.y);
    return .{ .x = x0, .y = y0, .w = @max(0, @min(a.x + a.w, b.x + b.w) - x0), .h = @max(0, @min(a.y + a.h, b.y + b.h) - y0) };
}

/// Whether (x, y) is inside the rounded rectangle, as Chromium hit-tests `border-radius`.
pub fn roundedContains(b: scene.Bounds, r: scene.Corners, x: f32, y: f32) bool {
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
pub fn stackLevel(el: *const Element, in_flex_or_grid: bool, context: bool) i32 {
    const c = el.computed;
    if (c.position != .static or (in_flex_or_grid and c.z != null)) return @as(i32, c.z orelse 0) * 2 + 1;
    return if (context) 1 else 0;
}
