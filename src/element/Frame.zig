//! One frame of an element tree: styles computed down the tree, a layout tree built from them
//! and laid out (text measured through the text cache), bounds made absolute, then painted
//! into the scene in CSS paint order.

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const text = @import("text");
const style = @import("style");
const layout = @import("layout");
const Element = @import("Element.zig");
const paint_box = @import("paint.zig");
const Scene = scene.Scene;

const Frame = @This();

tree: layout.Tree,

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
};

/// The interaction states (hover, active, focus) of an element, by global id.
pub const States = struct {
    ctx: *anyopaque,
    f: *const fn (ctx: *anyopaque, gid: u64) style.Style.States,
};

pub fn init(gpa: std.mem.Allocator) Frame {
    return .{ .tree = .init(gpa) };
}

pub fn deinit(self: *Frame) void {
    self.tree.deinit();
}

/// Styles and lays out the tree under `root`, which fills the viewport.
pub fn layoutTree(self: *Frame, root: *Element, env: *const Env) Error!void {
    self.tree.reset();
    _ = try self.styleTree(root, null, 0, env);
    try self.tree.compute(root.node, env.viewport);
    self.place(root, .{ 0, 0 });
}

fn mix(a: u64, b: u64) u64 {
    var h = std.hash.Wyhash.init(a);
    h.update(std.mem.asBytes(&b));
    return h.final();
}

fn styleTree(self: *Frame, el: *Element, parent: ?*const Element, index: u32, env: *const Env) Error!layout.NodeId {
    // Positional ids are tagged apart from keys, so a key never equals an index.
    el.gid = mix(if (parent) |p| p.gid else 0, if (el.key != .none) @backingInt(el.key) else @as(u64, index) << 1);
    var states: style.Style.States = .{ .selected = el.selected, .disabled = el.disabled };
    if (env.states) |s| {
        const got = s.f(s.ctx, el.gid);
        states.hover = got.hover;
        states.active = got.active;
        states.focus_visible = got.focus_visible;
    }
    const cascaded = style.Style.cascade(el.class, el.style, states);
    el.computed = try style.Computed.compute(&cascaded, if (parent) |p| &p.computed else null, .{
        .theme = env.theme,
        .arena = env.arena,
        .viewport = env.viewport,
    });
    el.lines = null;
    var measure: ?layout.Measure = null;
    if (el.kind == .text) {
        const m = try env.arena.create(TextMeasure);
        m.* = .{ .el = el, .env = env };
        measure = .{ .ctx = m, .f = TextMeasure.measure };
    }
    el.node = try self.tree.add(&el.computed, measure);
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

fn place(self: *Frame, el: *Element, origin: [2]f32) void {
    const r = self.tree.rect(el.node);
    el.bounds = .{ .x = origin[0] + r.x, .y = origin[1] + r.y, .w = r.w, .h = r.h };
    var it = el.iterator();
    while (it.next()) |c| self.place(c, .{ el.bounds.x, el.bounds.y });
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

/// Paints the tree laid out by `layoutTree`.
pub fn paint(self: *Frame, root: *Element, env: *const Env, sc: *Scene, atlas: scene.Atlas) Error!void {
    try self.paintElement(root, env, sc, atlas);
}

fn paintElement(self: *Frame, el: *Element, env: *const Env, sc: *Scene, atlas: scene.Atlas) Error!void {
    const c = &el.computed;
    if (c.display == .none) return;
    const gpa = env.gpa;
    const transformed = !c.transform.isIdentity();
    const b = if (transformed) el.bounds else paint_box.snap(el.bounds, env.scale);
    if (transformed) {
        const t = scene.Transform.translate(c.transform.x.of(el.bounds.w), c.transform.y.of(el.bounds.h))
            .mul(.scale(c.transform.sx, c.transform.sy))
            .mul(.rotate(std.math.degreesToRadians(c.transform.deg)));
        try sc.pushTransform(gpa, t.around(el.bounds.x + el.bounds.w / 2, el.bounds.y + el.bounds.h / 2));
    }
    defer if (transformed) sc.popTransform();
    const layered = c.opacity < 1;
    if (layered) try sc.pushLayer(gpa, .{ .x = 0, .y = 0, .w = env.viewport[0], .h = env.viewport[1] }, c.opacity);

    if (c.backdrop_blur > 0) try sc.addBackdropBlur(gpa, b, paint_box.radii(c, b.w, b.h), c.backdrop_blur);
    try paint_box.box(sc, gpa, env.arena, c, b, env.scale);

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

    const clips = c.overflow_x != .visible or c.overflow_y != .visible;
    if (clips) {
        const border = paint_box.borderWidths(c, env.scale);
        const inner: scene.Bounds = .{ .x = b.x + border.left, .y = b.y + border.top, .w = b.w - border.left - border.right, .h = b.h - border.top - border.bottom };
        try sc.pushClip(gpa, inner, paint_box.radii(c, b.w, b.h).fit(b.w, b.h).inner(border));
    }
    defer if (clips) sc.popClip();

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
    for (order) |child| try self.paintElement(child, env, sc, atlas);
    if (layered) try sc.popLayer(gpa);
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
        .child(ui.text(&b, .{ .class = &.{chip}, .key = .of("b") }, "Pointers and references")));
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
}
