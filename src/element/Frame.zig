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
const events = @import("events.zig");
const paint_box = @import("paint.zig");
const Scroll = @import("Scroll.zig");
const Transitions = @import("Transitions.zig");
const Animations = @import("Animations.zig");
const Presence = @import("Presence.zig");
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
scrollers: std.ArrayList(Scroller) = .empty,
/// Persistent computed styles & TextMeasures across retained frames until theme/viewport changes or cap eviction.
style_arena: std.heap.ArenaAllocator,
cached_styles: std.AutoHashMapUnmanaged(*const Element, CachedStyle) = .empty,
/// Computed styles by what they are computed from (see `computeShared`), so boxes rendered
/// again or alike share one; they live in `style_arena` and go with it.
shared_styles: std.AutoHashMapUnmanaged(u128, *style.Computed) = .empty,
/// Each class's deep hash, for this pass: within one, a class's memory holds the same class.
class_hashes: std.AutoHashMapUnmanaged(*const style.Style, u128) = .empty,
/// Heap-stable pointer to the active `Env`, cleared after `layoutTree`.
env_box: ?*?*const Env = null,
layouts: u32 = 0,
visit_gen: u32 = 0,
/// A smooth scroll, a transition or an animation is under way where it shows: draw another
/// frame.
animating: bool = false,
/// The boxes whose transitions or animations run, which keep frames coming only while one
/// of them shows; and whether one moves a layout value, which may move boxes that show.
moving: std.ArrayList(*const Element) = .empty,
/// Styles that ended animations hold (`fill: forwards`), by box: kept in `style_arena`, as
/// the box is not styled again while nothing changes, and the frame's memory is not kept.
held: std.AutoHashMapUnmanaged(u64, Held) = .empty,
/// For each box in `moving`, what styling it again on its own takes.
moving_sites: std.ArrayList(MotionSite) = .empty,
/// The last frame's `moving` and its sites: on frames where only motion changes, they are
/// the boxes styled again, and the rest of the tree is left as it is.
was_moving: std.ArrayList(*const Element) = .empty,
was_moving_sites: std.ArrayList(MotionSite) = .empty,
moving_layout: bool = false,
/// How the last frame was styled, from least work to most, and how many frames took each.
pass: Pass = .full,
passes: std.EnumArray(Pass, u64) = .initFill(0),
/// Retained passes that found a change only a full pass handles, and gave way to one.
gave_way: u64 = 0,
/// Device pixels per logical pixel at the last layout.
scale: f32 = 1,
/// The document's scroll: the viewport scrolls when the root is larger than the window, as a
/// page does past `html` and `body`, with Chromium's own scrollbars.
viewport: Scroll = .{},
viewport_scrollbar: style.Computed.Scrollbar = default_viewport_scrollbar,
root_font_size: f32 = 16,
/// The window's size at the last layout, the viewport's bounds.
viewport_size: [2]f32 = .{ 0, 0 },
/// Hit entries painted out of tree order, whose parent entry is known once the frame is done.
adopted: std.ArrayList(struct { u32, *const Element }) = .empty,
last_root: ?*const Element = null,
last_theme: ?*const style.Theme = null,
last_theme_version: u64 = 0,
last_viewport: [2]f32 = .{ 0, 0 },
last_scale: f32 = 0,
last_states_version: ?u64 = null,
last_views_version: ?u64 = null,
tree_valid: bool = false,
transitions: Transitions = .{},
animations: Animations = .{},
presence: Presence = .{},
/// The view whose memory the boxes being styled live in, and whether they are leaving.
view_now: u64 = 0,
in_leaver: bool = false,
style_allocs: usize = 0,
/// Layout nodes after the last full styling pass: views styled again since leave their old
/// nodes behind, and past twice this many the next pass starts over.
full_nodes: usize = 0,
/// Counts the style arena's resets, after which a style's memory may hold another style.
style_resets: u32 = 0,
/// SVG images with their text made into outlines, by image.
svg_text: std.AutoHashMapUnmanaged(*const scene.Svg, SvgText) = .empty,

const Kept = struct { scroll: Scroll = .{}, seen: u32 = 0 };
const SvgText = struct {
    doc: *const scene.Svg,
    arena: std.heap.ArenaAllocator,
    /// Of the image's text parts, so an image made again where one was is not taken for it.
    hash: u64,
};

const Scroller = struct {
    el: *Element,
    computed: *style.Computed,
    /// The pass that last found it: one whose box went with a view that rendered again is
    /// dropped without reading it.
    seen: u32 = 0,
};
const CachedStyle = struct {
    computed: *style.Computed,
    states: style.Style.States,
    gid: u64,
    parent_inh_hash: u64,
    own_inh_hash: u64,
    root_font_size: f32,
    node: layout.NodeId,
    measure: ?layout.Measure = null,
    /// The last full pass that styled the box: the next drops the boxes it no longer has.
    seen: u32 = 0,
};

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
    /// Changes when the theme's values do, so styles resolved from it are made again.
    theme_version: u64 = 0,
    /// Transitions jump and animations play once instantly, as `prefers-reduced-motion`
    /// styles usually make them.
    reduced_motion: bool = false,
    states: ?States = null,
    states_version: ?u64 = null,
    views: ?Views = null,
    views_version: ?u64 = null,
    /// The view the root comes from, whose memory leaving boxes may hold.
    root_view: u64 = 0,
};

/// Resolves view elements to their views' roots, rendering the views that changed; null for
/// a view that no longer exists.
pub const Views = struct {
    ctx: *anyopaque,
    f: *const fn (ctx: *anyopaque, id: u64) Error!?*Element,
    /// Keeps the memory of a view's current tree past its next render, for boxes that leave.
    hold: ?*const fn (ctx: *anyopaque, id: u64) ?Presence.Hold = null,
};

/// The interaction states (hover, active, focus) of an element, by its global id and focus.
pub const States = struct {
    ctx: *anyopaque,
    f: *const fn (ctx: *anyopaque, el: *const Element) style.Style.States,
};

pub fn init(gpa: std.mem.Allocator) Frame {
    return .{ .gpa = gpa, .tree = .init(gpa), .style_arena = .init(gpa) };
}

pub fn deinit(self: *Frame) void {
    self.hits.deinit(self.gpa);
    self.scrolls.deinit(self.gpa);
    self.scrollers.deinit(self.gpa);
    self.adopted.deinit(self.gpa);
    self.cached_styles.deinit(self.gpa);
    self.shared_styles.deinit(self.gpa);
    self.class_hashes.deinit(self.gpa);
    self.transitions.deinit(self.gpa);
    self.animations.deinit(self.gpa);
    self.presence.deinit(self.gpa);
    self.moving.deinit(self.gpa);
    self.held.deinit(self.gpa);
    self.moving_sites.deinit(self.gpa);
    self.was_moving.deinit(self.gpa);
    self.was_moving_sites.deinit(self.gpa);
    self.dropSvgText();
    self.svg_text.deinit(self.gpa);
    self.style_arena.deinit();
    if (self.env_box) |box| self.gpa.destroy(box);
    self.tree.deinit();
}

/// `replaced`: the box was styled again from scratch, so its parent links its new node.
const SyncResult = enum { ok, replaced, rebuild };

fn statesOf(el: *const Element, env: *const Env) style.Style.States {
    var s: style.Style.States = .{ .selected = el.selected, .disabled = el.disabled };
    if (env.states) |st| {
        const got = st.f(st.ctx, el);
        s.hover = got.hover;
        s.active = got.active;
        s.focus_visible = got.focus_visible;
    }
    return s;
}

/// Forgets the boxes the full pass just made did not style: their views rendered again or
/// went, and their memory may be another box's now. Their computed styles stay, shared.
fn dropUnseenStyles(self: *Frame) void {
    var it = self.cached_styles.iterator();
    while (it.next()) |kv| if (kv.value_ptr.seen != self.visit_gen) self.cached_styles.removeByPtr(kv.key_ptr);
}

fn dropUnseenScrollers(self: *Frame) void {
    var n: usize = 0;
    for (self.scrollers.items) |sc| if (sc.seen == self.visit_gen) {
        self.scrollers.items[n] = sc;
        n += 1;
    };
    self.scrollers.shrinkRetainingCapacity(n);
}

fn touchScrollers(self: *Frame) error{OutOfMemory}!void {
    for (self.scrollers.items) |sc| {
        if (sc.el.scroll == null) {
            const e = try self.scrolls.getOrPut(self.gpa, sc.el.gid);
            if (!e.found_existing) e.value_ptr.* = .{};
            e.value_ptr.seen = self.visit_gen;
        }
    }
}

fn syncRetained(
    self: *Frame,
    el: *Element,
    parent: ?*const Element,
    index: u32,
    env: *const Env,
    key_override: Element.Key,
    parent_inh_hash: u64,
    layout_dirty: *bool,
) Error!SyncResult {
    if (!el.styled) return .rebuild;
    const slot = self.cached_styles.getPtr(el) orelse return .rebuild;
    const key = if (key_override != .none) key_override else el.key;
    const gid = Element.idOf(if (parent) |p| p.gid else 0, key, index);
    if (slot.gid != gid) return .rebuild;
    el.gid = gid;
    el.order = self.next_order;
    self.next_order += 1;
    const states = statesOf(el, env);
    var child_inh_hash = slot.own_inh_hash;
    if (!std.meta.eql(states, slot.states) or parent_inh_hash != slot.parent_inh_hash) {
        const rfs: f32 = if (parent == null) 16 else self.root_font_size;
        const new_comp = try self.computeShared(el, parent, states, env, rfs, parent_inh_hash);
        // Its children appear or go, or it starts or stops scrolling them: style it afresh.
        if ((new_comp.display == .none) != (slot.computed.display == .none) or isScroller(new_comp) != isScroller(slot.computed)) {
            const p = parent orelse return .rebuild;
            self.next_order -= 1;
            _ = try self.styleTree(el, p, index, env, key_override, parent_inh_hash);
            return .replaced;
        }
        if (parent == null) {
            if (new_comp.font_size != self.root_font_size) return .rebuild;
            const prev_sb_size = self.viewport_scrollbar.size;
            self.viewport_scrollbar = resolveViewportScrollbar(env.theme, new_comp);
            if (self.viewport_scrollbar.size != prev_sb_size) {
                self.tree.markDirty(slot.node);
                layout_dirty.* = true;
            }
        }
        // A scroll container's style is its own: its gutter changes with its bars.
        if (isScroller(new_comp)) new_comp.gutter = slot.computed.gutter;
        if (!slot.computed.layoutEqual(new_comp)) {
            self.tree.markDirty(slot.node);
            layout_dirty.* = true;
        }
        slot.computed = new_comp;
        slot.states = states;
        slot.parent_inh_hash = parent_inh_hash;
        slot.own_inh_hash = new_comp.inheritedHash();
        slot.root_font_size = rfs;
        child_inh_hash = slot.own_inh_hash;
    }
    const shown = try self.motion(el, gid, slot.computed, index, env, if (parent == null) 16 else self.root_font_size);
    el.computed = shown.computed;
    el.node = slot.node;
    self.tree.setStyle(slot.node, shown.computed);
    if (shown.relayout) {
        self.tree.markDirty(slot.node);
        layout_dirty.* = true;
    }
    if (shown.computed != slot.computed) child_inh_hash = shown.computed.inheritedHash();
    if (isScroller(shown.computed)) {
        setGutter(shown.computed, self.scrollOf(el));
        for (self.scrollers.items) |*sc| if (sc.el == el) {
            sc.computed = shown.computed;
            sc.seen = self.visit_gen;
        };
    }
    if (el.computed.display == .none) {
        el.lines = null;
        return .ok;
    }
    var raw = el.first;
    var i: u32 = 0;
    var replaced = false;
    while (raw) |c| : (raw = c.next) {
        if (c.kind == .view) {
            const r = if (env.views) |v| try v.f(v.ctx, c.view) else null;
            // A view that rendered again may reuse its old root's memory: unstyled, it is new.
            if (r != c.resolved or (r != null and !r.?.styled)) {
                if (!try self.restyleView(el, c, r, i, env, child_inh_hash)) return .rebuild;
                replaced = true;
                i += 1;
                continue;
            }
            const rr = r orelse continue;
            const view_was = self.view_now;
            self.view_now = c.view;
            defer self.view_now = view_was;
            switch (try self.syncRetained(rr, el, i, env, c.key, child_inh_hash, layout_dirty)) {
                .ok => {},
                .replaced => replaced = true,
                .rebuild => return .rebuild,
            }
            i += 1;
        } else {
            switch (try self.syncRetained(c, el, i, env, .none, child_inh_hash, layout_dirty)) {
                .ok => {},
                .replaced => replaced = true,
                .rebuild => return .rebuild,
            }
            i += 1;
        }
    }
    if (replaced) {
        var ids: std.ArrayList(layout.NodeId) = .empty;
        raw = el.first;
        while (raw) |c| : (raw = c.next) {
            const kid = if (c.kind == .view) c.resolved orelse continue else c;
            try ids.append(env.arena, kid.node);
        }
        try self.tree.setChildren(el.node, ids.items);
        layout_dirty.* = true;
    }
    return .ok;
}

/// Styles a view that rendered again in place of its old tree, leaving the rest as it is.
/// False when only a full pass will do: the view's box appears, goes or changes key, which
/// presence may have to play out, or its parent's children are arranged for presence.
fn restyleView(self: *Frame, parent: *Element, c: *Element, r: ?*Element, index: u32, env: *const Env, inh_hash: u64) Error!bool {
    const old = c.resolved orelse return false;
    const new = r orelse return false;
    // The old root's memory may be the new root's, so its key is read from what was styled.
    const was = self.cached_styles.get(old) orelse return false;
    const new_key = if (c.key != .none) c.key else new.key;
    if (was.gid != Element.idOf(parent.gid, new_key, index)) return false;
    if (parent.shown != null or self.presence.parents.contains(parent.gid)) return false;
    c.resolved = new;
    const view_was = self.view_now;
    defer self.view_now = view_was;
    self.view_now = c.view;
    _ = try self.styleTree(new, parent, index, env, c.key, inh_hash);
    return true;
}

/// The computed style of `el`, shared with every box whose style comes from the same: its
/// classes and own style (by value, as they are made again each render), states, inherited
/// values and root font size. A scroll container gets its own, as its gutter is set in it.
fn computeShared(self: *Frame, el: *const Element, parent: ?*const Element, states: style.Style.States, env: *const Env, rfs: f32, parent_inh_hash: u64) Error!*style.Computed {
    var h: style.deep_hash.Hasher = .init(parent_inh_hash);
    style.deep_hash.deep(&h, states);
    style.deep_hash.deep(&h, rfs);
    h.word(@as(u64, @intFromBool(parent == null)) | @as(u64, @intFromBool(el.kind == .icon)) << 1);
    if (el.kind == .icon) style.deep_hash.deep(&h, el.icon_size);
    h.word(el.class.len);
    for (el.class) |cl| {
        const got = try self.class_hashes.getOrPut(self.gpa, cl);
        if (!got.found_existing) got.value_ptr.* = style.deep_hash.of128(cl.*);
        h.word(@truncate(got.value_ptr.*));
        h.word(@truncate(got.value_ptr.* >> 64));
    }
    style.deep_hash.deep(&h, el.style);
    const key = h.final128();
    if (self.shared_styles.get(key)) |c| return c;

    const style_alloc = self.style_arena.allocator();
    const cascaded = style.Style.cascade(el.class, el.style, states, env.viewport);
    const comp = try style_alloc.create(style.Computed);
    comp.* = try style.Computed.compute(&cascaded, if (parent) |p| p.computed else null, .{
        .theme = env.theme,
        .arena = style_alloc,
        .viewport = env.viewport,
        .root_font_size = rfs,
    });
    self.style_allocs += 1;
    if (el.kind == .icon) {
        if (comp.width.auto) comp.width = .{ .px = el.icon_size };
        if (comp.height.auto) comp.height = .{ .px = el.icon_size };
    }
    if (!isScroller(comp)) try self.shared_styles.put(self.gpa, key, comp);
    return comp;
}

fn beginMotion(self: *Frame) void {
    self.transitions.begin();
    self.animations.begin();
}

fn pruneMotion(self: *Frame) void {
    self.transitions.prune(self.visit_gen);
    self.animations.prune(self.visit_gen);
}

/// What box `gid` shows: its target style with its running transitions, then its
/// animations, laid over it.
pub const Pass = enum {
    /// Nothing changed but scroll positions.
    still,
    /// Only motion changed: the boxes in motion were styled.
    motion,
    /// States or views changed: the retained tree was walked and what changed styled.
    retained,
    /// Everything was styled and laid out again.
    full,
};

const Held = struct {
    /// The style the animations ended over: the same one holds the same values.
    base: *const style.Computed,
    shown: *style.Computed,
};

const MotionSite = struct {
    /// Its place among its siblings, for per-index delays.
    index: u32,
    root_font_size: f32,
    /// The inherited hash its children were styled against.
    inh: u64,
};

fn motion(self: *Frame, el: *const Element, gid: u64, target: *style.Computed, index: u32, env: *const Env, rfs: f32) Error!Transitions.Shown {
    const before = self.transitions.running + self.animations.running;
    const t = try self.transitions.show(self.gpa, env.arena, gid, target, index, env.theme, env.now_ms, self.visit_gen, env.reduced_motion);
    const cx: style.Computed.Context = .{ .theme = env.theme, .arena = env.arena, .viewport = env.viewport, .root_font_size = rfs };
    const a = try self.animations.show(self.gpa, gid, t.computed, index, cx, env.now_ms, self.visit_gen, env.reduced_motion);
    if (self.transitions.running + self.animations.running > before) {
        try self.moving.append(self.gpa, el);
        try self.moving_sites.append(self.gpa, .{ .index = index, .root_font_size = rfs, .inh = a.computed.inheritedHash() });
        if (t.relayout or a.relayout) self.moving_layout = true;
    } else if (a.computed != target) {
        return .{ .computed = try self.holdShown(gid, target, a.computed), .relayout = t.relayout or a.relayout };
    }
    return .{ .computed = a.computed, .relayout = t.relayout or a.relayout };
}

/// `shown`, which ended animations hold over `base`, moved out of the frame's memory.
fn holdShown(self: *Frame, gid: u64, base: *const style.Computed, shown: *const style.Computed) Error!*style.Computed {
    const got = try self.held.getOrPut(self.gpa, gid);
    if (got.found_existing and got.value_ptr.base == base) return got.value_ptr.shown;
    const alloc = self.style_arena.allocator();
    const c = try alloc.create(style.Computed);
    c.* = try style.deep_copy.copy(alloc, shown.*);
    self.style_allocs += 1;
    got.value_ptr.* = .{ .base = base, .shown = c };
    return c;
}

/// Styles only the boxes that were moving, when nothing else changed: motion cannot start
/// without a change of state or of a view. False, before the frame shows any of it, when a
/// box's motion changed what its children inherit, which only a pass over them can follow.
fn moveOnly(self: *Frame, root: *Element, env: *const Env) Error!bool {
    self.beginMotion();
    var layout_dirty = false;
    for (self.was_moving.items, self.was_moving_sites.items) |el_const, site| {
        // Boxes of the retained tree, which is the view arenas' and mutable.
        const el: *Element = @constCast(el_const);
        const slot = self.cached_styles.getPtr(el) orelse return self.undoMoveOnly();
        const shown = try self.motion(el, el.gid, slot.computed, site.index, env, site.root_font_size);
        if (shown.computed.inheritedHash() != site.inh and el.first != null) return self.undoMoveOnly();
        el.computed = shown.computed;
        self.tree.setStyle(slot.node, shown.computed);
        if (shown.relayout) {
            self.tree.markDirty(slot.node);
            layout_dirty = true;
        }
        if (isScroller(shown.computed)) {
            setGutter(shown.computed, self.scrollOf(el));
            for (self.scrollers.items) |*sc| if (sc.el == el) {
                sc.computed = shown.computed;
            };
        }
    }
    // A box done leaving goes, which changes the tree.
    if (self.presence.leaving > 0 and self.presence.anyDone(self.presenceHooks())) return self.undoMoveOnly();
    try self.touchScrollers();
    if (layout_dirty) try self.runLayoutPasses(root);
    return true;
}

/// Whether boxes styled again since the last full pass left enough behind (their old layout
/// nodes and cached styles) that the next pass should be a full one, which starts afresh.
fn outgrown(self: *const Frame) bool {
    const limit = 2 * self.full_nodes + 256;
    return self.tree.nodeCount() > limit or self.cached_styles.count() > limit;
}

fn presenceHooks(self: *Frame) Presence.Hooks {
    return .{ .ctx = self, .hold = holdView, .busy = stillMoving };
}

/// Leaves what `moveOnly` began to the retained pass, which shows every box again.
fn undoMoveOnly(self: *Frame) bool {
    self.moving.clearRetainingCapacity();
    self.moving_sites.clearRetainingCapacity();
    self.moving_layout = false;
    return false;
}

/// Whether a box in motion shows after this paint: painted, and within the window and its
/// ancestors' clips. A box whose transform moves may move into view from anywhere, so only
/// its ancestors' clips can hide it; others are where their transform puts them now, with
/// room for strokes and shadows.
fn motionShows(self: *const Frame, viewport: [2]f32, now_ms: i64) bool {
    const window: scene.Bounds = .{ .x = 0, .y = 0, .w = viewport[0], .h = viewport[1] };
    for (self.moving.items) |el| {
        if (el.hit >= self.hits.items.len or self.hits.items[el.hit].el != el) continue;
        const hit = self.hits.items[el.hit];
        const room = if (hit.clip) |cl| intersect(window, cl) else window;
        if (room.w <= 0 or room.h <= 0) continue;
        const to_window = hit.inverse.invert() orelse continue;
        var b = to_window.mapBounds(hit.bounds);
        if (self.animations.movesTransform(el.gid, now_ms) or self.transitions.movesTransform(el.gid, now_ms))
            b = unionBounds(b, self.transformReach(el, to_window, hit.bounds, viewport, now_ms));
        const pad = 16;
        const r = intersect(.{ .x = b.x - pad, .y = b.y - pad, .w = b.w + 2 * pad, .h = b.h + 2 * pad }, room);
        if (r.w > 0 and r.h > 0) return true;
    }
    return false;
}

/// Where `el`'s moving transform can put its box, in window coordinates: the box under each
/// keyframe's transform and its transition's ends, and where no transform puts it. Between
/// them a box moves and scales within their union; a turn reaches half its size further.
fn transformReach(self: *const Frame, el: *const Element, to_window: scene.Transform, box: scene.Bounds, viewport: [2]f32, now_ms: i64) scene.Bounds {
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

fn runLayoutPasses(self: *Frame, root: *Element) Error!void {
    try self.tree.compute(root.node, self.viewportClient());
    // Room was kept for the bars that showed last frame; when the content now needs others,
    // lay out again with those, as Chromium does when a scrollbar appears.
    var passes: u8 = 0;
    while (passes < 3) : (passes += 1) {
        const inner = self.updateBars();
        const outer = self.updateViewport(root);
        if (!inner and !outer) break;
        if (outer) self.tree.markDirty(root.node);
        try self.tree.compute(root.node, self.viewportClient());
    }
    self.layouts +%= 1;
}

/// Styles and lays out the tree under `root`, which fills the viewport.
pub fn layoutTree(self: *Frame, root: *Element, env: *const Env) Error!void {
    if (self.env_box == null) {
        self.env_box = try self.gpa.create(?*const Env);
        self.env_box.?.* = null;
    }
    self.env_box.?.* = env;
    defer self.env_box.?.* = null;

    self.hits.clearRetainingCapacity();
    self.next_order = 0;
    self.animating = false;
    std.mem.swap(std.ArrayList(*const Element), &self.moving, &self.was_moving);
    std.mem.swap(std.ArrayList(MotionSite), &self.moving_sites, &self.was_moving_sites);
    self.moving.clearRetainingCapacity();
    self.moving_sites.clearRetainingCapacity();
    self.moving_layout = false;
    self.scale = env.scale;
    self.visit_gen +%= 1;
    const was_valid = self.tree_valid;
    self.tree_valid = false;
    self.class_hashes.clearRetainingCapacity();
    self.animations.epoch = env.theme_version ^ (@as(u64, self.style_resets) << 40);
    self.transitions.epoch = self.animations.epoch;

    const same_viewport = self.last_theme == env.theme and self.last_theme_version == env.theme_version and self.last_viewport[0] == env.viewport[0] and self.last_viewport[1] == env.viewport[1];
    const can_retain = was_valid and self.last_root == root and root.styled and same_viewport and self.last_scale == env.scale and self.style_allocs < 4096;
    const same_versions = env.states_version != null and env.states_version == self.last_states_version and env.views_version != null and env.views_version == self.last_views_version;

    var did_layout = false;
    const leaving = self.presence.leaving > 0;
    const unchanged = can_retain and same_versions;
    if (unchanged and !leaving and self.transitions.running == 0 and self.animations.running == 0) {
        try self.touchScrollers();
        did_layout = true;
        self.pass = .still;
    } else if (unchanged and try self.moveOnly(root, env)) {
        did_layout = true;
        self.pass = .motion;
    } else if (can_retain and !leaving and !self.outgrown()) {
        var layout_dirty = false;
        self.beginMotion();
        self.view_now = env.root_view;
        if (try self.syncRetained(root, null, 0, env, .none, 0, &layout_dirty) == .ok) {
            self.pruneMotion();
            self.dropUnseenScrollers();
            try self.touchScrollers();
            if (layout_dirty) try self.runLayoutPasses(root);
            did_layout = true;
            self.pass = .retained;
        } else self.gave_way += 1;
    }
    if (!did_layout) {
        self.pass = .full;
        if (!same_viewport or self.style_allocs >= 4096) {
            _ = self.style_arena.reset(.retain_capacity);
            self.style_resets +%= 1;
            self.animations.epoch = env.theme_version ^ (@as(u64, self.style_resets) << 40);
            self.transitions.epoch = self.animations.epoch;
            self.cached_styles.clearRetainingCapacity();
            self.shared_styles.clearRetainingCapacity();
            self.held.clearRetainingCapacity();
            self.style_allocs = 0;
        }
        self.scrollers.clearRetainingCapacity();
        self.tree.reset();
        self.beginMotion();
        self.presence.begin();
        self.view_now = env.root_view;
        self.in_leaver = false;
        _ = try self.styleTree(root, null, 0, env, .none, 0);
        self.dropUnseenStyles();
        self.pruneMotion();
        self.presence.prune(self.gpa, self.visit_gen);
        self.viewport_size = env.viewport;
        self.full_nodes = self.tree.nodeCount();
        try self.runLayoutPasses(root);
    }

    self.passes.getPtr(self.pass).* += 1;
    if (self.moving_layout or self.presence.leaving > 0) self.animating = true;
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
    for (self.scrollers.items) |sc| {
        const el = sc.el;
        const s = self.scrollOf(el);
        const r = self.tree.rect(el.node);
        const c = el.computed;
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
    while (it.next()) |e| if (e.value_ptr.seen != self.visit_gen) {
        self.scrolls.removeByPtr(e.key_ptr);
    };
    const o = self.viewport.offset;
    const off: [2]f32 = .{ @round(o[0] * env.scale) / env.scale, @round(o[1] * env.scale) / env.scale };
    self.place(root, .{ -off[0], -off[1] }, off, env.scale);

    self.last_root = root;
    self.last_theme = env.theme;
    self.last_theme_version = env.theme_version;
    self.last_viewport = env.viewport;
    self.last_scale = env.scale;
    self.last_states_version = env.states_version;
    self.last_views_version = env.views_version;
    self.tree_valid = true;
}

/// The viewport's content area: the window beside its scrollbars.
fn viewportClient(self: *const Frame) [2]f32 {
    const size = self.viewport_scrollbar.size;
    return .{
        @max(0, self.viewport_size[0] - if (self.viewport.bars[1]) size else 0),
        @max(0, self.viewport_size[1] - if (self.viewport.bars[0]) size else 0),
    };
}

pub const default_viewport_scrollbar: style.Computed.Scrollbar = style.Computed.Scrollbar.chromium;

/// The page's own bars: the theme's, else Chromium's. A root's `scrollbar` styles the bars
/// inside it, as `.app ::-webkit-scrollbar` does, not the page's.
fn resolveViewportScrollbar(theme: *const style.Theme, root_comp: *const style.Computed) style.Computed.Scrollbar {
    if (theme.viewport_scrollbar) |sb| return style.Computed.resolveScrollbar(sb, root_comp.color, theme);
    return default_viewport_scrollbar;
}

/// Which bars the viewport needs for the layout just made; whether that changed. An axis
/// the root clips does not scroll, as the root's overflow passes to the viewport.
fn updateViewport(self: *Frame, root: *const Element) bool {
    const r = self.tree.rect(root.node);
    const c = root.computed;
    const size = self.viewport_scrollbar.size;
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
        if (!isScroller(h.el.computed)) continue;
        const border = paint_box.borderWidths(h.el.computed, self.scale);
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

/// After a paint: tells boxes that scrolled, and boxes whose transitions and animations
/// ended, in that order; whether a handler ran.
pub fn tellEvents(self: *Frame) bool {
    var ran = false;
    for (self.scrollers.items) |sc| {
        const s = self.scrollOf(sc.el);
        const told = s.told orelse {
            s.told = s.offset;
            continue;
        };
        if (told[0] == s.offset[0] and told[1] == s.offset[1]) continue;
        s.told = s.offset;
        if (sc.el.disabled) continue;
        if (sc.el.eventsOf().on_scroll) |h| {
            var e: events.ScrollEvent = .{ .offset = s.offset };
            h.call(&e);
            ran = true;
        }
    }
    for (self.transitions.ended.items) |gid| if (self.handlersOf(gid)) |hs| if (hs.on_transition_end) |h| {
        var e: events.MotionEvent = .{};
        h.call(&e);
        ran = true;
    };
    self.transitions.ended.clearRetainingCapacity();
    for (self.animations.ended.items) |end| if (self.handlersOf(end.gid)) |hs| if (hs.on_animation_end) |h| {
        var e: events.MotionEvent = .{ .index = end.index };
        h.call(&e);
        ran = true;
    };
    self.animations.ended.clearRetainingCapacity();
    return ran;
}

/// The handlers of the painted box `gid`, unless it is disabled.
fn handlersOf(self: *const Frame, gid: u64) ?*const Element.Handlers {
    for (self.hits.items) |h| if (h.el.gid == gid) return if (h.el.disabled) null else h.el.eventsOf();
    return null;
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
    for (self.scrollers.items) |sc| {
        const el = sc.el;
        const s = self.scrollOf(el);
        const c = sc.computed;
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
            setGutter(c, s);
            self.tree.markDirty(el.node);
            changed = true;
        }
    }
    return changed;
}

/// The vertical bar takes room on the right, the horizontal one at the bottom.
fn setGutter(c: *style.Computed, s: *const Scroll) void {
    const size = c.scrollbar.size;
    c.gutter = .{ if (s.bars[1]) size else 0, if (s.bars[0]) size else 0 };
}

fn styleTree(self: *Frame, el: *Element, parent: ?*const Element, index: u32, env: *const Env, key_override: Element.Key, parent_inh_hash: u64) Error!layout.NodeId {
    const key = if (key_override != .none) key_override else el.key;
    const gid = Element.idOf(if (parent) |p| p.gid else 0, key, index);
    el.gid = gid;
    el.order = self.next_order;
    self.next_order += 1;
    const states = statesOf(el, env);

    const style_alloc = self.style_arena.allocator();
    const rfs: f32 = if (parent == null) 16 else self.root_font_size;
    var comp: *style.Computed = undefined;
    var own_inh_hash: u64 = 0;
    var measure: ?layout.Measure = null;

    if (el.styled) if (self.cached_styles.getPtr(el)) |slot| {
        slot.seen = self.visit_gen;
        if (slot.gid == gid and std.meta.eql(slot.states, states) and slot.parent_inh_hash == parent_inh_hash and slot.root_font_size == rfs) {
            comp = slot.computed;
            own_inh_hash = slot.own_inh_hash;
            measure = slot.measure;
        } else {
            comp = try self.computeShared(el, parent, states, env, rfs, parent_inh_hash);
            own_inh_hash = comp.inheritedHash();
            measure = slot.measure;
            slot.computed = comp;
            slot.states = states;
            slot.gid = gid;
            slot.parent_inh_hash = parent_inh_hash;
            slot.own_inh_hash = own_inh_hash;
            slot.root_font_size = rfs;
        }
    } else {
        comp = try self.computeShared(el, parent, states, env, rfs, parent_inh_hash);
        own_inh_hash = comp.inheritedHash();
        if (el.kind == .text) {
            const m = try style_alloc.create(TextMeasure);
            self.style_allocs += 1;
            m.* = .{ .el = el, .env_box = self.env_box.? };
            measure = .{ .ctx = m, .f = TextMeasure.measure, .baseline = TextMeasure.baseline };
        }
        try self.cached_styles.put(self.gpa, el, .{
            .computed = comp,
            .states = states,
            .gid = gid,
            .parent_inh_hash = parent_inh_hash,
            .own_inh_hash = own_inh_hash,
            .root_font_size = rfs,
            .node = 0,
            .measure = measure,
            .seen = self.visit_gen,
        });
    } else {
        comp = try self.computeShared(el, parent, states, env, rfs, parent_inh_hash);
        own_inh_hash = comp.inheritedHash();
        if (el.kind == .text) {
            const m = try style_alloc.create(TextMeasure);
            self.style_allocs += 1;
            m.* = .{ .el = el, .env_box = self.env_box.? };
            measure = .{ .ctx = m, .f = TextMeasure.measure, .baseline = TextMeasure.baseline };
        }
        try self.cached_styles.put(self.gpa, el, .{
            .computed = comp,
            .states = states,
            .gid = gid,
            .parent_inh_hash = parent_inh_hash,
            .own_inh_hash = own_inh_hash,
            .root_font_size = rfs,
            .node = 0,
            .measure = measure,
            .seen = self.visit_gen,
        });
    }

    if (parent == null) {
        self.root_font_size = comp.font_size;
        self.viewport_scrollbar = resolveViewportScrollbar(env.theme, comp);
    }

    const target = comp;
    comp = (try self.motion(el, gid, target, index, env, rfs)).computed;
    if (comp != target) own_inh_hash = comp.inheritedHash();
    el.computed = comp;
    el.styled = true;
    el.lines = null;
    el.shown = null;
    if (comp.display == .none) {
        el.node = try self.tree.add(comp, null);
        if (self.cached_styles.getPtr(el)) |slot| slot.node = el.node;
        return el.node;
    }
    if (isScroller(comp)) {
        if (el.scroll == null) {
            const e = try self.scrolls.getOrPut(self.gpa, el.gid);
            if (!e.found_existing) e.value_ptr.* = .{};
            e.value_ptr.seen = self.visit_gen;
        }
        setGutter(comp, self.scrollOf(el));
        try self.scrollers.append(self.gpa, .{ .el = el, .computed = comp, .seen = self.visit_gen });
    }
    el.node = try self.tree.add(comp, measure);
    if (self.cached_styles.getPtr(el)) |slot| slot.node = el.node;

    // The children, views resolved (none inside a leaving box, whose views may be gone).
    var list: std.ArrayList(Presence.Child) = .empty;
    var raw = el.first;
    var i: u32 = 0;
    while (raw) |c| : (raw = c.next) {
        if (c.kind == .view) {
            c.resolved = if (self.in_leaver) null else if (env.views) |v| try v.f(v.ctx, c.view) else null;
            const r = c.resolved orelse continue;
            const k = if (c.key != .none) c.key else r.key;
            try list.append(env.arena, .{ .el = r, .key = c.key, .index = i, .view = c.view, .gid = Element.idOf(gid, k, i) });
        } else {
            try list.append(env.arena, .{ .el = c, .index = i, .view = self.view_now, .gid = Element.idOf(gid, c.key, i) });
        }
        i += 1;
    }
    const kids = if (self.in_leaver) list.items else try self.presence.arrange(self.gpa, env.arena, el, list.items, self.presenceHooks(), env.now_ms, self.visit_gen);
    if (kids.ptr != list.items.ptr or kids.len != list.items.len) {
        // Kept by frames that style only what moves, until the next full pass.
        const alloc = self.style_arena.allocator();
        const shown = try alloc.alloc(*Element, kids.len);
        for (kids, shown) |k, *s| s.* = k.el;
        const list_of = try alloc.create([]const *Element);
        list_of.* = shown;
        el.shown = list_of;
        self.style_allocs += 1;
    }
    const ids = try env.arena.alloc(layout.NodeId, kids.len);
    for (kids, ids) |k, *id| {
        const view_was = self.view_now;
        const leaver_was = self.in_leaver;
        defer {
            self.view_now = view_was;
            self.in_leaver = leaver_was;
        }
        self.view_now = k.view;
        if (k.leaving) self.in_leaver = true;
        id.* = try self.styleTree(k.el, el, k.index, env, k.key, own_inh_hash);
    }
    try self.tree.setChildren(el.node, ids);
    return el.node;
}

fn holdView(ctx: *anyopaque, view: u64) ?Presence.Hold {
    const self: *Frame = @ptrCast(@alignCast(ctx));
    const env = self.env_box.?.*.?;
    const v = env.views orelse return null;
    const hold = v.hold orelse return null;
    return hold(v.ctx, view);
}

fn stillMoving(ctx: *anyopaque, gid: u64, since_ms: i64) bool {
    const self: *Frame = @ptrCast(@alignCast(ctx));
    const now = self.env_box.?.*.?.now_ms;
    return self.animations.busy(gid, now, since_ms) or self.transitions.busy(gid, now);
}

/// Makes bounds absolute. A scroll container moves its content by its offset, snapped to
/// device pixels; `scrolled` is the sum of the containers' offsets so far, which a fixed box
/// takes back.
fn place(self: *Frame, el: *Element, origin: [2]f32, scrolled: [2]f32, scale: f32) void {
    if (el.computed.display == .none) {
        el.bounds = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
        return;
    }
    const r = self.tree.rect(el.node);
    el.bounds = .{ .x = origin[0] + r.x, .y = origin[1] + r.y, .w = r.w, .h = r.h };
    if (el.computed.position == .fixed) {
        el.bounds.x += scrolled[0];
        el.bounds.y += scrolled[1];
    }
    var off: [2]f32 = .{ 0, 0 };
    if (isScroller(el.computed)) {
        const o = self.scrollOf(el).offset;
        off = .{ @round(o[0] * scale) / scale, @round(o[1] * scale) / scale };
    }
    const traps_fixed = !el.computed.transform.isIdentity() or el.computed.backdrop_blur > 0;
    const child_scrolled: [2]f32 = if (traps_fixed) off else .{ scrolled[0] + off[0], scrolled[1] + off[1] };
    var it = el.iterator();
    while (it.next()) |c| self.place(c, .{ el.bounds.x - off[0], el.bounds.y - off[1] }, child_scrolled, scale);
}

const TextMeasure = struct {
    el: *Element,
    env_box: *const ?*const Env,

    fn measure(ctx: *anyopaque, known: [2]?f32, avail: [2]layout.Avail) layout.Tree.Error![2]f32 {
        const m: *TextMeasure = @ptrCast(@alignCast(ctx));
        const env = m.env_box.* orelse return error.MeasureFailed;
        const width: ?f32 = known[0] orelse switch (avail[0]) {
            .definite => |d| d,
            .min_content => 0,
            .max_content => null,
        };
        const lines = textLayout(m.el, env, width) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.MeasureFailed,
        };
        return .{ known[0] orelse layoutUnit(lines.width), known[1] orelse lines.height };
    }

    fn baseline(ctx: *anyopaque, width: f32) layout.Tree.Error!?f32 {
        const m: *TextMeasure = @ptrCast(@alignCast(ctx));
        const env = m.env_box.* orelse return error.MeasureFailed;
        const lines = textLayout(m.el, env, width) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.MeasureFailed,
        };
        return if (lines.lines.items.len > 0) lines.lines.items[0].baseline else null;
    }
};

/// `c`, or a copy whose SVG backgrounds have their text as outlines, which the scene draws.
fn svgTextIn(self: *Frame, c: *const style.Computed, env: *const Env) error{OutOfMemory}!*const style.Computed {
    const has = for (c.background) |f| {
        if (f == .svg and f.svg.hasText()) break true;
    } else false;
    if (!has) return c;
    const out = try env.arena.create(style.Computed);
    out.* = c.*;
    const bg = try env.arena.dupe(style.Computed.Fill, c.background);
    for (bg) |*f| if (f.* == .svg and f.svg.hasText()) {
        f.* = .{ .svg = try self.svgWithText(f.svg, env) };
    };
    out.background = bg;
    return out;
}

/// `doc` with each text part's glyphs as its path data, made once.
fn svgWithText(self: *Frame, doc: *const scene.Svg, env: *const Env) error{OutOfMemory}!*const scene.Svg {
    var h = std.hash.Wyhash.init(0);
    for (doc.parts) |part| if (part.text) |t| {
        h.update(std.mem.asBytes(&[_]f32{ t.x, t.y, t.size, @floatFromInt(t.weight), @floatFromInt(@backingInt(t.anchor)) }));
        h.update(t.content);
        h.update(t.family);
    };
    const hash = h.final();
    if (self.svg_text.getPtr(doc)) |e| {
        if (e.hash == hash) return e.doc;
        e.arena.deinit();
        _ = self.svg_text.remove(doc);
    }
    // Images made at run time come and go: past a few hundred, start over.
    if (self.svg_text.count() >= 256) self.dropSvgText();

    var arena: std.heap.ArenaAllocator = .init(self.gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const parts = try a.dupe(scene.Svg.Part, doc.parts);
    var set: text.Layout = .{};
    defer set.deinit(self.gpa);
    for (parts) |*part| {
        const t = part.text orelse continue;
        part.text = null;
        var d: std.ArrayList(u8) = .empty;
        textOutlines(env, t, &set, a, &d) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // Text that cannot be set draws nothing, as a glyph that cannot is left out.
            else => d.clearRetainingCapacity(),
        };
        part.d = d.items;
    }
    const out = try a.create(scene.Svg);
    out.* = doc.*;
    out.parts = parts;
    try self.svg_text.put(self.gpa, doc, .{ .doc = out, .arena = arena, .hash = hash });
    return out;
}

/// The outlines of SVG text `t`'s glyphs, set on its baseline from its anchor.
fn textOutlines(env: *const Env, t: scene.Svg.Text, set: *text.Layout, a: std.mem.Allocator, d: *std.ArrayList(u8)) !void {
    var names: [8][]const u8 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, t.family, ',');
    while (it.next()) |raw| {
        const name = std.mem.trim(u8, raw, " \t'\"");
        if (name.len > 0 and n < names.len) {
            names[n] = name;
            n += 1;
        }
    }
    const fam = try env.fonts.resolveFamily(names[0..n], t.weight, env.default_family);
    const font = try env.fonts.fontStyled(fam, t.weight, .normal);
    try set.build(env.gpa, env.fonts, t.content, .{ .font = font, .size = t.size }, .{});
    if (set.lines.items.len == 0) return;
    const line = set.lines.items[0];
    const shift: f32 = switch (t.anchor) {
        .start => 0,
        .middle => line.width / 2,
        .end => line.width,
    };
    for (set.glyphs.items[line.glyph_start..line.glyph_end]) |g| {
        try env.fonts.outlinePath(a, g.font, g.id, t.size, .{ t.x - shift + g.x + g.offset[0], t.y + g.offset[1] }, d);
    }
}

fn dropSvgText(self: *Frame) void {
    var it = self.svg_text.valueIterator();
    while (it.next()) |e| e.arena.deinit();
    self.svg_text.clearRetainingCapacity();
}

/// Blink sizes text in LayoutUnits of 1/64 px, rounding widths up.
fn layoutUnit(v: f32) f32 {
    return @ceil(v * 64) / 64;
}

fn applyTextTransform(arena: std.mem.Allocator, src: []const u8, tt: style.TextTransform) error{OutOfMemory}![]const u8 {
    if (tt == .none or src.len == 0) return src;
    const out = try arena.dupe(u8, src);
    switch (tt) {
        .none => unreachable,
        .uppercase => for (out) |*ch| {
            ch.* = std.ascii.toUpper(ch.*);
        },
        .lowercase => for (out) |*ch| {
            ch.* = std.ascii.toLower(ch.*);
        },
        .capitalize => {
            var word_start = true;
            for (out) |*ch| {
                const c = ch.*;
                if (std.ascii.isAlphanumeric(c)) {
                    if (word_start) {
                        ch.* = std.ascii.toUpper(c);
                        word_start = false;
                    }
                } else {
                    word_start = true;
                }
            }
        },
    }
    return out;
}

fn textLayout(el: *const Element, env: *const Env, width: ?f32) Error!*const text.Layout {
    const c = el.computed;
    const fam = try env.fonts.resolveFamily(c.font, c.weight, env.default_family);
    const s: text.Layout.Style = .{
        .font = try env.fonts.fontStyled(fam, c.weight, c.font_style),
        .size = c.font_size,
        .line_height = c.line_height,
        .letter_spacing = c.letter_spacing,
        .white_space = c.white_space,
    };
    const str = try applyTextTransform(env.arena, el.text, c.text_transform);
    return env.texts.get(env.gpa, env.fonts, str, s, .{
        .width = width,
        .max_lines = c.line_clamp,
        .ellipsis = c.text_overflow == .ellipsis,
        .scale = env.scale,
    });
}

/// Where a box paints: the transform, clip and containing-block widths its ancestors set up.
const Place = struct {
    transform: scene.Transform = .identity,
    clip: ?scene.Bounds = null,
    parent: u32 = no_parent,
    cb_width: f32 = 0,
    abs_cb_width: f32 = 0,
    fixed_cb_width: f32 = 0,
};

/// Paints the tree laid out by `layoutTree`.
pub fn paint(self: *Frame, root: *Element, env: *const Env, sc: *Scene, atlas: scene.Atlas) Error!void {
    self.hits.clearRetainingCapacity();
    self.adopted.clearRetainingCapacity();
    try self.paintElement(root, env, sc, atlas, .{ .cb_width = env.viewport[0], .abs_cb_width = env.viewport[0], .fixed_cb_width = env.viewport[0] }, true);
    for (self.adopted.items) |a| self.hits.items[a[0]].parent = a[1].hit;
    try paintBars(&self.viewport, self.viewport_scrollbar, sc, atlas, env.gpa, self.viewportBounds(), .{}, env.scale);
    // Motion out of sight waits: time moves it all the same once it shows again.
    if (!self.animating and self.motionShows(env.viewport, env.now_ms)) self.animating = true;
}

/// A box its stacking context paints out of tree order: positioned, or a context itself.
const Layered = struct {
    el: *Element,
    parent: *const Element,
    level: i32,
    context: bool,
    /// The clips of its ancestors within the context, outermost first, in the context's space.
    clips: []const Clip,
    cb_width: f32,
    abs_cb_width: f32,
    fixed_cb_width: f32,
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
    const c = el.computed;
    return (c.position != .static and c.z != null) or c.position == .fixed or
        (in_flex_or_grid and c.z != null) or c.opacity < 1 or !c.transform.isIdentity() or c.backdrop_blur > 0;
}

fn stacksItems(c: *const style.Computed) bool {
    return c.display == .flex or c.display == .inline_flex or c.display == .grid or c.display == .inline_grid;
}

fn contentWidth(el: *const Element, cb_width: f32) f32 {
    const c = el.computed;
    return @max(0, el.bounds.w - c.border.left - c.border.right - c.gutter[0] - c.padding.left.of(cb_width) - c.padding.right.of(cb_width));
}

fn paddingBoxWidth(el: *const Element) f32 {
    const c = el.computed;
    return @max(0, el.bounds.w - c.border.left - c.border.right - c.gutter[0]);
}

/// The boxes a context paints by stack level, in tree order: those in its subtree that are
/// not inside a nested context.
fn collectLayers(
    list: *std.ArrayList(Layered),
    arena: std.mem.Allocator,
    el: *Element,
    clips: []const Clip,
    cb_width: f32,
    abs_cb_width: f32,
    fixed_cb_width: f32,
    is_root: bool,
    scale: f32,
) Error!void {
    var inner = clips;
    if (clipOf(el.computed, paintBounds(el, scale), scale)) |cl| {
        const more = try arena.alloc(Clip, clips.len + 1);
        @memcpy(more[0..clips.len], clips);
        more[clips.len] = cl;
        inner = more;
    }
    const c = el.computed;
    const is_fixed_cb = !c.transform.isIdentity() or c.backdrop_blur > 0;
    const el_inner = contentWidth(el, cb_width);
    const el_pad = paddingBoxWidth(el);
    const next_abs = if (c.position != .static or is_fixed_cb or is_root) el_pad else abs_cb_width;
    const next_fixed = if (is_fixed_cb) el_pad else fixed_cb_width;
    const stacks = stacksItems(c);
    var it = el.iterator();
    while (it.next()) |child| {
        if (child.computed.display == .none) continue;
        const context = isContext(child, stacks);
        const level = stackLevel(child, stacks, context);
        const child_cb = switch (child.computed.position) {
            .fixed => next_fixed,
            .absolute => next_abs,
            else => el_inner,
        };
        if (level != 0) try list.append(arena, .{
            .el = child,
            .parent = el,
            .level = level,
            .context = context,
            .clips = inner,
            .cb_width = child_cb,
            .abs_cb_width = next_abs,
            .fixed_cb_width = next_fixed,
        });
        if (!context) try collectLayers(list, arena, child, inner, child_cb, next_abs, next_fixed, false, scale);
    }
}

/// Paints a layered box inside the clips its ancestors set, with the context's transform.
fn paintLayered(self: *Frame, l: Layered, env: *const Env, sc: *Scene, atlas: scene.Atlas, base: Place) Error!void {
    var at = base;
    at.cb_width = l.cb_width;
    at.abs_cb_width = l.abs_cb_width;
    at.fixed_cb_width = l.fixed_cb_width;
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
        const h = el.eventsOf();
        const interactive = h.on_click != null or h.on_mouse_down != null or h.on_mouse_up != null or el.focus != .none;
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

fn localTransformOf(el: *const Element) scene.Transform {
    return transformAt(el.computed.transform, el.bounds, el.computed.transform_origin);
}

/// Transform `t` of a box at `b`, about `origin` in it.
fn transformAt(t: style.Computed.Transform, b: scene.Bounds, origin: [2]style.Length) scene.Transform {
    return (scene.Transform.translate(t.x.of(b.w), t.y.of(b.h))
        .mul(.scale(t.sx, t.sy))
        .mul(.rotate(std.math.degreesToRadians(t.deg))))
        .around(b.x + origin[0].of(b.w), b.y + origin[1].of(b.h));
}

fn unionBounds(a: scene.Bounds, b: scene.Bounds) scene.Bounds {
    if (a.isEmpty()) return b;
    if (b.isEmpty()) return a;
    const x0 = @min(a.x, b.x);
    const y0 = @min(a.y, b.y);
    const x1 = @max(a.x + a.w, b.x + b.w);
    const y1 = @max(a.y + a.h, b.y + b.h);
    return .{ .x = x0, .y = y0, .w = x1 - x0, .h = y1 - y0 };
}

fn canFoldOpacity(el: *const Element) bool {
    var it = el.iterator();
    if (it.next() != null) return false;
    const c = el.computed;
    if (c.backdrop_blur > 0 or c.shadows.len > 0 or c.outline_width > 0 or isScroller(c)) return false;
    return switch (el.kind) {
        .div => c.background.len <= 1 and (c.background.len == 0 or c.background[0] != .svg),
        .icon => c.background.len == 0 and c.border.top == 0 and c.border.right == 0 and c.border.bottom == 0 and c.border.left == 0,
        .text => !c.text_decoration.through and c.background.len == 0 and c.border.top == 0 and c.border.right == 0 and c.border.bottom == 0 and c.border.left == 0,
        .none, .view => false,
    };
}

fn subtreeBounds(el: *const Element, scale: f32) scene.Bounds {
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
            if (child.computed.display == .none) continue;
            var cb = subtreeBounds(child, scale);
            if (!child.computed.transform.isIdentity()) {
                cb = localTransformOf(child).mapBounds(cb);
            }
            bounds = unionBounds(bounds, cb);
        }
    }
    return bounds;
}

fn paintElement(self: *Frame, el: *Element, env: *const Env, sc: *Scene, atlas: scene.Atlas, at: Place, context: bool) Error!void {
    const c = el.computed;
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
    const inverse = here.transform.invert() orelse return;
    // Hidden, it is not there to the pointer or focus, and its children hang from its parent.
    const shown = c.visibility == .visible;
    if (shown) {
        const index: u32 = @intCast(self.hits.items.len);
        try self.hits.append(self.gpa, .{
            .el = el,
            .parent = at.parent,
            .bounds = b,
            .radii = paint_box.radii(c, b.w, b.h).fit(b.w, b.h),
            .inverse = inverse,
            .clip = at.clip,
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
    if (shown) try paint_box.box(sc, gpa, env.arena, atlas, try self.svgTextIn(c, env), b, env.scale);

    if (shown and el.kind == .text and el.text.len > 0) {
        const pl = c.padding.left.of(at.cb_width) + c.border.left;
        const pr = c.padding.right.of(at.cb_width) + c.border.right;
        const pt = c.padding.top.of(at.cb_width) + c.border.top;
        const width = @max(0, el.bounds.w - pl - pr);
        const lines = try textLayout(el, env, width);
        el.lines = lines;
        const @"align": f32 = switch (c.text_align) {
            .center => 0.5,
            .right, .end => 1,
            else => 0,
        };
        try lines.drawAligned(env.fonts, sc, gpa, atlas, .{ el.bounds.x + pl, el.bounds.y + pt }, c.color, width, @"align");
        if (c.text_decoration.any() and lines.lines.items.len > 0) {
            const thick = @max(1, @round(c.font_size / 14 * env.scale)) / env.scale;
            const fam = try env.fonts.resolveFamily(c.font, c.weight, env.default_family);
            const fnt = env.fonts.get(try env.fonts.fontStyled(fam, c.weight, c.font_style));
            const ascent = fnt.ascent * c.font_size / fnt.upem;
            const descent = fnt.descent * c.font_size / fnt.upem;
            for (lines.lines.items) |line| {
                if (line.width <= 0) continue;
                const dx = if (@"align" == 0) 0 else @max(0, width - line.width) * @"align";
                const lx = @round((el.bounds.x + pl + dx) * env.scale) / env.scale;
                const lw = @round(line.width * env.scale) / env.scale;
                const base_y = el.bounds.y + pt + line.baseline;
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

    if (shown and el.kind == .icon) if (el.icon) |ic| {
        const border = paint_box.borderWidths(c, env.scale);
        const pl = c.padding.left.of(at.cb_width) + border.left;
        const pt = c.padding.top.of(at.cb_width) + border.top;
        const content: scene.Bounds = .{
            .x = b.x + pl,
            .y = b.y + pt,
            .w = b.w - pl - c.padding.right.of(at.cb_width) - border.right,
            .h = b.h - pt - c.padding.bottom.of(at.cb_width) - border.bottom,
        };
        // An icon the atlas cannot take is left out, as text glyphs are.
        sc.addIconDashed(gpa, atlas, ic, content, c.color, .{ .array = c.stroke_dasharray, .offset = c.stroke_dashoffset }) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => {},
        };
    };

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
        try collectLayers(&layers, env.arena, el, &.{}, at.cb_width, at.abs_cb_width, at.fixed_cb_width, is_root, env.scale);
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
    if (shown and isScroller(c)) try paintBars(self.scrollOf(el), c.scrollbar, sc, atlas, gpa, b, paint_box.borderWidths(c, env.scale), env.scale);
    try paint_box.outline(sc, gpa, c, b, env.scale);
    if (layered) try sc.popLayer(gpa);
}

/// A container's scrollbars: the track, then the thumb inset from its part and rounded, and
/// arrow buttons where the style has them.
fn paintBars(s: *const Scroll, sb: style.Computed.Scrollbar, sc: *Scene, atlas: scene.Atlas, gpa: std.mem.Allocator, b: scene.Bounds, border: scene.Edges, scale: f32) Error!void {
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

fn arrowMaskKey(side: u32, reach: u32, axis: u1, end: bool) u64 {
    var h = std.hash.Wyhash.init(0xa440_0001);
    h.update(std.mem.asBytes(&[_]u32{ side, reach, axis, @intFromBool(end) }));
    return h.final();
}

/// An arrow button's triangle as Chromium draws it (`NativeThemeFluent::GetArrowRect` and
/// `NativeThemeBase::PathForArrow`), cached as a single mono sprite in the atlas.
fn paintArrow(atlas: scene.Atlas, sc: *Scene, gpa: std.mem.Allocator, button: scene.Bounds, axis: u1, end: bool, color: @FieldType(style.Computed.Scrollbar, "arrow"), pressed: bool, scale: f32) Error!void {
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
    const c = el.computed;
    if (c.position != .static or (in_flex_or_grid and c.z != null)) return @as(i32, c.z orelse 0) * 2 + 1;
    return if (context) 1 else 0;
}

const testing = std.testing;

const null_test_atlas: scene.Atlas = .{ .ptr = undefined, .vtable = &.{
    .get = struct {
        fn f(_: *anyopaque, k: scene.Atlas.Key) ?scene.Atlas.Tile {
            return .{ .kind = k.kind, .texture = 0, .uv = @splat(0), .size = .{ 0, 0 }, .origin = .{ 0, 0 } };
        }
    }.f,
    .insert = struct {
        fn f(_: *anyopaque, k: scene.Atlas.Key, _: scene.Atlas.Bitmap) scene.Atlas.Error!scene.Atlas.Tile {
            return .{ .kind = k.kind, .texture = 0, .uv = @splat(0), .size = .{ 0, 0 }, .origin = .{ 0, 0 } };
        }
    }.f,
} };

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
        .child(ui.text(&b, .{ .class = &.{&chip} }, "Intro"))
        .child(ui.text(&b, .{ .class = &.{&chip}, .key = .of("b") }, "Pointers and references"))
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
    try frame.paint(root, &env, &sc, null_test_atlas);
    const at = frame.hitTest(20, 80).?;
    try testing.expectEqual(drawer, frame.hits.items[at].el);
    // Painted out of tree order, it still bubbles to its parent.
    try testing.expectEqual(root.first.?, frame.hits.items[frame.hits.items[at].parent].el);
    try testing.expectEqual(root.last.?, frame.hits.items[frame.hitTest(70, 20).?].el);
    try testing.expectEqual(bar, frame.hits.items[frame.hitTest(200, 80).?].el);
    try testing.expect(faded_drawer.hit < frame.hitTest(70, 20).?);
}

test "text and icon resolve percentage padding against their containing block width" {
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
        .viewport = .{ 200, 300 },
    };
    const ui = @import("ui.zig");
    var b: ui.Build = .{ .arena = arena.allocator() };
    const pad10 = style.Edges(style.Len).all(.pct(10));
    const root = ui.div(&b, .{ .style = .{ .display = .flex, .flex_direction = .column, .width = .px(200) } })
        .child(ui.text(&b, .{ .style = .{ .padding = pad10, .font = .{ .stack = &.{"Outfit"} }, .font_size = .px(14), .color = .of(.white) } }, "Hi"))
        .child(ui.icon(&b, .{ .style = .{ .padding = pad10, .color = .of(.white) } }, &check, 56));
    var frame: Frame = .init(gpa);
    defer frame.deinit();
    try frame.layoutTree(root, &env);
    var sc: Scene = .{};
    defer sc.deinit(gpa);
    var dummy: u8 = 0;
    const atlas: scene.Atlas = .{ .ptr = &dummy, .vtable = &.{
        .get = struct {
            fn f(_: *anyopaque, k: scene.Atlas.Key) ?scene.Atlas.Tile {
                return .{ .kind = k.kind, .texture = 0, .uv = @splat(0), .size = .{ 16, 16 }, .origin = .{ 0, 0 } };
            }
        }.f,
        .insert = struct {
            fn f(_: *anyopaque, k: scene.Atlas.Key, _: scene.Atlas.Bitmap) scene.Atlas.Error!scene.Atlas.Tile {
                return .{ .kind = k.kind, .texture = 0, .uv = @splat(0), .size = .{ 16, 16 }, .origin = .{ 0, 0 } };
            }
        }.f,
    } };
    try frame.paint(root, &env, &sc, atlas);
    // Both text glyph and icon are offset by 10% of the 200px containing block (20px).
    try testing.expect(sc.mono_sprites.items.len >= 3);
    try testing.expect(sc.mono_sprites.items[0].bounds.x >= 20);
    const icon_sprite = sc.mono_sprites.items[sc.mono_sprites.items.len - 1];
    try testing.expectApproxEqAbs(@as(f32, 20), icon_sprite.bounds.x, 0.5);
}

test "view elements preserve their wrapper key in gid across reorders" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var fonts = try text.Fonts.init(gpa);
    defer fonts.deinit();
    var texts: text.Cache = .{};
    defer texts.deinit(gpa);
    const theme: style.Theme = .{};
    const ui = @import("ui.zig");
    var b: ui.Build = .{ .arena = arena.allocator() };
    const va = ui.div(&b, .{});
    const vb = ui.div(&b, .{});
    const Resolver = struct {
        a: *Element,
        b: *Element,
        fn f(ctx: *anyopaque, id: u64) Error!?*Element {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            return if (id == 1) self.a else self.b;
        }
    };
    var res: Resolver = .{ .a = va, .b = vb };
    const env: Env = .{
        .gpa = gpa,
        .arena = arena.allocator(),
        .theme = &theme,
        .fonts = &fonts,
        .texts = &texts,
        .default_family = undefined,
        .viewport = .{ 200, 100 },
        .views = .{ .ctx = &res, .f = Resolver.f },
    };
    const r1 = ui.div(&b, .{}).child(ui.viewElement(&b, .of("a"), 1)).child(ui.viewElement(&b, .of("b"), 2));
    var frame: Frame = .init(gpa);
    defer frame.deinit();
    try frame.layoutTree(r1, &env);
    const gid_a1 = va.gid;
    const gid_b1 = vb.gid;

    const r2 = ui.div(&b, .{}).child(ui.viewElement(&b, .of("b"), 2)).child(ui.viewElement(&b, .of("a"), 1));
    try frame.layoutTree(r2, &env);
    try testing.expectEqual(gid_a1, va.gid);
    try testing.expectEqual(gid_b1, vb.gid);
    try testing.expect(gid_a1 != gid_b1);
}

test "display none prunes child views and layout nodes" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var fonts = try text.Fonts.init(gpa);
    defer fonts.deinit();
    var texts: text.Cache = .{};
    defer texts.deinit(gpa);
    const theme: style.Theme = .{};
    const ui = @import("ui.zig");
    var b: ui.Build = .{ .arena = arena.allocator() };

    const Probe = struct {
        calls: u32 = 0,
        fn resolve(ctx: *anyopaque, _: u64) Error!?*Element {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.calls += 1;
            return null;
        }
    };
    var probe: Probe = .{};
    const env: Env = .{
        .gpa = gpa,
        .arena = arena.allocator(),
        .theme = &theme,
        .fonts = &fonts,
        .texts = &texts,
        .default_family = undefined,
        .viewport = .{ 200, 100 },
        .views = .{ .ctx = &probe, .f = Probe.resolve },
    };

    const hidden = ui.div(&b, .{ .style = .{ .display = .none } })
        .child(ui.div(&b, .{ .style = .{ .width = .px(50), .height = .px(50) } }))
        .child(ui.viewElement(&b, .none, 42));
    const root = ui.div(&b, .{}).child(hidden);

    var frame: Frame = .init(gpa);
    defer frame.deinit();
    try frame.layoutTree(root, &env);
    try testing.expectEqual(@as(u32, 0), probe.calls);
    try testing.expectEqual(@as(usize, 2), frame.tree.nodeCount());
}

test "leaf opacity folds inline and group opacity uses tight subtree bounds" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var fonts = try text.Fonts.init(gpa);
    defer fonts.deinit();
    const outfit = try fonts.addFamily("Outfit", @import("bundled_fonts").outfit);
    var texts: text.Cache = .{};
    defer texts.deinit(gpa);
    const theme: style.Theme = .{};
    const ui = @import("ui.zig");
    var b: ui.Build = .{ .arena = arena.allocator() };

    const leaf_box = ui.div(&b, .{ .style = .{ .width = .px(40), .height = .px(20), .background = &.{.color(.of(.white))}, .opacity = 0.5 } });
    const zero_box = ui.div(&b, .{ .style = .{ .width = .px(30), .height = .px(20), .background = &.{.color(.of(.white))}, .opacity = 0 } });
    const group = ui.div(&b, .{ .style = .{ .width = .px(50), .height = .px(30), .opacity = 0.5 } })
        .child(ui.div(&b, .{ .style = .{ .width = .px(50), .height = .px(30), .background = &.{.color(.of(.white))} } }))
        .child(ui.div(&b, .{ .style = .{ .width = .px(80), .height = .px(40), .background = &.{.color(.of(.black))} } }));
    const root = ui.div(&b, .{ .style = .{ .display = .flex, .flex_direction = .column } })
        .child(leaf_box)
        .child(zero_box)
        .child(group);

    var frame: Frame = .init(gpa);
    defer frame.deinit();
    const env: Env = .{
        .gpa = gpa,
        .arena = arena.allocator(),
        .theme = &theme,
        .fonts = &fonts,
        .texts = &texts,
        .default_family = outfit,
        .viewport = .{ 800, 600 },
    };
    try frame.layoutTree(root, &env);
    var sc: Scene = .{};
    defer sc.deinit(gpa);
    var dummy: u8 = 0;
    const atlas: scene.Atlas = .{ .ptr = &dummy, .vtable = &.{
        .get = struct {
            fn f(_: *anyopaque, k: scene.Atlas.Key) ?scene.Atlas.Tile {
                return .{ .kind = k.kind, .texture = 0, .uv = @splat(0), .size = .{ 8, 8 }, .origin = .{ 0, 0 } };
            }
        }.f,
        .insert = struct {
            fn f(_: *anyopaque, k: scene.Atlas.Key, _: scene.Atlas.Bitmap) scene.Atlas.Error!scene.Atlas.Tile {
                return .{ .kind = k.kind, .texture = 0, .uv = @splat(0), .size = .{ 8, 8 }, .origin = .{ 0, 0 } };
            }
        }.f,
    } };
    try frame.paint(root, &env, &sc, atlas);
    // Only `group` creates an offscreen layer (index 1); `leaf_box` folded inline and `zero_box` skipped layers + quads.
    try testing.expectEqual(@as(usize, 2), sc.layers.items.len);
    const gb = sc.layers.items[1].bounds;
    try testing.expect(gb.w <= 80 and gb.h <= 70);
    // leaf_box + 2 children inside group = 3 quads (`zero_box` skipped emitting quads while still hit-testable).
    try testing.expectEqual(@as(usize, 3), sc.quads.items.len);
    try testing.expectEqual(zero_box, frame.hits.items[frame.hitTest(10, 25).?].el);
}

test "visual-only hover state update skips layout while scrollbars draw single-sprite arrows" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var fonts = try text.Fonts.init(gpa);
    defer fonts.deinit();
    var texts: text.Cache = .{};
    defer texts.deinit(gpa);
    const theme: style.Theme = .{};
    const ui = @import("ui.zig");
    var b: ui.Build = .{ .arena = arena.allocator() };

    const btn_style: style.Style = .{
        .width = .px(100),
        .height = .px(40),
        .background = &.{.color(.of(.black))},
        .hover = &.{ .background = &.{.color(.of(.white))} },
    };
    const root = ui.div(&b, .{})
        .child(ui.div(&b, .{ .style = btn_style }))
        .child(ui.div(&b, .{ .style = .{ .height = .px(100) } }));

    const HoverState = struct {
        hovered: bool = false,
        version: u64 = 1,
        fn states(ctx: *anyopaque, _: *const Element) style.Style.States {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            return .{ .hover = self.hovered };
        }
    };
    var hs: HoverState = .{};
    var frame: Frame = .init(gpa);
    defer frame.deinit();

    var env: Env = .{
        .gpa = gpa,
        .arena = arena.allocator(),
        .theme = &theme,
        .fonts = &fonts,
        .texts = &texts,
        .default_family = undefined,
        .viewport = .{ 200, 80 },
        .states = .{ .ctx = &hs, .f = HoverState.states },
        .states_version = hs.version,
        .views_version = 1,
    };
    try frame.layoutTree(root, &env);
    const initial_layouts = frame.layouts;

    // Hover changes visual-only background: Tier 2 syncRetained skips `tree.compute`.
    hs.hovered = true;
    hs.version += 1;
    env.states_version = hs.version;
    try frame.layoutTree(root, &env);
    try testing.expectEqual(initial_layouts, frame.layouts);
    try testing.expect(root.first.?.computed.background[0].solid.eql8(.white));

    // Paint viewport scrollbar and verify arrow buttons use single mono sprites (2 arrows -> 2 sprites).
    var sc: Scene = .{};
    defer sc.deinit(gpa);
    var inserts: usize = 0;
    const atlas: scene.Atlas = .{ .ptr = &inserts, .vtable = &.{
        .get = struct {
            fn f(_: *anyopaque, _: scene.Atlas.Key) ?scene.Atlas.Tile {
                return null;
            }
        }.f,
        .insert = struct {
            fn f(ptr: *anyopaque, k: scene.Atlas.Key, bm: scene.Atlas.Bitmap) scene.Atlas.Error!scene.Atlas.Tile {
                const count: *usize = @ptrCast(@alignCast(ptr));
                count.* += 1;
                return .{ .kind = k.kind, .texture = 0, .uv = @splat(0), .size = .{ bm.width, bm.height }, .origin = bm.origin };
            }
        }.f,
    } };
    try frame.paint(root, &env, &sc, atlas);
    try testing.expectEqual(@as(usize, 2), inserts);
    try testing.expectEqual(@as(usize, 2), sc.mono_sprites.items.len);
}

test "inherited property change invalidates descendants even if incremental sync falls back to rebuild" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var fonts = try text.Fonts.init(gpa);
    defer fonts.deinit();
    const outfit = try fonts.addFamily("Outfit", @import("bundled_fonts").outfit);
    var texts: text.Cache = .{};
    defer texts.deinit(gpa);
    const theme: style.Theme = .{};
    const ui = @import("ui.zig");
    var b: ui.Build = .{ .arena = arena.allocator() };

    const parent_style: style.Style = .{
        .color = .of(.black),
        .hover = &.{ .color = .of(.white) },
    };
    const view_a = ui.div(&b, .{});
    const view_b = ui.div(&b, .{});
    const view_el = ui.viewElement(&b, .none, 1);
    const leaf_txt = ui.text(&b, .{}, "Hi");
    const middle = ui.div(&b, .{}).child(leaf_txt);
    const root = ui.div(&b, .{ .style = parent_style }).child(view_el).child(middle);

    const State = struct {
        hovered: bool = false,
        active_view: *Element,
        fn states(ctx: *anyopaque, _: *const Element) style.Style.States {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            return .{ .hover = self.hovered };
        }
        fn resolveView(ctx: *anyopaque, _: u64) Error!?*Element {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            return self.active_view;
        }
    };
    var st: State = .{ .active_view = view_a };
    var frame: Frame = .init(gpa);
    defer frame.deinit();
    var env: Env = .{
        .gpa = gpa,
        .arena = arena.allocator(),
        .theme = &theme,
        .fonts = &fonts,
        .texts = &texts,
        .default_family = outfit,
        .viewport = .{ 200, 100 },
        .states = .{ .ctx = &st, .f = State.states },
        .states_version = 1,
        .views = .{ .ctx = &st, .f = State.resolveView },
        .views_version = 1,
    };
    try frame.layoutTree(root, &env);
    try testing.expect(leaf_txt.computed.color.eql8(.black));
    const initial_layouts = frame.layouts;

    // Hover changes root's inherited color AND child 0's view swaps simultaneously:
    // syncRetained updates root's cached own_inh_hash before aborting at child 0 and
    // falling back to Tier 3 styleTree, which must still invalidate middle and leaf_txt.
    st.hovered = true;
    st.active_view = view_b;
    env.states_version = 2;
    env.views_version = 2;
    try frame.layoutTree(root, &env);
    try testing.expect(frame.layouts > initial_layouts);
    try testing.expect(leaf_txt.computed.color.eql8(.white));
}

test "rem units, text_transform, font_style, text_decoration, and theme viewport scrollbars work end to end" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var fonts = try text.Fonts.init(gpa);
    defer fonts.deinit();
    const outfit = try fonts.addFamily("Outfit", @import("bundled_fonts").outfit);
    var texts: text.Cache = .{};
    defer texts.deinit(gpa);

    const theme: style.Theme = .{
        .viewport_scrollbar = .{
            .size = 12,
            .track = .hex("#111111"),
            .thumb = .hex("#aaaaaa"),
            .thumb_inset = 2,
            .thumb_radius = 4,
            .buttons = 10,
            .arrow = .hex("#ffffff"),
        },
    };
    const ui = @import("ui.zig");
    var b: ui.Build = .{ .arena = arena.allocator() };

    const txt = ui.text(&b, .{ .style = .{
        .font_style = .italic,
        .text_decoration = .{ .under = true, .through = true },
        .text_transform = .uppercase,
        .width = .rem(5),
    } }, "hello world");
    const root = ui.div(&b, .{ .style = .{ .font_size = .px(20), .height = .px(300) } }).child(txt);

    var frame: Frame = .init(gpa);
    defer frame.deinit();
    const env: Env = .{
        .gpa = gpa,
        .arena = arena.allocator(),
        .theme = &theme,
        .fonts = &fonts,
        .texts = &texts,
        .default_family = outfit,
        .viewport = .{ 200, 100 },
    };
    try frame.layoutTree(root, &env);
    try testing.expectEqual(@as(f32, 100), txt.bounds.w);
    try testing.expectEqual(@as(f32, 12), frame.viewport_scrollbar.size);

    var sc: Scene = .{};
    defer sc.deinit(gpa);
    const atlas: scene.Atlas = .{ .ptr = undefined, .vtable = &.{
        .get = struct {
            fn f(_: *anyopaque, k: scene.Atlas.Key) ?scene.Atlas.Tile {
                return .{ .kind = k.kind, .texture = 0, .uv = @splat(0), .size = .{ 4, 4 }, .origin = .{ 0, 0 } };
            }
        }.f,
        .insert = struct {
            fn f(_: *anyopaque, k: scene.Atlas.Key, _: scene.Atlas.Bitmap) scene.Atlas.Error!scene.Atlas.Tile {
                return .{ .kind = k.kind, .texture = 0, .uv = @splat(0), .size = .{ 4, 4 }, .origin = .{ 0, 0 } };
            }
        }.f,
    } };
    try frame.paint(root, &env, &sc, atlas);
    try testing.expectEqualStrings("HELLO WORLD", txt.lines.?.text.items);
    // 2 quads per wrapped line (underline + line_through) + viewport scrollbar track & thumb (2 quads).
    try testing.expectEqual(txt.lines.?.lines.items.len * 2 + 2, sc.quads.items.len);
    // 11 glyphs (mock atlas returns non-null tiles for all glyphs) + 2 scrollbar arrow sprites.
    try testing.expectEqual(@as(usize, 13), sc.mono_sprites.items.len);
}

test "SVG text draws as its glyphs' outlines, made once per image" {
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
    var frame: Frame = .init(gpa);
    defer frame.deinit();
    const doc = try scene.svg.parseDocument(arena.allocator(),
        \\<svg xmlns='http://www.w3.org/2000/svg' width='80' height='40'>
        \\<rect width='4' height='4'/><text x='40' y='30' font-family="'Outfit', sans-serif" font-size='20' text-anchor='middle'>ll</text>
        \\</svg>
    );
    const out = try frame.svgWithText(&doc, &env);
    try testing.expect(!out.hasText());
    try testing.expectEqual(@as(usize, 2), out.parts.len);
    try testing.expectEqualStrings(doc.parts[0].d, out.parts[0].d);
    // Two `l`s stand on the baseline at 30, centered on 40.
    var path: scene.Path = .{};
    defer path.deinit(gpa);
    try scene.svg.parse(gpa, out.parts[1].d, &path);
    var lo: [2]f32 = .{ std.math.inf(f32), std.math.inf(f32) };
    var hi: [2]f32 = .{ -std.math.inf(f32), -std.math.inf(f32) };
    for (path.points.items) |pt| for (0..2) |i| {
        lo[i] = @min(lo[i], pt[i]);
        hi[i] = @max(hi[i], pt[i]);
    };
    try testing.expect(@abs(hi[1] - 30) < 0.5);
    try testing.expect(lo[0] > 30 and hi[0] < 50 and @abs((lo[0] + hi[0]) / 2 - 40) < 2);
    try testing.expectEqual(out, try frame.svgWithText(&doc, &env));
    // A box with the image as its background paints the outlines.
    const c: style.Computed = .{ .background = &.{.{ .svg = &doc }} };
    const shown = try frame.svgTextIn(&c, &env);
    try testing.expectEqual(out, shown.background[0].svg);
}

test "boxes styled alike share one computed style; scroll containers keep their own" {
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
    const chip: style.Style = .{ .padding = .all(.px(4)) };
    // Own styles made separately, with the same values behind different pointers.
    var stops_a = [_]style.Paint{.color(.hex("#102030"))};
    var stops_b = [_]style.Paint{.color(.hex("#102030"))};
    var stops_c = [_]style.Paint{.color(.hex("#102031"))};
    const a = ui.div(&b, .{ .class = &.{&chip}, .style = .{ .background = &stops_a, .height = .px(10) } });
    const same = ui.div(&b, .{ .class = &.{&chip}, .style = .{ .background = &stops_b, .height = .px(10) } });
    const other = ui.div(&b, .{ .class = &.{&chip}, .style = .{ .background = &stops_c, .height = .px(10) } });
    const s1 = ui.div(&b, .{ .style = .{ .overflow = .auto, .height = .px(20) } });
    const s2 = ui.div(&b, .{ .style = .{ .overflow = .auto, .height = .px(20) } });
    const root = ui.div(&b, .{}).child(a).child(same).child(other).child(s1).child(s2);
    var frame: Frame = .init(gpa);
    defer frame.deinit();
    try frame.layoutTree(root, &env);
    try testing.expectEqual(a.computed, same.computed);
    try testing.expect(a.computed != other.computed);
    try testing.expect(other.computed.background[0].solid.eql8(.hex("#102031")));
    try testing.expect(s1.computed != s2.computed);
    // Restyled on a new render, alike boxes take the styles already made.
    const allocs = frame.style_allocs;
    var b2: ui.Build = .{ .arena = arena.allocator() };
    const again = ui.div(&b2, .{ .class = &.{&chip}, .style = .{ .background = &stops_b, .height = .px(10) } });
    const root2 = ui.div(&b2, .{}).child(again);
    try frame.layoutTree(root2, &env);
    try testing.expectEqual(a.computed, again.computed);
    // The root's style is the old root's too: nothing new is computed.
    try testing.expectEqual(allocs, frame.style_allocs);
}
