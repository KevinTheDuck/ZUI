//! Transitions, animations and leaving boxes in the frame: what each box shows at a time,
//! the boxes in motion, and frames where only they are styled again.

const scene = @import("scene");
const style = @import("style");
const Element = @import("Element.zig");
const Transitions = @import("Transitions.zig");
const Presence = @import("Presence.zig");
const Frame = @import("Frame.zig");
const paint_tree = @import("paint_tree.zig");
const scrolling = @import("scrolling.zig");

const intersect = paint_tree.intersect;
const isScroller = scrolling.isScroller;
const localTransformOf = paint_tree.localTransformOf;
const runLayoutPasses = scrolling.runLayoutPasses;
const scrollOf = scrolling.scrollOf;
const setGutter = scrolling.setGutter;
const touchScrollers = scrolling.touchScrollers;
const transformAt = paint_tree.transformAt;
const unionBounds = paint_tree.unionBounds;
const syncChildren = @import("styling.zig").syncChildren;
const Env = Frame.Env;
const Error = Frame.Error;

pub fn beginMotion(self: *Frame) void {
    self.transitions.begin();
    self.animations.begin();
}

pub fn pruneMotion(self: *Frame) void {
    self.transitions.prune(self.visit_gen);
    self.animations.prune(self.visit_gen);
}

pub const Held = struct {
    /// The style the animations ended over: the same one holds the same values.
    base: *const style.Computed,
    shown: *style.Computed,
};

pub const MotionSite = struct {
    /// Its place among its siblings, for per-index delays.
    index: u32,
    root_font_size: f32,
    /// The inherited hash its children were styled against.
    inh: u64,
    /// It showed `display: none`: when the next frame shows it, its children were never
    /// styled. (The style it showed is gone with the frame that made it.)
    hidden: bool,
};

/// What box `gid` shows: its target style with its running transitions, then its
/// animations, laid over it.
pub fn motion(self: *Frame, el: *const Element, gid: u64, target: *style.Computed, index: u32, env: *const Env, rfs: f32) Error!Transitions.Shown {
    const before = self.transitions.running + self.animations.running;
    const t = try self.transitions.show(self.gpa, env.arena, gid, target, index, env.theme, env.now_ms, self.visit_gen, env.reduced_motion);
    const cx: style.Computed.Context = .{ .theme = env.theme, .arena = env.arena, .viewport = env.viewport, .root_font_size = rfs, .scale = env.scale };
    const a = try self.animations.show(self.gpa, gid, t.computed, index, cx, env.now_ms, self.visit_gen, env.reduced_motion);
    if (self.transitions.running + self.animations.running > before) {
        try self.moving.ensureUnusedCapacity(self.gpa, 1);
        try self.moving_sites.ensureUnusedCapacity(self.gpa, 1);
        self.moving.appendAssumeCapacity(el);
        self.moving_sites.appendAssumeCapacity(.{ .index = index, .root_font_size = rfs, .inh = a.computed.inheritedHash(), .hidden = a.computed.display == .none });
        if (t.relayout or a.relayout) self.moving_layout = true;
    } else if (a.computed != target) {
        return .{ .computed = try holdShown(self, gid, target, a.computed), .relayout = t.relayout or a.relayout };
    }
    return .{ .computed = a.computed, .relayout = t.relayout or a.relayout };
}

/// `shown`, which ended animations hold over `base`, moved out of the frame's memory.
pub fn holdShown(self: *Frame, gid: u64, base: *const style.Computed, shown: *const style.Computed) Error!*style.Computed {
    if (self.held.getPtr(gid)) |h| if (h.base == base) return h.shown;
    const alloc = self.style_arena.allocator();
    const c = try alloc.create(style.Computed);
    c.* = try style.deep_copy.copy(alloc, shown.*);
    self.style_allocs += 1;
    try self.held.put(self.gpa, gid, .{ .base = base, .shown = c });
    return c;
}

/// Styles only the boxes that were moving, when nothing else changed: motion cannot start
/// without a change of state or of a view. False, before the frame shows any of it, when a
/// box's motion changed what its children inherit, which only a pass over them can follow.
pub fn moveOnly(self: *Frame, root: *Element, env: *const Env) Error!bool {
    beginMotion(self);
    var layout_dirty = false;
    for (self.was_moving.items, self.was_moving_sites.items) |el_const, site| {
        // Boxes of the retained tree, which is the view arenas' and mutable.
        const el: *Element = @constCast(el_const);
        const slot = self.cached_styles.getPtr(el) orelse return undoMoveOnly(self);
        // Styled already this frame, with an ancestor whose inherited values moved.
        if (slot.synced == self.visit_gen) continue;
        const shown = try motion(self, el, el.gid, slot.computed, site.index, env, site.root_font_size);
        // Shown now, it was never measured, nor its children styled.
        if (site.hidden and shown.computed.display != .none) return undoMoveOnly(self);
        el.computed = shown.computed;
        self.tree.setStyle(slot.node, shown.computed);
        if (shown.relayout) {
            self.tree.markDirty(slot.node);
            layout_dirty = true;
        }
        if (isScroller(shown.computed)) {
            setGutter(shown.computed, scrollOf(self, el));
            for (self.scrollers.items) |*sc| if (sc.el == el) {
                sc.computed = shown.computed;
            };
        }
        // Its children inherit what moved: they are styled again in place, numbered as the
        // last pass numbered them. Children arranged for presence, or styled afresh (whose
        // numbers may run into the boxes after), take a fuller pass.
        const inh = shown.computed.inheritedHash();
        if (inh != site.inh and el.first != null and shown.computed.display != .none) {
            if (el.shown != null) return undoMoveOnly(self);
            self.next_order = firstChildOrder(el) orelse continue;
            if (try syncChildren(self, el, env, inh, &layout_dirty) != .ok) return undoMoveOnly(self);
        }
    }
    // A box done leaving goes, which changes the tree.
    if (self.presence.leaving > 0 and self.presence.anyDone(presenceHooks(self))) return undoMoveOnly(self);
    try touchScrollers(self);
    if (layout_dirty) try runLayoutPasses(self, root);
    return true;
}

fn firstChildOrder(el: *const Element) ?u32 {
    var c = el.first;
    while (c) |e| : (c = e.next) {
        const kid = if (e.kind == .view) e.data.view.resolved orelse continue else e;
        return kid.order;
    }
    return null;
}

pub fn presenceHooks(self: *Frame) Presence.Hooks {
    return .{ .ctx = self, .hold = holdView, .busy = stillMoving };
}

/// Leaves what `moveOnly` began to the retained pass, which shows every box again.
pub fn undoMoveOnly(self: *Frame) bool {
    self.moving.clearRetainingCapacity();
    self.moving_sites.clearRetainingCapacity();
    self.moving_layout = false;
    return false;
}

/// Whether a box in motion shows after this paint: painted, and within the window and its
/// ancestors' clips. A box whose transform moves may move into view from anywhere, so only
/// its ancestors' clips can hide it; others are where their transform puts them now, with
/// room for strokes and shadows.
pub fn motionShows(self: *const Frame, viewport: [2]f32, now_ms: i64) bool {
    var window: scene.Bounds = .{ .x = 0, .y = 0, .w = viewport[0], .h = viewport[1] };
    for (self.popups.shown()) |p| window = unionBounds(window, p.bounds);
    for (self.moving.items) |el| {
        if (el.hit >= self.hits.items.len or self.hits.items[el.hit].el != el) continue;
        const hit = self.hits.items[el.hit];
        const room = if (hit.clip) |cl| intersect(window, cl) else window;
        if (room.w <= 0 or room.h <= 0) continue;
        const to_window = hit.inverse.invert() orelse continue;
        var b = to_window.mapBounds(hit.bounds);
        if (self.animations.movesTransform(el.gid, now_ms) or self.transitions.movesTransform(el.gid, now_ms))
            b = unionBounds(b, transformReach(self, el, to_window, hit.bounds, viewport, now_ms));
        const pad = 16;
        const r = intersect(.{ .x = b.x - pad, .y = b.y - pad, .w = b.w + 2 * pad, .h = b.h + 2 * pad }, room);
        if (r.w > 0 and r.h > 0) return true;
    }
    return false;
}

/// Where `el`'s moving transform can put its box, in window coordinates: the box under each
/// keyframe's transform and its transition's ends, and where no transform puts it. Between
/// them a box moves and scales within their union; a turn reaches half its size further.
pub fn transformReach(self: *const Frame, el: *const Element, to_window: scene.Transform, box: scene.Bounds, viewport: [2]f32, now_ms: i64) scene.Bounds {
    const parent = to_window.mul(localTransformOf(el).invert() orelse return to_window.mapBounds(box));
    var reach = parent.mapBounds(box);
    var turns = el.computed.transform.deg != 0;
    const cx: style.Computed.Context = .{ .theme = self.last_theme orelse return reach, .arena = undefined, .viewport = viewport, .root_font_size = self.root_font_size };
    for (el.computed.animations) |a| for (a.keyframes) |k| if (k.style.transform) |t| {
        const ct = style.Computed.resolveTransform(t, el.computed.font_size, cx);
        if (ct.deg != 0) turns = true;
        reach = unionBounds(reach, parent.mul(transformAt(ct, el.bounds, el.computed.transform_origin)).mapBounds(box));
    };
    if (self.transitions.transformEnds(el.gid, now_ms)) |ends| for (ends) |ct| {
        if (ct.deg != 0) turns = true;
        reach = unionBounds(reach, parent.mul(transformAt(ct, el.bounds, el.computed.transform_origin)).mapBounds(box));
    };
    if (turns) {
        const r = @max(reach.w, reach.h) / 2;
        reach = .{ .x = reach.x - r, .y = reach.y - r, .w = reach.w + 2 * r, .h = reach.h + 2 * r };
    }
    return reach;
}

pub fn holdView(ctx: *anyopaque, view: u64) ?Presence.Hold {
    const self: *Frame = @ptrCast(@alignCast(ctx));
    const v = self.env.?.views orelse return null;
    const hold = v.hold orelse return null;
    return hold(v.ctx, view);
}

pub fn stillMoving(ctx: *anyopaque, gid: u64, since_ms: i64) bool {
    const self: *Frame = @ptrCast(@alignCast(ctx));
    const now = self.env.?.now_ms;
    return self.animations.busy(gid, now, since_ms) or self.transitions.busy(gid, now);
}
