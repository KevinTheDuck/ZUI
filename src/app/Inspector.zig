//! The inspector: an overlay, toggled with F12, that outlines the box under the pointer as
//! browser devtools do (margin orange, border yellow, padding green, content blue) and shows
//! its classes, box and computed style, with the frame's timings and draw counts. It lays out
//! its own small tree after the app's and paints it on top, so it never moves the app's boxes.

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const style = @import("style");
const element = @import("element");
const ui = element.ui;
const Element = element.Element;
const Frame = element.Frame;

const Inspector = @This();

on: bool = false,
/// The global id of the box outlined at the last frame, 0 for none.
target: u64 = 0,
/// The panel's lines at the last frame.
lines: []const []const u8 = &.{},
frame: Frame,
arena: std.heap.ArenaAllocator,

/// How long each part of the last frame took, and what it drew.
pub const Stats = struct {
    views_ns: u64 = 0,
    layout_ns: u64 = 0,
    paint_ns: u64 = 0,
    /// Filled in by whoever submits the scene to the GPU.
    render_ns: u64 = 0,
    primitives: usize = 0,
    batches: usize = 0,
    layouts: u32 = 0,
};

pub fn init(gpa: std.mem.Allocator) Inspector {
    return .{ .frame = .init(gpa), .arena = .init(gpa) };
}

pub fn deinit(self: *Inspector) void {
    self.frame.deinit();
    self.arena.deinit();
}

const margin_color: core.Color = .rgba8(0xF9, 0xCC, 0x9D, 0.66);
const border_color: core.Color = .rgba8(0xFF, 0xE5, 0x99, 0.66);
const padding_color: core.Color = .rgba8(0x93, 0xC4, 0x7D, 0.55);
const content_color: core.Color = .rgba8(0x6F, 0xA8, 0xDC, 0.66);

/// Outlines the box under `pointer` in `app_frame` and paints the panel, over what is in `sc`.
pub fn paint(self: *Inspector, app_frame: *const Frame, pointer: ?[2]f32, stats: Stats, env: *const Frame.Env, sc: *scene.Scene, atlas: scene.Atlas) Frame.Error!void {
    _ = self.arena.reset(.retain_capacity);
    const arena = self.arena.allocator();
    var lines: std.ArrayList([]const u8) = .empty;
    self.target = 0;
    self.lines = &.{};
    if (pointer) |p| if (app_frame.hitTest(p[0], p[1])) |i| {
        const h = app_frame.hits.items[i];
        self.target = h.el.gid;
        const parent_w = if (h.parent != Frame.no_parent) app_frame.hits.items[h.parent].bounds.w else env.viewport[0];
        try outline(sc, env.gpa, h.el, h.bounds, parent_w);
        try describe(arena, &lines, h.el, h.bounds, parent_w);
    };
    const total = stats.views_ns + stats.layout_ns + stats.paint_ns + stats.render_ns;
    try lines.append(arena, try std.fmt.allocPrint(arena, "frame {d:.2} ms: views {d:.2} · layout {d:.2} · paint {d:.2} · render {d:.2}", .{ ms(total), ms(stats.views_ns), ms(stats.layout_ns), ms(stats.paint_ns), ms(stats.render_ns) }));
    try lines.append(arena, try std.fmt.allocPrint(arena, "{d} primitives · {d} draw calls · {d} layouts", .{ stats.primitives, stats.batches, stats.layouts }));
    self.lines = lines.items;

    var b: ui.Build = .{ .arena = arena };
    const panel = ui.div(&b, .{ .style = .{
        .position = .fixed,
        .inset = .{ .right = .px(8), .bottom = .px(8) },
        .max_width = .px(@max(200, env.viewport[0] - 16)),
        .padding = .xy(.px(10), .px(8)),
        .background = &.{.color(.{ .color = .rgba8(0x20, 0x21, 0x24, 0.94) })},
        .color = .{ .color = .rgba8(0xE8, 0xEA, 0xED, 1) },
        .font = .{ .stack = &.{ "JetBrains Mono", "monospace" } },
        .font_size = .px(11),
        .line_height = .{ .len = .px(16) },
        .radius = .all(.px(6)),
        .pointer_events = false,
        .white_space = .pre,
    } });
    for (lines.items) |line| _ = panel.child(ui.text(&b, .{}, line));
    const root = ui.div(&b, .{ .style = .{ .width = .px(env.viewport[0]), .height = .px(env.viewport[1]), .pointer_events = false } }).child(panel);
    if (b.failed) return error.OutOfMemory;
    var own = env.*;
    own.arena = arena;
    own.states = null;
    own.views = null;
    try self.frame.layoutTree(root, &own);
    try self.frame.paint(root, &own, sc, atlas);
}

fn ms(ns: u64) f64 {
    return @as(f64, @floatFromInt(ns)) / 1e6;
}

/// The four boxes as devtools tint them: each ring between one box and the next inside it.
fn outline(sc: *scene.Scene, gpa: std.mem.Allocator, el: *const Element, b: scene.Bounds, basis: f32) !void {
    const c = el.computed;
    const m = sides(c.margin, basis);
    const bw: [4]f32 = .{ c.border.top, c.border.right, c.border.bottom, c.border.left };
    const p = sides(c.padding, basis);
    const margin_box = grow(b, m);
    const padding_box = shrink(b, bw);
    const content_box = shrink(padding_box, p);
    try ring(sc, gpa, margin_box, b, margin_color);
    try ring(sc, gpa, b, padding_box, border_color);
    try ring(sc, gpa, padding_box, content_box, padding_color);
    if (content_box.w > 0 and content_box.h > 0) try sc.addQuad(gpa, content_box, .{ .background = content_color });
}

fn sides(s: style.Computed.Sides(style.Length), basis: f32) [4]f32 {
    return .{ s.top.of(basis), s.right.of(basis), s.bottom.of(basis), s.left.of(basis) };
}

fn grow(b: scene.Bounds, e: [4]f32) scene.Bounds {
    return .{ .x = b.x - e[3], .y = b.y - e[0], .w = b.w + e[1] + e[3], .h = b.h + e[0] + e[2] };
}

fn shrink(b: scene.Bounds, e: [4]f32) scene.Bounds {
    return .{ .x = b.x + e[3], .y = b.y + e[0], .w = @max(0, b.w - e[1] - e[3]), .h = @max(0, b.h - e[0] - e[2]) };
}

/// Fills `outer` outside `inner` with four strips.
fn ring(sc: *scene.Scene, gpa: std.mem.Allocator, outer: scene.Bounds, inner: scene.Bounds, color: core.Color) !void {
    const strips = [_]scene.Bounds{
        .{ .x = outer.x, .y = outer.y, .w = outer.w, .h = inner.y - outer.y },
        .{ .x = outer.x, .y = inner.y + inner.h, .w = outer.w, .h = outer.y + outer.h - inner.y - inner.h },
        .{ .x = outer.x, .y = inner.y, .w = inner.x - outer.x, .h = inner.h },
        .{ .x = inner.x + inner.w, .y = inner.y, .w = outer.x + outer.w - inner.x - inner.w, .h = inner.h },
    };
    for (strips) |s| if (s.w > 0 and s.h > 0) try sc.addQuad(gpa, s, .{ .background = color });
}

fn describe(arena: std.mem.Allocator, lines: *std.ArrayList([]const u8), el: *const Element, b: scene.Bounds, basis: f32) error{OutOfMemory}!void {
    const c = el.computed;
    var name: std.Io.Writer.Allocating = .init(arena);
    const w = &name.writer;
    w.writeAll(@tagName(el.kind)) catch return error.OutOfMemory;
    for (el.class) |cl| if (cl.name) |n| w.print(".{s}", .{n}) catch return error.OutOfMemory;
    if (el.key != .none) w.print(" key={x}", .{@backingInt(el.key)}) catch return error.OutOfMemory;
    try lines.append(arena, name.written());
    try lines.append(arena, try std.fmt.allocPrint(arena, "{d:.2},{d:.2}  {d:.2} × {d:.2}", .{ b.x, b.y, b.w, b.h }));
    try lines.append(arena, try std.fmt.allocPrint(arena, "display {s} · position {s} · overflow {s}/{s}", .{ @tagName(c.display), @tagName(c.position), @tagName(c.overflow_x), @tagName(c.overflow_y) }));
    const m = sides(c.margin, basis);
    const p = sides(c.padding, basis);
    try lines.append(arena, try std.fmt.allocPrint(arena, "margin {d} {d} {d} {d} · border {d} {d} {d} {d} · padding {d} {d} {d} {d}", .{ m[0], m[1], m[2], m[3], c.border.top, c.border.right, c.border.bottom, c.border.left, p[0], p[1], p[2], p[3] }));
    try lines.append(arena, try std.fmt.allocPrint(arena, "font {d}px {d} · color {f} · opacity {d}", .{ c.font_size, c.weight, hex(c.color), c.opacity }));
    for (c.background) |f| switch (f) {
        .solid => |col| try lines.append(arena, try std.fmt.allocPrint(arena, "background {f}", .{hex(col)})),
        else => try lines.append(arena, try std.fmt.allocPrint(arena, "background {s}", .{@tagName(f)})),
    };
    if (el.kind == .text) try lines.append(arena, try std.fmt.allocPrint(arena, "\"{f}\"", .{std.unicode.fmtUtf8(el.data.text[0..@min(el.data.text.len, 60)])}));
    if (el.a11y) |a| try lines.append(arena, try std.fmt.allocPrint(arena, "role {t}{s}{s}", .{ a.role, if (a.label != null) " · " else "", a.label orelse "" }));
}

const Hex = struct {
    c: core.Color,

    pub fn format(self: Hex, w: *std.Io.Writer) std.Io.Writer.Error!void {
        const ch = [4]f32{ self.c.r, self.c.g, self.c.b, self.c.a };
        try w.writeByte('#');
        for (ch, 0..) |v, i| {
            if (i == 3 and v >= 1) break;
            try w.print("{x:0>2}", .{@as(u8, std.math.lossyCast(u8, @round(@min(v, 1) * 255)))});
        }
    }
};

fn hex(c: core.Color) Hex {
    return .{ .c = c };
}
