//! One frame of an element tree: styles computed down the tree, a layout tree built from them
//! and laid out (text measured through the text cache), bounds made absolute, then painted
//! into the scene in CSS paint order, recording where each box can be hit. The hit records
//! point into the tree, so the frame arena lives until the next `layoutTree`.
//!
//! The frame holds the state and picks each frame's pass (`Pass`); the work is in
//! `styling.zig` (computed styles and their caches), `in_motion.zig` (transitions,
//! animations, leaving boxes), `scrolling.zig` (scroll containers and the viewport),
//! `text_boxes.zig`, `svg_outlines.zig` and `paint_tree.zig` (paint order and hit testing).

const std = @import("std");
const scene = @import("scene");
const text = @import("text");
const style = @import("style");
const Length = style.Length;
const layout = @import("layout");
const Element = @import("Element.zig");
const events = @import("events.zig");
const Scroll = @import("Scroll.zig");
const Virtual = @import("Virtual.zig");
const Transitions = @import("Transitions.zig");
const Animations = @import("Animations.zig");
const Popups = @import("Popups.zig");
const Canvas = @import("Canvas.zig");
const Presence = @import("Presence.zig");
const Scene = scene.Scene;
const styling = @import("styling.zig");
const in_motion = @import("in_motion.zig");
const scrolling = @import("scrolling.zig");
const TextInput = @import("TextInput.zig");
const svg_outlines = @import("svg_outlines.zig");
const paint_tree = @import("paint_tree.zig");
const text_boxes = @import("text_boxes.zig");

const CachedStyle = styling.CachedStyle;
const syncRetained = styling.syncRetained;
const styleTree = styling.styleTree;
const dropUnseenStyles = styling.dropUnseenStyles;
const outgrown = styling.outgrown;

const Held = in_motion.Held;
const MotionSite = in_motion.MotionSite;
const motion = in_motion.motion;
const beginMotion = in_motion.beginMotion;
const pruneMotion = in_motion.pruneMotion;
const moveOnly = in_motion.moveOnly;

const Kept = scrolling.Kept;
const Scroller = scrolling.Scroller;
pub const default_viewport_scrollbar = scrolling.default_viewport_scrollbar;
pub const onViewportBar = scrolling.onViewportBar;
pub const viewportBounds = scrolling.viewportBounds;
pub const Align = scrolling.Align;
pub const scrollIntoView = scrolling.scrollIntoView;
pub const scrollToShow = scrolling.scrollToShow;
pub const scrollOf = scrolling.scrollOf;
pub const isScroller = scrolling.isScroller;
const dropUnseenScrollers = scrolling.dropUnseenScrollers;
const touchScrollers = scrolling.touchScrollers;
const runLayoutPasses = scrolling.runLayoutPasses;
const settleTexts = scrolling.settleTexts;
const viewportClient = scrolling.viewportClient;

const SvgText = svg_outlines.SvgText;
const svgTextIn = svg_outlines.svgTextIn;
const svgWithText = svg_outlines.svgWithText;
const dropSvgText = svg_outlines.dropSvgText;

pub const paint = paint_tree.paint;
pub const windowRegion = paint_tree.windowRegion;
pub const hitTest = paint_tree.hitTest;
pub const pointerParent = paint_tree.pointerParent;
pub const regionAt = Canvas.regionAt;
pub const localTransformOf = paint_tree.localTransformOf;
const roundedContains = paint_tree.roundedContains;

const Frame = @This();

gpa: std.mem.Allocator,
tree: layout.Tree,
/// The tree before the last full pass, for the layouts of the boxes that stay as they were.
was_tree: layout.Tree,
/// The last layout, while it is whole: its root, and what else it was made with.
laid: ?struct { root: layout.NodeId, scale: f32, families: usize } = null,
/// The painted boxes, in paint order: the last one containing a point is on top.
hits: std.ArrayList(Hit) = .empty,
/// The clips with a shape that `hits` are in, and their polygons' points.
shapes: std.ArrayList(HitShape) = .empty,
shape_points: std.ArrayList([2]f32) = .empty,
/// The parts of canvases their drawings numbered, in paint order, and their outlines.
regions: std.ArrayList(Canvas.Region) = .empty,
region_lines: scene.Path.Polylines = .{},
next_order: u32 = 0,
/// Scroll positions of the containers without a handle of their own, by global id; dropped
/// when a layout no longer has the container.
scrolls: std.AutoHashMapUnmanaged(u64, Kept) = .empty,
/// This frame's scroll containers, in tree order.
scrollers: std.ArrayList(Scroller) = .empty,
/// This frame's boxes with `on_resize`, and the content box size each was last told, by
/// global id.
observed: std.ArrayList(scrolling.Observed) = .empty,
sizes: std.AutoHashMapUnmanaged(u64, [2]f32) = .empty,
/// Computed styles and text measures, kept across frames until the theme, viewport or scale changes
/// or `style_allocs` reaches its limit.
style_arena: std.heap.ArenaAllocator,
cached_styles: std.AutoHashMapUnmanaged(*const Element, CachedStyle) = .empty,
/// Computed styles by what they are computed from (see `computeShared`), so boxes rendered
/// again or alike share one; they live in `style_arena` and go with it.
shared_styles: std.AutoHashMapUnmanaged(u128, styling.Shared) = .empty,
/// Each class's deep hash, for this pass: within one, a class's memory holds the same class.
class_hashes: std.AutoHashMapUnmanaged(*const style.Style, u128) = .empty,
/// The pass's `Env` while `layoutTree` runs, for the presence hooks.
env: ?*const Env = null,
layouts: u32 = 0,
visit_gen: u32 = 0,
/// A smooth scroll, a transition or an animation is under way where it shows: draw another
/// frame.
animating: bool = false,
/// The inputs whose caret moved since `on_caret` last heard, and whether an overlay is placed by
/// one.
carets: std.ArrayList(*const Element) = .empty,
follows_caret: bool = false,
/// When a frame is next due though nothing animates, as bars that hide when idle start to
/// fade; null when none is.
wake_ms: ?i64 = null,
/// A list scrolled past the rows it built, whose view the frame asked to render again: lay
/// out again before painting.
again: bool = false,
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
/// What the root inherits.
base: style.Computed = .{},
/// The window's size at the last layout, the viewport's bounds.
viewport_size: [2]f32 = .{ 0, 0 },
/// Hit entries painted out of tree order, whose parent entry is known once the frame is done.
adopted: std.ArrayList(struct { u32, *const Element }) = .empty,
/// The overlays the last paint reached, in tree order, painted in it after the rest; and
/// their hit entries, for dismissing them.
overlays: std.ArrayList(struct { *Element, *const Element }) = .empty,
overlay_hits: std.ArrayList(u32) = .empty,
/// Those of them painted in windows of their own.
popups: Popups = .{},
screen: ?Popups.Screen = null,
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
/// Whether this pass styled a view's new tree in place of its last, the rest of the frame kept.
restyled_view: bool = false,
in_leaver: bool = false,
/// While styling inside a hovered `group` box: what `group_hover` matches.
in_group: bool = false,
style_allocs: usize = 0,
/// Layout nodes after the last full styling pass: views styled again since leave their old
/// nodes behind, and past twice this many the next pass starts over.
full_nodes: usize = 0,
pointer: ?[2]f32 = null,
/// An overlay goes with the pointer: its moves need new frames.
follows_pointer: bool = false,
/// While the copy of a dragged box paints, which is not there to the pointer.
ghosting: bool = false,
/// Counts the style arena's resets, after which a style's memory may hold another style.
style_resets: u32 = 0,
/// SVG images with their text made into outlines, by image.
svg_text: std.AutoHashMapUnmanaged(*const scene.Svg, SvgText) = .empty,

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
    /// The innermost clip with a shape of its own, in `shapes`: a clip path, or rounded or
    /// turned overflow.
    shape: u32 = no_shape,
    /// A text box's lines: their top-left in the box's coordinates and the width they align
    /// in; null for other boxes and turned text.
    text_at: ?[3]f32 = null,

    /// The point, in window coordinates, in the box's own coordinates.
    pub fn local(self: Hit, x: f32, y: f32) [2]f32 {
        return self.inverse.apply(x, y);
    }

    /// Whether the point is on the box, before clips with a shape: see `Frame.onHit`.
    pub fn contains(self: Hit, x: f32, y: f32) bool {
        if (self.clip) |cl| if (x < cl.x or y < cl.y or x >= cl.x + cl.w or y >= cl.y + cl.h) return false;
        const p = self.local(x, y);
        return roundedContains(self.bounds, self.radii, p[0], p[1]);
    }
};

/// A clip that is not a rectangle in the window.
pub const HitShape = struct {
    inverse: scene.Transform,
    kind: union(enum) {
        box: struct { bounds: scene.Bounds, radii: scene.Corners },
        ellipse: struct { center: [2]f32, r: [2]f32 },
        /// Its first point in `shape_points` and how many.
        polygon: [2]u32,
    },
    /// The next one out.
    parent: u32,
};

pub const no_shape = std.math.maxInt(u32);

/// Whether the point is on box `h` where its clips let it show.
pub fn onHit(self: *const Frame, h: Hit, x: f32, y: f32) bool {
    if (!h.contains(x, y)) return false;
    var i = h.shape;
    while (i != no_shape) {
        const s = self.shapes.items[i];
        const p = s.inverse.apply(x, y);
        const inside = switch (s.kind) {
            .box => |b| roundedContains(b.bounds, b.radii, p[0], p[1]),
            .ellipse => |e| e.r[0] > 0 and e.r[1] > 0 and blk: {
                const dx = (p[0] - e.center[0]) / e.r[0];
                const dy = (p[1] - e.center[1]) / e.r[1];
                break :blk dx * dx + dy * dy <= 1;
            },
            .polygon => |span| inPolygon(self.shape_points.items[span[0]..][0..span[1]], p),
        };
        if (!inside) return false;
        i = s.parent;
    }
    return true;
}

/// By the nonzero rule, as clip paths fill.
fn inPolygon(pts: []const [2]f32, p: [2]f32) bool {
    if (pts.len < 3) return false;
    var winding: i32 = 0;
    var a = pts[pts.len - 1];
    for (pts) |b| {
        const side = (b[0] - a[0]) * (p[1] - a[1]) - (b[1] - a[1]) * (p[0] - a[0]);
        if (a[1] <= p[1] and b[1] > p[1] and side > 0) winding += 1;
        if (a[1] > p[1] and b[1] <= p[1] and side < 0) winding -= 1;
        a = b;
    }
    return winding != 0;
}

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
    caret: Caret = .{},
    /// What is around the window; null where overlays cannot leave it.
    screen: ?Popups.Screen = null,
    /// Where the pointer is, for overlays that go with it.
    pointer: ?[2]f32 = null,
    /// The box being dragged, to show a copy of.
    ghost: ?Ghost = null,
    /// The window's text selection, painted behind the text it covers.
    selection: ?*const @import("selecting.zig").Highlight = null,
    /// The frame's, for `rem`: known once the root has its style.
    root_font_size: *const f32 = &@as(f32, 16),

    /// A length that has no reference size, in an element with the font size `em`.
    pub fn pixels(env: *const Env, l: style.Len, em: f32) f32 {
        return style.Computed.pixels(l, em, .{ .theme = env.theme, .arena = env.arena, .viewport = env.viewport, .root_font_size = env.root_font_size.*, .scale = env.scale });
    }
};

/// The input that has focus, by global id (0 for none), and whether its caret shows now.
pub const Caret = struct { gid: u64 = 0, on: bool = true };

pub const Ghost = struct {
    gid: u64,
    /// Where the box was when it was picked up, in the coordinates of what it is in.
    from: [2]f32,
    /// From there to the window, where the pointer has taken it.
    transform: scene.Transform,
};

/// Resolves view elements to their views' roots, rendering the views that changed; null for
/// a view that no longer exists.
pub const Views = struct {
    ctx: *anyopaque,
    f: *const fn (ctx: *anyopaque, id: u64) Error!?*Element,
    /// The last tree of a view that only boxes that leave still show; null for others, which
    /// may be gone, or placed anew elsewhere.
    left: ?*const fn (ctx: *anyopaque, id: u64) ?*Element = null,
    /// Keeps the memory of a view's current tree past its next render, for boxes that leave.
    hold: ?*const fn (ctx: *anyopaque, id: u64) ?Presence.Hold = null,
    /// Asks a view to render again before the next layout.
    invalidate: ?*const fn (ctx: *anyopaque, id: u64) void = null,
};

/// The interaction states (hover, active, focus) of an element, by its global id and focus.
pub const States = struct {
    ctx: *anyopaque,
    f: *const fn (ctx: *anyopaque, el: *const Element) style.Style.States,
};

pub fn init(gpa: std.mem.Allocator) Frame {
    var tree: layout.Tree = .init(gpa);
    tree.strut = text_boxes.strut;
    return .{ .gpa = gpa, .tree = tree, .was_tree = tree, .style_arena = .init(gpa) };
}

/// Lets go of the parents of boxes that can leave which went with a view's last tree: the ones
/// kept were not arranged again, so the tree says which are still there.
fn pruneLeft(self: *Frame, root: *const Element) void {
    var it = self.presence.parents.valueIterator();
    while (it.next()) |p| {
        if (p.seen != self.visit_gen) break;
    } else return;
    self.markParents(root);
    self.presence.prune(self.gpa, self.visit_gen);
}

fn markParents(self: *Frame, el: *const Element) void {
    if (self.presence.parents.getPtr(el.gid)) |p| p.seen = self.visit_gen;
    if (el.kind == .view) return if (el.data.view.resolved) |r| self.markParents(r);
    if (el.shown) |list| {
        for (list.*) |c| self.markParents(c);
        return;
    }
    var c = el.first;
    while (c) |e| : (c = e.next) self.markParents(e);
}

pub fn deinit(self: *Frame) void {
    self.hits.deinit(self.gpa);
    self.shapes.deinit(self.gpa);
    self.regions.deinit(self.gpa);
    self.carets.deinit(self.gpa);
    self.region_lines.deinit(self.gpa);
    self.shape_points.deinit(self.gpa);
    self.scrolls.deinit(self.gpa);
    self.scrollers.deinit(self.gpa);
    self.observed.deinit(self.gpa);
    self.sizes.deinit(self.gpa);
    self.adopted.deinit(self.gpa);
    self.overlays.deinit(self.gpa);
    self.overlay_hits.deinit(self.gpa);
    self.popups.deinit(self.gpa);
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
    self.tree.deinit();
    self.was_tree.deinit();
}

/// Drops what points into the last tree, whose memory is going: input finds nothing until
/// the next paint, and the next layout starts afresh.
pub fn forgetTree(self: *Frame) void {
    self.hits.clearRetainingCapacity();
    self.shapes.clearRetainingCapacity();
    self.shape_points.clearRetainingCapacity();
    self.overlay_hits.clearRetainingCapacity();
    self.popups.len = 0;
    self.observed.clearRetainingCapacity();
    self.scrollers.clearRetainingCapacity();
    self.moving.clearRetainingCapacity();
    self.moving_sites.clearRetainingCapacity();
    self.tree_valid = false;
    self.laid = null;
}

/// Styles and text kept in `style_arena` before a full pass starts it afresh: styles stay
/// shared across frames, and views that render again do not grow it without bound.
const style_alloc_limit = 4096;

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

/// Keeps bars that hide when idle showing while their content moves, and frames coming while
/// they fade.
/// Measures the rows a list built, from where each next one starts, and keeps the row at the
/// top of the box where it was if rows above it turned out taller or shorter than taken.
fn measureRows(self: *Frame, el: *const Element, v: *Virtual, s: *Scroll) void {
    const a = v.axis;
    // A spacer, the rows or the groups they are in, a spacer: anything else is a tree the view
    // has not built for these.
    const grouped = v.sections.items.len > 0;
    var lead = el.first orelse return;
    if (v.head != null) {
        const box = self.tree.rect(lead.node);
        v.head = if (a == 1) box.h else box.w;
        lead = lead.next orelse return;
    }
    if (kidsOf(el) - @intFromBool(v.head != null) != if (grouped) v.sections.items.len + 2 else v.end - v.first + 2) return;
    const box = self.tree.rect(lead.node);
    v.room = if (a == 1) box.w else box.h;
    v.lead = if (a == 1) box.y - el.computed.border.top else box.x - el.computed.border.left;
    if (grouped) {
        var kid = lead.next;
        for (v.sections.items) |g| {
            const sec = kid.?;
            kid = sec.next;
            if (sec.kind == .view or kidsOf(sec) != g.end - g.first + 3) return;
            self.measureRun(sec.first.?, g.header, g.header + 1, v);
            self.measureRun(sec.first.?.next.?.next.?, g.first, g.end, v);
        }
    } else self.measureRun(lead.next.?, v.first, v.end, v);
    const moved = v.reanchor(s.offset[a] - v.lead);
    if (moved != 0) s.shift(a, moved);
}

/// Measures rows `first` to `end`, `kid` being the first: each is as tall as from its top to
/// what comes next, margins and all.
fn measureRun(self: *const Frame, kid: *const Element, first: u32, end: u32, v: *Virtual) void {
    var at = kid;
    for (first..end) |i| {
        const next = at.next orelse return;
        const y = [2]f32{ self.startOf(at, v.axis) orelse return, self.startOf(next, v.axis) orelse return };
        _ = v.measure(@intCast(i), @max(0, y[1] - y[0]));
        at = next;
    }
}

fn startOf(self: *const Frame, el: *const Element, axis: u1) ?f32 {
    const kid = if (el.kind == .view) el.data.view.resolved orelse return null else el;
    const r = self.tree.rect(kid.node);
    return if (axis == 1) r.y else r.x;
}

fn kidsOf(el: *const Element) usize {
    var n: usize = 0;
    var kid = el.first;
    while (kid) |c| : (kid = c.next) n += 1;
    return n;
}

fn timeBars(self: *Frame, s: *Scroll, now_ms: i64) void {
    // Where it starts is not a scroll, as when it starts at the end.
    const moved = s.told != null and (s.offset[0] != s.seen[0] or s.offset[1] != s.seen[1]);
    if (moved or s.pressed != null) s.awake_ms = now_ms;
    s.seen = s.offset;
    if (!s.bars[0] and !s.bars[1]) return;
    const t = now_ms - s.awake_ms;
    if (t < Scroll.hold_ms) {
        const at = s.awake_ms + Scroll.hold_ms;
        self.wake_ms = if (self.wake_ms) |w| @min(w, at) else at;
    } else if (t < Scroll.hold_ms + Scroll.fade_ms) self.animating = true;
}

/// Styles and lays out the tree under `root`, which fills the viewport.
pub fn layoutTree(self: *Frame, root: *Element, env: *const Env) Error!void {
    self.env = env;
    defer self.env = null;
    self.base.color = env.theme.named.get(.text);

    self.hits.clearRetainingCapacity();
    self.shapes.clearRetainingCapacity();
    self.shape_points.clearRetainingCapacity();
    self.next_order = 0;
    self.animating = false;
    self.wake_ms = null;
    self.again = false;
    self.follows_pointer = false;
    self.follows_caret = false;
    std.mem.swap(std.ArrayList(*const Element), &self.moving, &self.was_moving);
    std.mem.swap(std.ArrayList(MotionSite), &self.moving_sites, &self.was_moving_sites);
    self.moving.clearRetainingCapacity();
    self.moving_sites.clearRetainingCapacity();
    self.moving_layout = false;
    self.scale = env.scale;
    self.pointer = env.pointer;
    self.visit_gen +%= 1;
    const room = if (env.screen) |s| s.size else null;
    if (!std.meta.eql(room, if (self.screen) |s| s.size else null)) self.tree_valid = false;
    self.screen = env.screen;
    const was_valid = self.tree_valid;
    self.tree_valid = false;
    const laid = self.laid;
    self.laid = null;
    self.class_hashes.clearRetainingCapacity();
    self.animations.epoch = env.theme_version ^ (@as(u64, self.style_resets) << 40);
    self.transitions.epoch = self.animations.epoch;

    const same_context = self.last_theme == env.theme and self.last_theme_version == env.theme_version and self.last_viewport[0] == env.viewport[0] and self.last_viewport[1] == env.viewport[1] and self.last_scale == env.scale;
    const can_retain = was_valid and self.last_root == root and root.styled and same_context and self.style_allocs < style_alloc_limit;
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
        self.in_group = false;
        self.restyled_view = false;
        if (try self.syncRetained(root, null, 0, env, .none, 0, &layout_dirty) == .ok) {
            self.pruneMotion();
            if (self.restyled_view) self.pruneLeft(root);
            self.dropUnseenScrollers();
            try self.touchScrollers();
            if (layout_dirty) try self.runLayoutPasses(root);
            did_layout = true;
            self.pass = .retained;
        } else self.gave_way += 1;
    }
    if (!did_layout) {
        self.pass = .full;
        // What a pass given up on noted as moving is noted again.
        self.moving.clearRetainingCapacity();
        self.moving_sites.clearRetainingCapacity();
        self.moving_layout = false;
        if (!same_context or self.style_allocs >= style_alloc_limit) {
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
        self.observed.clearRetainingCapacity();
        std.mem.swap(layout.Tree, &self.tree, &self.was_tree);
        self.tree.reset();
        self.beginMotion();
        self.presence.begin();
        self.view_now = env.root_view;
        self.in_leaver = false;
        self.in_group = false;
        _ = try self.styleTree(root, null, 0, env, .none, 0, false);
        self.dropUnseenStyles();
        self.pruneMotion();
        self.presence.prune(self.gpa, self.visit_gen);
        self.viewport_size = env.viewport;
        self.full_nodes = self.tree.nodeCount();
        if (laid) |l| if (l.scale == env.scale and l.families == env.fonts.families.items.len) try self.tree.keep(&self.was_tree, l.root, root.node);
        try self.runLayoutPasses(root);
    }

    try self.settleTexts(root);
    self.passes.getPtr(self.pass).* += 1;
    if (self.moving_layout or self.presence.leaving > 0) self.animating = true;
    {
        const v = &self.viewport;
        const far = self.tree.reachOf(root.node);
        v.client = self.viewportClient();
        v.max = .{ scrolling.past(far[0], v.client[0]), scrolling.past(far[1], v.client[1]) };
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
        const content = try scrolling.contentOf(self, el);
        const at_end = [2]bool{ s.offset[0] >= s.max[0] - 0.5, s.offset[1] >= s.max[1] - 0.5 };
        s.max = .{
            if (c.overflow_x.scrolls()) scrolling.past(content[0], s.client[0]) else 0,
            if (c.overflow_y.scrolls()) scrolling.past(content[1], s.client[1]) else 0,
        };
        if (s.virtual) |v| self.measureRows(el, v, s);
        if (s.stick_end and !s.moving() and s.pressed == null) {
            for (0..2) |i| if (at_end[i]) {
                s.offset[i] = s.max[i];
            };
        }
        s.clamp();
        if (s.step(env.now_ms)) self.animating = true;
        s.clamp();
        if (el.kind == .input and el.data.input.multiline) try TextInput.arrange(self, el, env, s, self.tree.contentBox(el.node));
        if (c.scrollbar.auto_hide) self.timeBars(s, env.now_ms);
        if (s.virtual) |v| if (!v.covers(s.offset[v.axis] - v.lead, s.client[v.axis]) or v.rewraps()) {
            if (env.views) |vs| if (vs.invalidate) |f| {
                f(vs.ctx, v.view);
                self.again = true;
            };
        };
    }
    var it = self.scrolls.iterator();
    while (it.next()) |e| if (e.value_ptr.seen != self.visit_gen) {
        self.scrolls.removeByPtr(e.key_ptr);
    };
    const o = self.viewport.offset;
    const off: [2]f32 = .{ @round(o[0] * env.scale) / env.scale, @round(o[1] * env.scale) / env.scale };
    const window_box: scene.Bounds = .{ .x = 0, .y = 0, .w = env.viewport[0], .h = env.viewport[1] };
    const port: scene.Bounds = .{ .x = 0, .y = 0, .w = self.viewport.client[0], .h = self.viewport.client[1] };
    self.place(root, .{ -off[0], -off[1] }, .{ 0, 0 }, .{ .parent = window_box, .inner = window_box, .port = port, .width = port.w }, env);

    self.laid = .{ .root = root.node, .scale = env.scale, .families = env.fonts.families.items.len };
    self.last_root = root;
    self.last_theme = env.theme;
    self.last_theme_version = env.theme_version;
    self.last_viewport = env.viewport;
    self.last_scale = env.scale;
    self.last_states_version = env.states_version;
    self.last_views_version = env.views_version;
    self.tree_valid = true;
}

/// After a paint: tells boxes that scrolled, boxes laid out at a new size, and boxes whose
/// transitions and animations ended, in that order; whether a handler ran.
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
    if (self.tellResized()) ran = true;
    for (self.carets.items) |el| {
        const f = el.data.input.field;
        const r = f.selection();
        const at = f.place();
        var e: events.CaretEvent = .{ .start = r[0], .end = r[1], .head = f.head, .line = at.line, .column = at.column, .bounds = f.view.caret orelse el.bounds };
        el.eventsOf().on_caret.?.call(&e);
        ran = true;
    }
    self.carets.clearRetainingCapacity();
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

fn tellResized(self: *Frame) bool {
    var ran = false;
    for (self.observed.items) |o| {
        const el = o.el;
        if (el.computed.display == .none) continue;
        const size = self.tree.contentBox(el.node);
        const e = self.sizes.getOrPut(self.gpa, el.gid) catch continue;
        if (e.found_existing and e.value_ptr[0] == size[0] and e.value_ptr[1] == size[1]) continue;
        e.value_ptr.* = size;
        if (el.disabled) continue;
        if (el.eventsOf().on_resize) |h| {
            var ev: events.ResizeEvent = .{ .size = size };
            h.call(&ev);
            ran = true;
        }
    }
    // Forget boxes gone from the tree, now and then.
    if (self.sizes.count() > 2 * self.observed.items.len + 16) {
        var it = self.sizes.iterator();
        while (it.next()) |kv| {
            const kept = for (self.observed.items) |o| {
                if (o.el.gid == kv.key_ptr.*) break true;
            } else false;
            if (!kept) self.sizes.removeByPtr(kv.key_ptr);
        }
    }
    return ran;
}

/// The handlers of the box `gid`, unless it is disabled. Motion may end as its box hides,
/// which leaves it out of the painted ones.
fn handlersOf(self: *const Frame, gid: u64) ?*const Element.Handlers {
    const el = for (self.hits.items) |h| {
        if (h.el.gid == gid) break h.el;
    } else boxIn(self.last_root orelse return null, gid) orelse return null;
    return if (el.disabled) null else el.eventsOf();
}

fn boxIn(el: *const Element, gid: u64) ?*const Element {
    if (el.gid == gid) return el;
    if (el.computed.display == .none) return null;
    var it = el.iterator();
    while (it.next()) |child| if (boxIn(child, gid)) |found| return found;
    return null;
}

/// Where a box is placed, in window coordinates.
const Around = struct {
    /// The parent's border box, which an overlay may go against.
    parent: scene.Bounds,
    /// The parent's content box, which a sticky box stays in: all of the content, for a
    /// scroll container.
    inner: scene.Bounds,
    /// The nearest scroll container's visible area, which a sticky box sticks to.
    port: scene.Bounds,
    /// How wide the parent's content box is, which percentages in padding are of.
    width: f32,
    /// How far the box that holds fixed ones is from where layout put it; none is, for the
    /// window.
    fixed_shift: [2]f32 = .{ 0, 0 },
    /// From the parent's coordinates to the window's.
    transform: scene.Transform = .identity,
};

/// Makes bounds absolute. A scroll container moves its content by its offset, snapped to
/// device pixels; `laid` is where layout put the parent, nothing scrolled, which places the
/// boxes that do not scroll along: fixed ones and overlays. An overlay goes against its anchor
/// as it shows; a sticky box moves into its scrollport.
fn place(self: *Frame, el: *Element, origin: [2]f32, laid: [2]f32, around: Around, env: *const Env) void {
    const scale = env.scale;
    const parent = around.parent;
    if (el.computed.display == .none) {
        el.bounds = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
        return;
    }
    const r = self.tree.rect(el.node);
    const at: [2]f32 = .{ laid[0] + r.x, laid[1] + r.y };
    el.bounds = .{ .x = origin[0] + r.x, .y = origin[1] + r.y, .w = r.w, .h = r.h };
    if (el.overlay != null) {
        el.bounds.x = at[0];
        el.bounds.y = at[1];
    } else if (el.computed.position == .fixed) {
        el.bounds.x = at[0] + around.fixed_shift[0];
        el.bounds.y = at[1] + around.fixed_shift[1];
    }
    if (el.computed.position == .sticky) stick(el, around, scale);
    if (el.overlay) |o| {
        const anchor: ?scene.Bounds = switch (o.anchor) {
            .parent => parent,
            .point => |p| .{ .x = p[0], .y = p[1], .w = 0, .h = 0 },
            .pointer => blk: {
                self.follows_pointer = true;
                const p = self.pointer orelse .{ -1e4, -1e4 };
                break :blk .{ .x = p[0], .y = p[1], .w = 0, .h = 0 };
            },
            .caret => |f| blk: {
                self.follows_caret = true;
                break :blk f.view.caret orelse parent;
            },
            .window => null,
        };
        if (anchor) |a| {
            var fitted = o.*;
            // Out of the window, it is out of sight.
            if (o.anchor == .pointer and self.pointer == null) fitted.fit = false;
            const put = fitted.position(.{ .gap = env.pixels(o.gap, el.computed.font_size), .margin = env.pixels(o.margin, el.computed.font_size) }, a, .{ r.w, r.h }, self.viewport_size, if (self.screen) |s| s.area else null);
            el.bounds.x = put[0];
            el.bounds.y = put[1];
        }
    }
    var off: [2]f32 = .{ 0, 0 };
    if (isScroller(el.computed)) {
        const o = self.scrollOf(el).offset;
        off = .{ @round(o[0] * scale) / scale, @round(o[1] * scale) / scale };
    }
    const traps_fixed = !el.computed.transform.isIdentity() or el.computed.backdrop_blur > 0;
    const c = el.computed;
    const b = el.bounds;
    const pad = [4]f32{ c.padding.top.of(around.width), c.padding.right.of(around.width), c.padding.bottom.of(around.width), c.padding.left.of(around.width) };
    var inner: scene.Bounds = .{
        .x = b.x + c.border.left + pad[3],
        .y = b.y + c.border.top + pad[0],
        .w = b.w - c.border.left - c.border.right - pad[1] - pad[3],
        .h = b.h - c.border.top - c.border.bottom - pad[0] - pad[2],
    };
    var width = inner.w;
    var port = around.port;
    if (isScroller(c)) {
        const s = self.scrollOf(el);
        port = .{ .x = b.x + c.border.left, .y = b.y + c.border.top, .w = s.client[0], .h = s.client[1] };
        // All the content scrolls past, padding and all.
        const content = self.tree.contentSize(el.node);
        inner = .{
            .x = port.x - off[0] + pad[3],
            .y = port.y - off[1] + pad[0],
            .w = @max(0, content[0] - pad[1] - pad[3]),
            .h = @max(0, content[1] - pad[0] - pad[2]),
        };
        width = s.client[0] - pad[1] - pad[3];
    }
    // An overlay paints over everything, outside its ancestors' transforms.
    var transform: scene.Transform = if (el.overlay != null) .identity else around.transform;
    if (!c.transform.isIdentity()) transform = transform.mul(paint_tree.localTransformOf(el));
    const within: Around = .{
        .parent = if (std.meta.eql(transform, .identity)) b else transform.mapBounds(b),
        .inner = inner,
        .port = port,
        .width = @max(0, width),
        .fixed_shift = if (traps_fixed) .{ b.x - at[0], b.y - at[1] } else if (el.overlay != null) .{ 0, 0 } else around.fixed_shift,
        .transform = transform,
    };
    var it = el.iterator();
    while (it.next()) |ch| self.place(ch, .{ b.x - off[0], b.y - off[1] }, at, within, env);
}

/// Moves a sticky box as little as keeps it `inset` inside its scrollport, never out of its
/// parent's content box. Percentages are of the scrollport.
fn stick(el: *Element, around: Around, scale: f32) void {
    const in = el.computed.inset;
    const port = around.port;
    const cb = around.inner;
    var d: [2]f32 = .{ 0, 0 };
    const sides = [2][2]Length{ .{ in.left, in.right }, .{ in.top, in.bottom } };
    for (0..2) |i| {
        const at = if (i == 0) el.bounds.x else el.bounds.y;
        const size = if (i == 0) el.bounds.w else el.bounds.h;
        const p0 = if (i == 0) port.x else port.y;
        const p_len = if (i == 0) port.w else port.h;
        const c0 = if (i == 0) cb.x else cb.y;
        const c1 = c0 + if (i == 0) cb.w else cb.h;
        if (!sides[i][1].auto) {
            const want = p0 + p_len - sides[i][1].of(p_len);
            if (at + size > want) d[i] = @max(want - (at + size), @min(0, c0 - at));
        }
        // Where both cannot be kept, the start wins.
        if (!sides[i][0].auto) {
            const want = p0 + sides[i][0].of(p_len);
            if (at + d[i] < want) d[i] = @min(want - at, @max(0, c1 - (at + size)));
        }
    }
    el.bounds.x += @round(d[0] * scale) / scale;
    el.bounds.y += @round(d[1] * scale) / scale;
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
    const row: style.Style = .{ .display = .flex, .gap = .px(8), .padding = .px(10), .align_items = .center };
    const chip: style.Style = .{ .padding = .xy(.px(10), .px(4)), .background = .hex("#1b1b1b"), .radius = .px(999), .border = .all(.px(1), .hex("#333333")) };
    const root = ui.div(&b, .{ .style = .{ .font = .{ .stack = &.{"Outfit"} }, .font_size = .px(14), .color = .hex("#f2f2f2") } })
        .child(ui.div(&b, .{ .style = row })
        .child(ui.text(&b, .{ .class = &.{&chip} }, "Intro"))
        .child(ui.text(&b, .{ .class = &.{&chip}, .key = .of("b") }, "Pointers and references"))
        .child(ui.icon(&b, .{}, &check, .px(16)))
        .child(ui.icon(&b, .{ .style = .{ .width = .px(20) } }, &check, .px(16))));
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
        .child(ui.icon(&b, .{ .style = .{ .padding = pad10, .color = .of(.white) } }, &check, .px(56)));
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

test "a child reaches the border around it at every display scale" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var fonts = try text.Fonts.init(gpa);
    defer fonts.deinit();
    var texts: text.Cache = .{};
    defer texts.deinit(gpa);
    const theme: style.Theme = .{};
    const ui = @import("ui.zig");
    const snap = @import("paint.zig").snap;
    var b: ui.Build = .{ .arena = arena.allocator() };
    // Each starts at another part of a pixel: anywhere, then at halves.
    const root = ui.div(&b, .{ .style = .{ .display = .flex } });
    for (0..40) |i| _ = root.child(ui.div(&b, .{ .style = .{ .width = .px(if (i < 20) 40.3 else 126), .flex_shrink = 0, .height = .px(72), .border = .all(.px(1), .hex("#dddddd")) } })
        .child(ui.div(&b, .{ .style = .{ .height = .px(28) } })));
    var frame: Frame = .init(gpa);
    defer frame.deinit();
    var env: Env = .{ .gpa = gpa, .arena = arena.allocator(), .theme = &theme, .fonts = &fonts, .texts = &texts, .default_family = undefined, .viewport = .{ 400, 300 } };
    for ([_]f32{ 1, 1.25, 1.5, 1.75, 2, 1.25 }) |scale| {
        env.scale = scale;
        try frame.layoutTree(root, &env);
        var next = root.first;
        while (next) |card| : (next = card.next) {
            const outer = snap(card.bounds, scale);
            const inner = snap(card.first.?.bounds, scale);
            const edge = @floor(scale);
            try testing.expectApproxEqAbs(edge, (inner.x - outer.x) * scale, 1e-3);
            try testing.expectApproxEqAbs(edge, (inner.y - outer.y) * scale, 1e-3);
            try testing.expectApproxEqAbs(edge, (outer.x + outer.w - inner.x - inner.w) * scale, 1e-3);
        }
    }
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

    const leaf_box = ui.div(&b, .{ .style = .{ .width = .px(40), .height = .px(20), .background = .of(.white), .opacity = 0.5 } });
    const zero_box = ui.div(&b, .{ .style = .{ .width = .px(30), .height = .px(20), .background = .of(.white), .opacity = 0 } });
    const group = ui.div(&b, .{ .style = .{ .width = .px(50), .height = .px(30), .opacity = 0.5 } })
        .child(ui.div(&b, .{ .style = .{ .width = .px(50), .height = .px(30), .background = .of(.white) } }))
        .child(ui.div(&b, .{ .style = .{ .width = .px(80), .height = .px(40), .background = .of(.black) } }));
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
        .background = .of(.black),
        .hover = &.{ .background = .of(.white) },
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
            .size = .px(12),
            .track = .hex("#111111"),
            .thumb = .hex("#aaaaaa"),
            .thumb_inset = .px(2),
            .thumb_radius = .px(4),
            .buttons = .px(10),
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
    const chip: style.Style = .{ .padding = .px(4) };
    // Own styles made separately, with the same values behind different pointers.
    var stops_a = [_]style.Paint{.color(.hex("#102030"))};
    var stops_b = [_]style.Paint{.color(.hex("#102030"))};
    var stops_c = [_]style.Paint{.color(.hex("#102031"))};
    const a = ui.div(&b, .{ .class = &.{&chip}, .style = .{ .background = .{ .layers = &stops_a }, .height = .px(10) } });
    const same = ui.div(&b, .{ .class = &.{&chip}, .style = .{ .background = .{ .layers = &stops_b }, .height = .px(10) } });
    const other = ui.div(&b, .{ .class = &.{&chip}, .style = .{ .background = .{ .layers = &stops_c }, .height = .px(10) } });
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
    const again = ui.div(&b2, .{ .class = &.{&chip}, .style = .{ .background = .{ .layers = &stops_b }, .height = .px(10) } });
    const root2 = ui.div(&b2, .{}).child(again);
    try frame.layoutTree(root2, &env);
    try testing.expectEqual(a.computed, again.computed);
    // The root's style is the old root's too: nothing new is computed.
    try testing.expectEqual(allocs, frame.style_allocs);
}

test "visibility hidden paints no outline" {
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
        .viewport = .{ 200, 200 },
    };
    const ui = @import("ui.zig");
    const null_atlas: scene.Atlas = .{ .ptr = undefined, .vtable = &.{
        .get = struct {
            fn f(_: *anyopaque, _: scene.Atlas.Key) ?scene.Atlas.Tile {
                return null;
            }
        }.f,
        .insert = struct {
            fn f(_: *anyopaque, _: scene.Atlas.Key, _: scene.Atlas.Bitmap) scene.Atlas.Error!scene.Atlas.Tile {
                return error.AtlasFull;
            }
        }.f,
    } };
    var b: ui.Build = .{ .arena = arena.allocator() };
    const hidden = ui.div(&b, .{ .style = .{
        .width = .px(50),
        .height = .px(50),
        .visibility = .hidden,
        .outline = .{ .width = .px(2), .color = .hex("#ff0000") },
    } });
    var frame: Frame = .init(gpa);
    defer frame.deinit();
    var sc: scene.Scene = .{};
    defer sc.deinit(gpa);
    try frame.layoutTree(hidden, &env);
    try frame.paint(hidden, &env, &sc, null_atlas);
    try testing.expectEqual(@as(usize, 0), sc.quads.items.len);

    // Control: visible box with the same outline emits outline quads.
    const visible = ui.div(&b, .{ .style = .{
        .width = .px(50),
        .height = .px(50),
        .visibility = .visible,
        .outline = .{ .width = .px(2), .color = .hex("#ff0000") },
    } });
    sc.clear();
    try frame.layoutTree(visible, &env);
    try frame.paint(visible, &env, &sc, null_atlas);
    try testing.expect(sc.quads.items.len > 0);
}

test "clip paths and rounded overflow take the pointer by their shape" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var fonts = try text.Fonts.init(gpa);
    defer fonts.deinit();
    const outfit = try fonts.addFamily("Outfit", @import("bundled_fonts").outfit);
    var texts: text.Cache = .{};
    defer texts.deinit(gpa);
    const theme: style.Theme = .{};
    const env: Env = .{ .gpa = gpa, .arena = arena.allocator(), .theme = &theme, .fonts = &fonts, .texts = &texts, .default_family = outfit, .viewport = .{ 400, 100 } };
    const ui = @import("ui.zig");
    var b: ui.Build = .{ .arena = arena.allocator() };
    const star: []const [2]style.Len = &.{ .{ .pct(50), .pct(0) }, .{ .pct(79), .pct(95) }, .{ .pct(2), .pct(36) }, .{ .pct(98), .pct(36) }, .{ .pct(21), .pct(95) } };
    const box: style.Style = .{ .width = .px(100), .height = .px(100) };
    const fill: style.Style = .{ .width = .pct(100), .height = .pct(100) };
    const root = ui.div(&b, .{ .style = .{ .display = .flex } });
    root.add(ui.div(&b, .{ .class = &.{&box}, .style = .{ .clip_path = .{ .polygon = star } } }).child(ui.div(&b, .{ .class = &.{&fill} })));
    root.add(ui.div(&b, .{ .class = &.{&box}, .style = .{ .clip_path = .{ .circle = .{} } } }).child(ui.div(&b, .{ .class = &.{&fill} })));
    root.add(ui.div(&b, .{ .class = &.{&box}, .style = .{ .overflow = .hidden, .radius = .px(50) } }).child(ui.div(&b, .{ .class = &.{&fill} })));
    try testing.expect(!b.failed);
    var frame: Frame = .init(gpa);
    defer frame.deinit();
    try frame.layoutTree(root, &env);
    var sc: Scene = .{};
    defer sc.deinit(gpa);
    try frame.paint(root, &env, &sc, null_test_atlas);
    const under = struct {
        fn f(fr: *const Frame, x: f32, y: f32) *const Element {
            return fr.hits.items[fr.hitTest(x, y).?].el;
        }
    }.f;
    const first = root.first.?;
    // The star's middle, which its sides go around twice, and a corner outside it.
    try testing.expectEqual(first.first.?, under(&frame, 50, 50));
    try testing.expectEqual(root, under(&frame, 10, 10));
    try testing.expectEqual(root, under(&frame, 50, 95));
    try testing.expectEqual(first.next.?.first.?, under(&frame, 150, 50));
    try testing.expectEqual(root, under(&frame, 105, 5));
    try testing.expectEqual(root.last.?.first.?, under(&frame, 250, 50));
    try testing.expectEqual(root, under(&frame, 205, 5));
}

test "a box that clips does not cut an absolute box placed against one further out" {
    const gpa = testing.allocator;
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var fonts = try text.Fonts.init(gpa);
    defer fonts.deinit();
    const outfit = try fonts.addFamily("Outfit", @import("bundled_fonts").outfit);
    var texts: text.Cache = .{};
    defer texts.deinit(gpa);
    const theme: style.Theme = .{};
    const env: Env = .{ .gpa = gpa, .arena = arena.allocator(), .theme = &theme, .fonts = &fonts, .texts = &texts, .default_family = outfit, .viewport = .{ 300, 100 } };
    const ui = @import("ui.zig");
    var b: ui.Build = .{ .arena = arena.allocator() };
    const pop: style.Style = .{ .position = .absolute, .inset = .{ .left = .px(60), .top = .px(0) }, .width = .px(20), .height = .px(20) };
    const clipping: style.Style = .{ .width = .px(50), .height = .px(50), .overflow = .hidden };
    const root = ui.div(&b, .{ .style = .{ .position = .relative } });
    root.add(ui.div(&b, .{ .class = &.{&clipping} }).child(ui.div(&b, .{ .class = &.{&pop} })));
    const held = ui.div(&b, .{ .class = &.{&clipping}, .style = .{ .position = .relative } });
    held.add(ui.div(&b, .{ .class = &.{&pop} }));
    root.add(held);
    try testing.expect(!b.failed);
    var frame: Frame = .init(gpa);
    defer frame.deinit();
    try frame.layoutTree(root, &env);
    var sc: Scene = .{};
    defer sc.deinit(gpa);
    try frame.paint(root, &env, &sc, null_test_atlas);
    // The first is placed against the root, the second against the box that clips it.
    try testing.expectEqual(root.first.?.first.?, frame.hits.items[frame.hitTest(70, 10).?].el);
    try testing.expectEqual(root, frame.hits.items[frame.hitTest(70, 60).?].el);
}
