//! A window's frame loop, apart from any platform: events go to the input against the frame
//! last painted, the graph is flushed so the views they changed are marked, and a frame
//! renders the changed views, styles, lays out and paints the root view's tree into the scene.
//! `run` drives one with SDL; `Headless` drives one in tests.

const std = @import("std");
const core = @import("core");
const scene_mod = @import("scene");
const element = @import("element");
const input_mod = @import("input");
const trace = @import("trace");
const App = @import("App.zig");
const Inspector = @import("Inspector.zig");
const Frame = element.Frame;

const Window = @This();

app: *App,
root: core.Id,
frame: Frame,
input: input_mod.Input,
scene: scene_mod.Scene = .{},
/// Computed styles and layout scratch, kept until the next frame for input to read.
arena: std.heap.ArenaAllocator,
/// Logical pixels.
/// The latest time events or ticks brought, which the next frame is drawn at.
now_ms: i64 = 0,
size: [2]f32,
/// Device pixels per logical pixel.
scale: f32,
dirty: bool = true,
inspector: Inspector,
/// The last frame's timings and counts, for the inspector.
stats: Inspector.Stats = .{},
/// A monotonic clock in nanoseconds, for the timings; none in tests.
clock: ?*const fn () u64 = null,

pub const Error = Frame.Error;

pub fn init(app: *App, root: anytype, size: [2]f32, scale: f32) Window {
    app.size.set(app, size);
    return .{
        .app = app,
        .root = root.id,
        .frame = .init(app.gpa),
        .input = .init(app.gpa, &app.keymap),
        .arena = .init(app.gpa),
        .inspector = .init(app.gpa),
        .size = size,
        .scale = scale,
    };
}

pub fn deinit(self: *Window) void {
    self.inspector.deinit();
    self.scene.deinit(self.app.gpa);
    self.input.deinit();
    self.frame.deinit();
    self.arena.deinit();
}

fn ticks(self: *const Window) u64 {
    return if (self.clock) |c| c() else 0;
}

/// Whether something changed since the last frame.
pub fn needsFrame(self: *const Window) bool {
    return self.dirty or self.app.frame_requested or self.frame.animating;
}

pub fn resize(self: *Window, size: [2]f32, scale: f32) void {
    if (size[0] == self.size[0] and size[1] == self.size[1] and scale == self.scale) return;
    self.size = size;
    self.scale = scale;
    self.dirty = true;
    self.app.size.set(self.app, size);
}

/// Handles one event; the result's cursor is for the platform to show.
pub fn handle(self: *Window, e: core.event.Event, now_ms: i64) Error!input_mod.Input.Effects {
    self.now_ms = now_ms;
    switch (e) {
        .key_down => |k| if (k.code == core.event.KeyCode.function(12) and !k.repeat) {
            self.inspector.on = !self.inspector.on;
            self.dirty = true;
            return .{ .redraw = true };
        },
        .mouse_moved, .mouse_left => if (self.inspector.on) {
            self.dirty = true;
        },
        else => {},
    }
    const fx = try self.input.handle(&self.frame, e, now_ms);
    try self.app.graph.flush();
    if (fx.redraw) self.dirty = true;
    return fx;
}

/// Runs what a timed-out key sequence does; `input.deadline()` says when it is due.
pub fn tick(self: *Window, now_ms: i64) Error!void {
    self.now_ms = now_ms;
    if (self.input.tick(&self.frame, now_ms).redraw) self.dirty = true;
    try self.app.graph.flush();
}

/// Builds the frame into `self.scene`, rasterizing glyphs into `atlas`.
pub fn draw(self: *Window, atlas: scene_mod.Atlas) Error!input_mod.Input.Effects {
    const z = trace.zone(@src(), "draw");
    defer z.end();
    const app = self.app;
    const t0 = self.ticks();
    try app.graph.flush();
    app.frame_requested = false;
    self.dirty = false;
    _ = self.arena.reset(.retain_capacity);
    self.scene.clear();
    self.scene.scale = self.scale;
    const root = blk: {
        const zv = trace.zone(@src(), "views");
        defer zv.end();
        break :blk try app.rootOf(self.root) orelse {
            self.frame.hits.clearRetainingCapacity();
            try self.scene.finish(app.gpa);
            return .{};
        };
    };
    const t1 = self.ticks();
    const env: Frame.Env = .{
        .gpa = app.gpa,
        .arena = self.arena.allocator(),
        .theme = app.theme,
        .fonts = &app.fonts,
        .texts = &app.texts,
        .default_family = app.default_family,
        .viewport = self.size,
        .scale = self.scale,
        .now_ms = self.now_ms,
        .states = self.input.states(),
        .views = app.viewResolver(),
    };
    const layouts = self.frame.layouts;
    {
        const zl = trace.zone(@src(), "layout");
        defer zl.end();
        try self.frame.layoutTree(root, &env);
    }
    const t2 = self.ticks();
    {
        const zp = trace.zone(@src(), "paint");
        defer zp.end();
        try self.frame.paint(root, &env, &self.scene, atlas);
        if (self.inspector.on) try self.inspector.paint(&self.frame, self.input.pointer, self.stats, &env, &self.scene, atlas);
        try self.scene.finish(app.gpa);
    }
    const t3 = self.ticks();
    self.stats = .{
        .views_ns = t1 -% t0,
        .layout_ns = t2 -% t1,
        .paint_ns = t3 -% t2,
        .render_ns = self.stats.render_ns,
        .primitives = self.scene.quads.items.len + self.scene.shadows.items.len + self.scene.mono_sprites.items.len + self.scene.poly_sprites.items.len,
        .batches = self.scene.batches.items.len,
        .layouts = self.frame.layouts -% layouts,
    };
    app.texts.endFrame(app.gpa);
    if (self.input.revealFocus(&self.frame)) self.dirty = true;
    // What is under a still pointer may have moved.
    const fx = try self.input.afterPaint(&self.frame);
    if (fx.redraw) self.dirty = true;
    return fx;
}

const testing = std.testing;
const Headless = @import("Headless.zig");
const ui = element.ui;

const Page = struct {
    const card: @import("style").Style = .{ .name = "card", .width = .px(80), .height = .px(40), .margin = .all(.px(5)), .padding = .all(.px(4)) };

    pub fn render(_: *Page, cx: *App.RenderCx) *element.Element {
        return ui.div(cx, .{}).child(ui.div(cx, .{ .class = &.{card} }));
    }
};

test "F12 toggles the inspector, which outlines and describes the box under the pointer" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const page = try app.view(Page, .{});
    var h: Headless = .init(app, page, .{ 300, 200 });
    defer h.deinit();
    try h.settle();
    const quads = h.window.scene.quads.items.len;
    try h.press("f12");
    try testing.expect(h.window.inspector.on);
    try h.move(20, 20);
    try testing.expect(h.window.inspector.target != 0);
    try testing.expectEqualStrings("div.card", h.window.inspector.lines[0]);
    try testing.expectEqualStrings("5.00,5.00  80.00 × 40.00", h.window.inspector.lines[1]);
    try testing.expect(h.window.scene.quads.items.len > quads);
    // The app's own boxes are where they were.
    try testing.expectEqual(@as(usize, 2), h.window.frame.hits.items.len);
    try h.press("f12");
    try testing.expect(!h.window.inspector.on);
    try testing.expectEqual(quads, h.window.scene.quads.items.len);
}
