//! A window's frame loop, apart from any platform: events go to the input against the frame
//! last painted, the graph is flushed so the views they changed are marked, and a frame
//! renders the changed views, styles, lays out and paints the root view's tree into the scene.
//! `run` drives one with SDL; `Headless` drives one in tests.

const std = @import("std");
const core = @import("core");
const scene_mod = @import("scene");
const element = @import("element");
const input_mod = @import("input");
const App = @import("App.zig");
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

pub const Error = Frame.Error;

pub fn init(app: *App, root: anytype, size: [2]f32, scale: f32) Window {
    app.size.set(app, size);
    return .{
        .app = app,
        .root = root.id,
        .frame = .init(app.gpa),
        .input = .init(app.gpa, &app.keymap),
        .arena = .init(app.gpa),
        .size = size,
        .scale = scale,
    };
}

pub fn deinit(self: *Window) void {
    self.scene.deinit(self.app.gpa);
    self.input.deinit();
    self.frame.deinit();
    self.arena.deinit();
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
    const app = self.app;
    try app.graph.flush();
    app.frame_requested = false;
    self.dirty = false;
    _ = self.arena.reset(.retain_capacity);
    self.scene.clear();
    self.scene.scale = self.scale;
    const root = try app.rootOf(self.root) orelse {
        self.frame.hits.clearRetainingCapacity();
        try self.scene.finish(app.gpa);
        return .{};
    };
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
    try self.frame.layoutTree(root, &env);
    try self.frame.paint(root, &env, &self.scene, atlas);
    try self.scene.finish(app.gpa);
    app.texts.endFrame(app.gpa);
    // What is under a still pointer may have moved.
    const fx = try self.input.afterPaint(&self.frame);
    if (fx.redraw) self.dirty = true;
    return fx;
}
