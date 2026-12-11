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
    self.tree.deinit();
}

/// Styles and lays out the tree under `root`, which fills the viewport.
pub fn layoutTree(self: *Frame, root: *Element, env: *const Env) Error!void {
    self.hits.clearRetainingCapacity();
    self.scrollers.clearRetainingCapacity();
    self.next_order = 0;
    self.layouts +%= 1;
    self.tree.reset();
    _ = try self.styleTree(root, null, 0, env);
    try self.tree.compute(root.node, env.viewport);
    // Room was kept for the bars that showed last frame; when the content now needs others,
    // lay out again with those, as Chromium does when a scrollbar appears.
    var passes: u8 = 0;
    while (passes < 3 and self.updateBars()) : (passes += 1) try self.tree.compute(root.node, env.viewport);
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
    }
    var it = self.scrolls.iterator();
    while (it.next()) |e| if (e.value_ptr.seen != self.layouts) {
        self.scrolls.removeByPtr(e.key_ptr);
        it = self.scrolls.iterator();
    };
    self.place(root, .{ 0, 0 }, .{ 0, 0 }, env.scale);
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
    try self.paintElement(root, env, sc, atlas, .{});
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
    var i = self.hits.items.len;
    while (i > 0) {
        i -= 1;
        const h = self.hits.items[i];
        if (h.el.computed.pointer_events and h.contains(x, y)) return @intCast(i);
    }
    return null;
}

fn paintElement(self: *Frame, el: *Element, env: *const Env, sc: *Scene, atlas: scene.Atlas, at: Place) Error!void {
    const c = &el.computed;
    if (c.display == .none) return;
    const gpa = env.gpa;
    const transformed = !c.transform.isIdentity();
    const b = if (transformed) el.bounds else paint_box.snap(el.bounds, env.scale);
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

    const clips = c.overflow_x != .visible or c.overflow_y != .visible;
    if (clips) {
        // Content shows in the padding box, beside the scrollbars.
        var border = paint_box.borderWidths(c, env.scale);
        const radii = paint_box.radii(c, b.w, b.h).fit(b.w, b.h).inner(border);
        border.right += c.gutter[0];
        border.bottom += c.gutter[1];
        const inner: scene.Bounds = .{ .x = b.x + border.left, .y = b.y + border.top, .w = @max(0, b.w - border.left - border.right), .h = @max(0, b.h - border.top - border.bottom) };
        try sc.pushClip(gpa, inner, radii);
        const window = here.transform.mapBounds(inner);
        here.clip = if (at.clip) |outer| intersect(outer, window) else window;
    }

    var n: usize = 0;
    var it = el.iterator();
    while (it.next()) |_| n += 1;
    const order = try env.arena.alloc(*Element, n);
    it = el.iterator();
    for (order) |*o| o.* = it.next().?;
    const grid_or_flex = c.display == .flex or c.display == .inline_flex or c.display == .grid or c.display == .inline_grid;
    std.sort.insertion(*Element, order, grid_or_flex, struct {
        fn lt(container_stacks: bool, a: *Element, x: *Element) bool {
            return stackLevel(a, container_stacks) < stackLevel(x, container_stacks);
        }
    }.lt);
    for (order) |child| try self.paintElement(child, env, sc, atlas, here);
    if (clips) sc.popClip();
    if (isScroller(c)) try self.paintBars(el, sc, gpa, b, env.scale);
    try paint_box.outline(sc, gpa, c, b, env.scale);
    if (layered) try sc.popLayer(gpa);
}

/// A container's scrollbars: the track, then the thumb inset from its part and rounded.
fn paintBars(self: *Frame, el: *const Element, sc: *Scene, gpa: std.mem.Allocator, b: scene.Bounds, scale: f32) !void {
    const s = self.scrollOf(el);
    const sb = el.computed.scrollbar;
    const border = paint_box.borderWidths(&el.computed, scale);
    for ([_]u1{ 1, 0 }) |axis| {
        const bar = s.bar(axis, b, border, sb) orelse continue;
        if (sb.track.a > 0) try sc.addQuad(gpa, bar.track, .{ .background = sb.track });
        if (sb.thumb.a <= 0) continue;
        const k = sb.thumb_inset;
        const t: scene.Bounds = .{ .x = bar.thumb.x + k, .y = bar.thumb.y + k, .w = bar.thumb.w - 2 * k, .h = bar.thumb.h - 2 * k };
        if (t.w <= 0 or t.h <= 0) continue;
        const r = @max(0, sb.thumb_radius - k);
        try sc.addQuad(gpa, t, .{ .background = sb.thumb, .corner_radii = (scene.Corners{ .top_left = r, .top_right = r, .bottom_right = r, .bottom_left = r }).fit(t.w, t.h) });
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

/// CSS paint order among siblings: negative z-index, then boxes in flow, then positioned boxes
/// (and flex and grid items with a z-index) by z-index, each in tree order.
fn stackLevel(el: *const Element, in_flex_or_grid: bool) i32 {
    const c = &el.computed;
    const positioned = c.position != .static;
    if (!positioned and !(in_flex_or_grid and c.z != null)) return 0;
    return @as(i32, c.z orelse 0) * 2 + 1;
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
