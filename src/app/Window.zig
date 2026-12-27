//! A window's frame loop, apart from any platform: events go to the input against the frame
//! last painted, the graph is flushed so the views they changed are marked, and a frame
//! renders the changed views, styles, lays out and paints the root view's tree into the scene.
//! `run` drives one with SDL; `Headless` drives one in tests.

const std = @import("std");
const core = @import("core");
const anim = @import("anim");
const reactive = @import("reactive");
const scene_mod = @import("scene");
const element = @import("element");
const input_mod = @import("input");
const a11y = @import("a11y");
const trace = @import("trace");
const App = @import("App.zig");
const Inspector = @import("Inspector.zig");
const InnerWindows = @import("InnerWindows.zig");
const Frame = element.Frame;

const Window = @This();

const max_refills = 20;

app: *App,
id: u64,
root: core.Id,
frame: Frame,
input: input_mod.Input,
scene: scene_mod.Scene = .{},
/// What the frame before drew.
last: scene_mod.Scene.Drawn = .{},
/// Computed styles and layout scratch, kept until the next frame for input to read.
arena: std.heap.ArenaAllocator,
/// Logical pixels.
/// The latest time events or ticks brought, which the next frame is drawn at.
now_ms: i64 = 0,
/// When the user last pressed a key or a button or turned the wheel here; null before that, and
/// once the window loses focus or is hidden.
used_ms: ?i64 = null,
revealing: ?Revealing = null,
/// The app's frame requests and reveals this window has seen.
frames: u64 = 0,
reveals: u64,
/// A frame was drawn, which a reveal can grow over.
drawn: bool = false,
size: [2]f32,
/// Per-window logical size and maximized signals.
size_signal: reactive.Signal([2]f32) = .init(.{ 0, 0 }),
/// The root's font size, which views that count in `rem` render by.
rem_signal: reactive.Signal(f32) = .init(16),
maximized: reactive.Signal(bool) = .init(false),
full_screen: reactive.Signal(bool) = .init(false),
/// The input's count of drags begun and ended, for the views that show one.
drags: reactive.Signal(u64) = .init(0),
/// Hotkey that toggles the layout inspector overlay (`null` disables the shortcut).
inspector_hotkey: ?input_mod.Keystroke = .{ .code = core.event.KeyCode.function(12) },
/// Device pixels per logical pixel.
scale: f32,
dirty: bool = true,
/// Frames in a row that ended with rows of a list still to build.
refills: u8 = 0,
/// The app's images' version this window last laid out with.
images: u64 = 0,
visible: bool = true,
/// What is around the window, for overlays that leave it; null keeps them in.
screen: ?element.Popups.Screen = null,
pending: PendingPlatform = .{},
/// The windows drawn in this one, once there was one.
inner: ?App.View(InnerWindows) = null,
inspector: Inspector,
/// The last frame's timings and counts, for the inspector.
stats: Inspector.Stats = .{},
/// A monotonic clock in nanoseconds, for the timings; none in tests.
clock: ?*const fn () u64 = null,
/// Whether the platform's text input is on for a focused input, and where its IME window
/// was last put.
ime_on: bool = false,
ime_area: ?TextInputArea = null,

pub const Error = Frame.Error;

pub fn init(app: *App, root: anytype, size: [2]f32, scale: f32) Window {
    const wid = app.nextWindowId();
    app.claimView(root.id, wid);
    return .{
        .app = app,
        .id = wid,
        .root = root.id,
        .frame = .init(app.gpa),
        .input = .init(app.gpa, &app.keymap),
        .arena = .init(app.gpa),
        .inspector = .init(app.gpa),
        .size = size,
        .size_signal = .init(size),
        .scale = scale,
        // A window opened after a reveal does not play it.
        .reveals = app.reveals,
    };
}

/// A reveal under way: the frame before it, frozen, shows outside a growing circle.
const Revealing = struct { from: [2]f32, timing: anim.Timing };

pub const TextInputArea = struct { x: i32, y: i32, w: i32, h: i32, cursor: i32 = 0 };

pub const PendingPlatform = struct {
    window_action: ?input_mod.Input.WindowAction = null,
    title: ?[:0]u8 = null,
    full_screen: ?bool = null,
    always_on_top: ?bool = null,
    /// The desktop's units.
    position: ?[2]i32 = null,
    /// Logical pixels.
    size: ?[2]u32 = null,
    raise: bool = false,
    hide: bool = false,
    text_input: ?bool = null,
    text_input_area: ?TextInputArea = null,
};

/// Whether the renderer should freeze the frame shown now, before the next draw: a reveal
/// was asked for, which grows over it.
pub fn wantsFreeze(self: *const Window) bool {
    return self.reveals != self.app.reveals and !self.app.reduced_motion and self.drawn;
}

/// The circle the new frame shows in, or null once the reveal is over.
fn revealClip(self: *Window) ?scene_mod.Bounds {
    const rv = self.revealing orelse return null;
    if (rv.timing.done(self.now_ms)) {
        self.revealing = null;
        return null;
    }
    const x, const y = rv.from;
    const far = std.math.hypot(@max(x, self.size[0] - x), @max(y, self.size[1] - y));
    const r = @max(0, rv.timing.at(self.now_ms) * far);
    return .{ .x = x - r, .y = y - r, .w = 2 * r, .h = 2 * r };
}

pub fn deinit(self: *Window) void {
    if (self.inner) |v| self.app.release(v);
    self.app.forgetWindow(self);
    self.app.texts.forget(self.id);
    if (self.pending.title) |t| self.app.gpa.free(t);
    self.app.releaseWindowViews(self.id);
    self.size_signal.deinit(&self.app.graph);
    self.rem_signal.deinit(&self.app.graph);
    self.maximized.deinit(&self.app.graph);
    self.full_screen.deinit(&self.app.graph);
    self.drags.deinit(&self.app.graph);
    self.inspector.deinit();
    self.scene.deinit(self.app.gpa);
    self.last.deinit(self.app.gpa);
    self.input.deinit();
    self.frame.deinit();
    self.arena.deinit();
    self.app.freeReleased(self.id);
}

/// Opens the window `o` asks for in this one, which must stay where it is.
pub fn openInner(self: *Window, o: App.Opening) Error!void {
    if (self.inner == null) self.inner = try self.app.view(InnerWindows, .{ .app = self.app, .outer = self });
    try self.innerWindows().?.open(o);
}

pub fn innerWindows(self: *const Window) ?*InnerWindows {
    return (self.inner orelse return null).get(self.app);
}

/// Adds the windows in this one to the tree of the view it shows.
fn addInner(self: *Window, shown: core.Id, root: *element.Element) Error!void {
    const v = self.inner orelse return;
    if (root.last) |l| if (l.kind == .view and l.data.view.id == @backingInt(v.id)) return;
    root.add(try self.app.viewIn(shown, v.id));
    self.frame.tree_valid = false;
}

pub fn requestWindowAction(self: *Window, action: input_mod.Input.WindowAction) void {
    self.pending.window_action = action;
}

pub fn setTitle(self: *Window, title: []const u8) error{OutOfMemory}!void {
    const owned = try self.app.gpa.dupeSentinel(u8, title, 0);
    if (self.pending.title) |prev| self.app.gpa.free(prev);
    self.pending.title = owned;
}

pub fn startTextInput(self: *Window) void {
    self.pending.text_input = true;
}

pub fn stopTextInput(self: *Window) void {
    self.pending.text_input = false;
}

pub fn setTextInputArea(self: *Window, area: TextInputArea) void {
    self.pending.text_input_area = area;
}

fn ticks(self: *const Window) u64 {
    return if (self.clock) |c| c() else 0;
}

/// Whether something changed since the last frame and the window is visible.
pub fn needsFrame(self: *const Window) bool {
    return self.visible and (self.dirty or self.frames != self.app.frames or self.frame.animating);
}

pub fn setVisible(self: *Window, visible: bool) void {
    if (visible and !self.visible) self.dirty = true;
    self.visible = visible;
}

pub fn resize(self: *Window, size: [2]f32, scale: f32) void {
    if (size[0] == self.size[0] and size[1] == self.size[1] and scale == self.scale) return;
    self.size = size;
    self.scale = scale;
    self.dirty = true;
    self.size_signal.set(self.app, size);
}

pub fn setMaximized(self: *Window, maximized: bool) void {
    self.maximized.set(self.app, maximized);
}

pub fn setFullScreen(self: *Window, on: bool) void {
    self.full_screen.set(self.app, on);
}

/// Handles one event; the result's cursor is for the platform to show.
pub fn handle(self: *Window, e: core.event.Event, now_ms: i64) Error!input_mod.Input.Effects {
    const turn: Turn = .begin(self, now_ms);
    defer turn.end();
    switch (e) {
        .key_down, .mouse_down, .mouse_wheel, .touch => self.used_ms = now_ms,
        .focus_lost, .minimized, .occluded => self.used_ms = null,
        else => {},
    }
    switch (e) {
        .key_down => |k| if (self.inspector_hotkey) |hk| {
            if (!k.repeat and k.code == hk.code and std.meta.eql(k.mods, hk.mods)) {
                self.inspector.on = !self.inspector.on;
                self.dirty = true;
                return .{ .redraw = true, .taken = true, .cursor = self.input.cursor(&self.frame) };
            }
        },
        .mouse_moved, .mouse_left => if (self.inspector.on) {
            self.dirty = true;
        },
        .minimized, .occluded => {
            self.setVisible(false);
            return .{ .cursor = self.input.cursor(&self.frame) };
        },
        .restored, .exposed => {
            self.setVisible(true);
            self.dirty = true;
            return .{ .cursor = self.input.cursor(&self.frame) };
        },
        .wake => {
            self.dirty = true;
            return .{ .redraw = true, .cursor = self.input.cursor(&self.frame) };
        },
        else => {},
    }
    var fx = try self.input.handle(&self.frame, e, now_ms);
    if (fx.window) |action| if (self.innerWindows()) |w| if (e == .mouse_up) if (w.at(e.mouse_up.x, e.mouse_up.y)) |in| {
        in.act(action);
        fx.window = null;
    };
    self.drags.set(self.app, self.input.dragging.version);
    try self.app.graph.flush();
    if (fx.redraw) self.dirty = true;
    return fx;
}

/// Runs what a timed-out key sequence does; `input.deadline()` says when it is due.
pub fn tick(self: *Window, now_ms: i64) Error!void {
    const prev_window = self.app.active_window;
    self.app.active_window = self;
    defer self.app.active_window = prev_window;
    self.now_ms = now_ms;
    self.app.runTimers(now_ms);
    self.input.clipboard = self.app.clipboard;
    if (self.input.tick(&self.frame, now_ms).redraw) self.dirty = true;
    if (self.frame.wake_ms) |at| if (now_ms >= at) {
        self.frame.wake_ms = null;
        self.dirty = true;
    };
    try self.app.graph.flush();
}

/// When `tick` next has something to do.
pub fn deadline(self: *const Window) ?i64 {
    const a = self.input.deadline();
    const b = self.frame.wake_ms orelse return a;
    return if (a) |x| @min(x, b) else b;
}

/// Takes the window as assistive technology sees it, by the frame last drawn, into `tree`.
pub fn access(self: *const Window, tree: *a11y.Tree, title: []const u8) error{OutOfMemory}!void {
    try tree.update(.{ .frame = &self.frame, .title = title, .focus = self.input.focused });
}

/// Does to node `id` of the last tree what assistive technology asked; false when it is gone or
/// does not take it.
pub fn act(self: *Window, id: u64, what: input_mod.Act, now_ms: i64) Error!bool {
    const turn: Turn = .begin(self, now_ms);
    defer turn.end();
    if (!try self.input.act(&self.frame, id, what, now_ms)) return false;
    try self.app.graph.flush();
    self.dirty = true;
    return true;
}

/// Runs `action` from where focus is, as a key bound to it does; whether something took it.
pub fn dispatch(self: *Window, action: element.Action, now_ms: i64) Error!bool {
    const turn: Turn = .begin(self, now_ms);
    defer turn.end();
    if (!self.input.dispatch(&self.frame, action)) return false;
    try self.app.graph.flush();
    self.dirty = true;
    return true;
}

/// While handlers run in the window: what they release outlives them, and timers they set count
/// from now.
const Turn = struct {
    app: *App,
    before: ?*Window,

    fn begin(w: *Window, now_ms: i64) Turn {
        const app = w.app;
        app.busy += 1;
        const t: Turn = .{ .app = app, .before = app.active_window };
        app.active_window = w;
        w.now_ms = now_ms;
        app.advanceClock(now_ms);
        w.input.clipboard = app.clipboard;
        return t;
    }

    fn end(t: Turn) void {
        t.app.active_window = t.before;
        t.app.rest();
    }
};

/// Builds the frame into `self.scene`, rasterizing glyphs into `atlas`.
pub fn draw(self: *Window, atlas: scene_mod.Atlas) Error!input_mod.Input.Effects {
    const z = trace.zone(@src(), "draw");
    defer z.end();
    const prev_window = self.app.active_window;
    self.app.active_window = self;
    defer self.app.active_window = prev_window;
    const app = self.app;
    if (self.innerWindows()) |w| w.sweep();
    app.busy += 1;
    defer app.rest();
    try app.texts.beginWindow(app.gpa, self.id);
    // A draw that fails partway leaves nothing pointing into trees it was replacing.
    errdefer self.frame.forgetTree();
    const t0 = self.ticks();
    try app.graph.flush();
    self.frames = app.frames;
    self.dirty = false;
    // Images that landed change the sizes of the boxes that show them.
    if (self.images != app.images.version) {
        self.images = app.images.version;
        self.frame.tree_valid = false;
    }
    // A frame that fails is drawn again from the start.
    errdefer self.dirty = true;
    if (self.reveals != app.reveals) {
        self.reveals = app.reveals;
        const r = app.last_reveal;
        if (!app.reduced_motion and r.ms > 0 and self.drawn)
            self.revealing = .{ .from = r.from orelse self.input.pointer orelse .{ self.size[0] / 2, self.size[1] / 2 }, .timing = .{ .start_ms = self.now_ms, .ms = r.ms, .ease = r.ease } };
    }
    _ = try self.input.notePath(&self.frame);
    _ = self.arena.reset(.retain_capacity);
    _ = app.handlers.reset(.retain_capacity);
    self.scene.next(&self.last);
    self.scene.scale = self.scale;
    self.scene.view = .{ .x = 0, .y = 0, .w = self.size[0], .h = self.size[1] };
    const layouts = self.frame.layouts;
    var root: *element.Element = undefined;
    var env: Frame.Env = undefined;
    var t1: u64 = undefined;
    // A list scrolled past the rows it built renders again for others, and the frame lays out
    // again, before anything paints.
    var tries: u8 = 0;
    while (true) : (tries += 1) {
        const shown = blk: {
            const zv = trace.zone(@src(), "views");
            defer zv.end();
            break :blk try app.shownRoot(self.root) orelse {
                self.frame.forgetTree();
                app.texts.endFrame(app.gpa);
                app.freeReleased(self.id);
                try self.scene.finish(app.gpa);
                return .{};
            };
        };
        root = shown.root;
        try self.addInner(shown.view, root);
        t1 = self.ticks();
        env = .{
            .gpa = app.gpa,
            .arena = self.arena.allocator(),
            .theme = &app.shown,
            .theme_version = app.theme_version,
            .reduced_motion = app.reduced_motion,
            .fonts = &app.fonts,
            .texts = &app.texts,
            .default_family = app.default_family,
            .viewport = self.size,
            .root_font_size = &self.frame.root_font_size,
            .scale = self.scale,
            .now_ms = self.now_ms,
            .states = self.input.states(),
            .states_version = self.input.states_version,
            .views = app.viewResolver(),
            .views_version = app.views_version,
            .root_view = @backingInt(shown.view),
            .caret = self.input.caretAt(self.now_ms),
            .screen = self.screen,
            .pointer = self.input.pointer,
            .ghost = self.input.dragging.ghost(self.scale),
        };
        const zl = trace.zone(@src(), "layout");
        defer zl.end();
        try self.frame.layoutTree(root, &env);
        // After layout: boxes rendered again get their ids there.
        env.selection = try element.selecting.highlight(&self.input.text_selection, env.arena, root);
        if (!self.frame.again or tries == 2) break;
    }
    // Rows still missing come with the frames that follow, unless they never settle.
    self.refills = if (self.frame.again) self.refills +| 1 else 0;
    if (self.refills > 0 and self.refills <= max_refills) self.dirty = true;
    const t2 = self.ticks();
    {
        const zp = trace.zone(@src(), "paint");
        defer zp.end();
        const circle = self.revealClip();
        if (circle) |c| {
            try self.scene.addFrozenFrame(app.gpa, .{ .x = 0, .y = 0, .w = self.size[0], .h = self.size[1] });
            try self.scene.pushClip(app.gpa, c, .{ .top_left = c.w / 2, .top_right = c.w / 2, .bottom_right = c.w / 2, .bottom_left = c.w / 2 });
        }
        try self.frame.paint(root, &env, &self.scene, atlas);
        if (circle != null) {
            self.scene.popClip();
            self.frame.animating = true;
        }
        if (self.inspector.on) try self.inspector.paint(&self.frame, self.input.pointer, self.stats, &env, &self.scene, atlas);
        try self.scene.finish(app.gpa);
    }
    if (self.frame.root_font_size != self.rem_signal.peek()) {
        self.rem_signal.set(app, self.frame.root_font_size);
        self.dirty = true;
    }
    self.drawn = true;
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
    if (self.input.revealFocus(&self.frame, self.now_ms)) self.dirty = true;
    self.input.keepScope(&self.frame);
    if (try self.input.notePath(&self.frame)) self.dirty = true;
    if (self.frame.tellEvents()) self.dirty = true;
    // What is under a still pointer may have moved.
    const fx = try self.input.afterPaint(&self.frame);
    if (fx.redraw) self.dirty = true;
    self.syncIme();
    app.freeReleased(self.id);
    return fx;
}

/// A transform may put a caret anywhere: as near as an integer goes.
fn pixel(v: f32) i32 {
    return std.math.lossyCast(i32, v);
}

/// Turns the platform's text input on while an input has focus, with the IME's window at
/// its caret, and off after.
fn syncIme(self: *Window) void {
    const rect = self.input.caretRect(&self.frame);
    const pressed = self.input.takeInputPressed();
    if ((rect != null) != self.ime_on) {
        self.ime_on = rect != null;
        self.pending.text_input = self.ime_on;
        self.ime_area = null;
    } else if (pressed and self.ime_on) self.pending.text_input = true;
    const r = rect orelse return;
    const area: TextInputArea = .{ .x = pixel(@floor(r.x)), .y = pixel(@floor(r.y)), .w = @max(1, pixel(@ceil(r.w))), .h = pixel(@ceil(r.h)) };
    if (self.ime_area == null or !std.meta.eql(self.ime_area.?, area)) {
        self.ime_area = area;
        self.pending.text_input_area = area;
    }
}

const testing = std.testing;
const Headless = @import("Headless.zig");
const ui = element.ui;

const Page = struct {
    const card: @import("style").Style = .{ .name = "card", .width = .px(80), .height = .px(40), .margin = .px(5), .padding = .px(4) };

    pub fn render(_: *Page, cx: *App.RenderCx) *element.Element {
        return ui.div(cx, .{}).child(ui.div(cx, .{ .class = &.{&card} }));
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

test "a reveal grows the new frame in a circle over the frozen old one" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const page = try app.view(Page, .{});
    var h: Headless = .init(app, page, .{ 300, 400 });
    defer h.deinit();
    try h.settle();
    try testing.expect(!h.window.wantsFreeze());
    app.reveal(.{ .from = .{ 0, 0 }, .ms = 100, .ease = .linear });
    try testing.expect(h.window.wantsFreeze());
    try h.settle();
    const frozen = scene_mod.Scene.texture_ids.frozen;
    try testing.expectEqual(frozen, h.window.scene.poly_sprites.items[0].texture);
    try testing.expect(h.window.needsFrame());
    try h.advance(50);
    // Half way to the far corner, 500 px off.
    const clip = h.window.scene.clips.items[h.window.scene.clips.items.len - 1];
    try testing.expectApproxEqAbs(@as(f32, 250), clip.bounds.w / 2, 0.01);
    try h.advance(60);
    try testing.expectEqual(null, h.window.revealing);
    for (h.window.scene.poly_sprites.items) |s| try testing.expect(s.texture != frozen);
    try testing.expect(!h.window.needsFrame());

    app.setReducedMotion(true);
    app.reveal(.{ .from = .{ 0, 0 } });
    try testing.expect(!h.window.wantsFreeze());
    try h.settle();
    try testing.expectEqual(null, h.window.revealing);
}

fn changes(w: *const Window) scene_mod.Changes {
    return .between(&w.scene, &w.last, .{ 300, 200 });
}

test "a frame is known to draw what the one before did until something shown changes" {
    const View = struct {
        width: f32 = 40,
        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            return ui.div(cx, .{ .style = .{ .width = .px(self.width), .height = .px(20), .background = .white } });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(View, .{});
    var h: Headless = .init(app, view, .{ 300, 200 });
    defer h.deinit();
    try h.settle();
    const w = &h.window;
    w.dirty = true;
    try h.settle();
    try testing.expect(w.scene.quads.items.len > 0);
    try testing.expect(changes(w).none());
    view.get(app).?.width = 41;
    view.notify(app);
    try h.settle();
    const c = changes(w);
    try testing.expect(!c.everywhere and c.touch(.{ .x0 = 40, .y0 = 0, .x1 = 41, .y1 = 20 }) and !c.touch(.{ .x0 = 0, .y0 = 100, .x1 = 300, .y1 = 200 }));
}

test "minimized and occluded windows pause animation frames until restored or exposed" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const page = try app.view(Page, .{});
    var h: Headless = .init(app, page, .{ 300, 200 });
    defer h.deinit();
    try h.settle();
    h.window.frame.animating = true;
    try testing.expect(h.window.needsFrame());

    _ = try h.window.handle(.{ .minimized = 0 }, 0);
    try testing.expect(!h.window.needsFrame());
    _ = try h.window.handle(.{ .restored = 0 }, 0);
    try testing.expect(h.window.needsFrame());

    _ = try h.window.handle(.{ .occluded = 0 }, 0);
    try testing.expect(!h.window.needsFrame());
    _ = try h.window.handle(.{ .exposed = 0 }, 0);
    try testing.expect(h.window.needsFrame());
}

test "per-window size and maximized signals stay isolated and inspector_hotkey is configurable" {
    const View = struct {
        w_seen: f32 = 0,
        max_seen: bool = false,
        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            self.w_seen = cx.windowSize()[0];
            self.max_seen = cx.isMaximized();
            return ui.div(cx, .{});
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v1 = try app.view(View, .{});
    const v2 = try app.view(View, .{});
    var h1: Headless = .init(app, v1, .{ 300, 200 });
    defer h1.deinit();
    var h2: Headless = .init(app, v2, .{ 500, 400 });
    defer h2.deinit();
    try h1.settle();
    try h2.settle();
    try testing.expectEqual(@as(f32, 300), v1.get(app).?.w_seen);
    try testing.expectEqual(@as(f32, 500), v2.get(app).?.w_seen);

    h1.window.resize(.{ 640, 480 }, 1);
    h1.window.setMaximized(true);
    try h1.settle();
    try testing.expectEqual(@as(f32, 640), v1.get(app).?.w_seen);
    try testing.expect(v1.get(app).?.max_seen);
    try testing.expectEqual(@as(f32, 500), v2.get(app).?.w_seen);
    try testing.expect(!v2.get(app).?.max_seen);

    // Disabling inspector_hotkey prevents F12 from opening inspector.
    h1.window.inspector_hotkey = null;
    try h1.press("f12");
    try testing.expect(!h1.window.inspector.on);

    // Custom inspector hotkey (ctrl-shift-i) opens inspector.
    h1.window.inspector_hotkey = try input_mod.Keystroke.parse("ctrl-shift-i");
    try h1.press("ctrl-shift-i");
    try testing.expect(h1.window.inspector.on);
}

test "wake event marks the window dirty and requests redraw" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const page = try app.view(Page, .{});
    var h: Headless = .init(app, page, .{ 300, 200 });
    defer h.deinit();
    try h.settle();
    try testing.expect(!h.window.needsFrame());

    const fx = try h.window.handle(.wake, 0);
    try testing.expect(fx.redraw);
    try testing.expect(h.window.dirty);
    try testing.expect(h.window.needsFrame());
}

test "a timer scheduled by a handler after a long idle counts from the event, not the last tick" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const page = try app.view(Page, .{});
    var h: Headless = .init(app, page, .{ 300, 200 });
    defer h.deinit();
    try h.settle();
    const Hit = struct {
        n: u32 = 0,
        fn f(self: *@This()) void {
            self.n += 1;
        }
    };
    var hit: Hit = .{};
    // Ten idle seconds, then an event whose handler schedules a three-second timer.
    _ = try h.window.handle(.wake, 10_000);
    _ = try app.after(3000, &hit, Hit.f);
    try h.window.tick(10_001);
    try testing.expectEqual(@as(u32, 0), hit.n);
    try h.window.tick(13_000);
    try testing.expectEqual(@as(u32, 1), hit.n);
}

const Labelled = struct {
    const card: @import("style").Style = .{ .width = .px(80), .padding = .px(4), .transition = &.{.{ .props = .{ .opacity = true }, .ms = 100 }} };

    pub fn render(_: *Labelled, cx: *App.RenderCx) *element.Element {
        return ui.div(cx, .{}).child(ui.div(cx, .{ .class = &.{&card} }).child(ui.text(cx, .{}, "Hello, frames")));
    }
};

test "a frame that runs out of memory anywhere is dropped, and the next one draws what it would have" {
    const want = blk: {
        const app = try App.create(testing.allocator, .{});
        defer app.destroy();
        var h: Headless = .init(app, try app.view(Labelled, .{}), .{ 300, 200 });
        defer h.deinit();
        try h.settle();
        break :blk try h.dumpAlloc(testing.allocator);
    };
    defer testing.allocator.free(want);

    // The first frame of a new window allocates the most: fail each of its allocations in turn.
    var k: usize = 0;
    while (true) : (k += 1) {
        var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
        const app = try App.create(failing.allocator(), .{});
        defer app.destroy();
        var h: Headless = .init(app, try app.view(Labelled, .{}), .{ 300, 200 });
        defer h.deinit();
        failing.fail_index = failing.alloc_index + k;
        const failed = if (h.window.draw(Headless.null_atlas)) |_| false else |err| blk: {
            try testing.expectEqual(error.OutOfMemory, err);
            try testing.expect(h.window.needsFrame());
            break :blk true;
        };
        failing.fail_index = std.math.maxInt(usize);
        try h.settle();
        const got = try h.dumpAlloc(testing.allocator);
        defer testing.allocator.free(got);
        try testing.expectEqualStrings(want, got);
        if (!failed) break;
    }
    try testing.expect(k > 20);
}
