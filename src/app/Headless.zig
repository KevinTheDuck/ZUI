//! Drives a window without a platform or GPU, for tests: pointer moves, clicks and keys go
//! through the same input as a real window, each followed by the frames they cause, and
//! `dump` writes the laid-out tree as text to compare against an expected snapshot.

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const element = @import("element");
const input = @import("input");
const a11y = @import("a11y");
const App = @import("App.zig");
const Window = @import("Window.zig");
const Element = element.Element;
const Color = core.Color;
const Platform = @import("platform").Platform;
const Renderer = @import("render").Renderer;

const Headless = @This();

window: Window,
now_ms: i64 = 0,
/// See `access`.
tree: ?a11y.Tree = null,

pub const Error = Window.Error || error{InvalidKey};
pub const Role = element.A11y.Role;

pub fn init(app: *App, root: anytype, size: [2]f32) Headless {
    return .{ .window = .init(app, root, size, 1) };
}

pub fn deinit(self: *Headless) void {
    if (self.tree) |*t| t.deinit();
    self.window.deinit();
}

/// Draws frames until nothing changes (a still pointer over a moved tree takes a second).
pub fn settle(self: *Headless) Error!void {
    try self.window.app.graph.flush();
    _ = self.window.app.landImages(false);
    _ = self.window.app.landTasks(false);
    var i: u8 = 0;
    while (self.window.needsFrame() and i < 4) : (i += 1) _ = try self.window.draw(null_atlas);
}

pub fn move(self: *Headless, x: f32, y: f32) Error!void {
    _ = try self.window.handle(.{ .mouse_moved = .{ .window = 0, .x = x, .y = y, .mods = .{} } }, self.now_ms);
    try self.settle();
}

pub fn click(self: *Headless, x: f32, y: f32) Error!void {
    const b: core.event.Button = .{ .window = 0, .x = x, .y = y, .button = .left, .clicks = 1, .mods = .{} };
    _ = try self.window.handle(.{ .mouse_moved = .{ .window = 0, .x = x, .y = y, .mods = .{} } }, self.now_ms);
    _ = try self.window.handle(.{ .mouse_down = b }, self.now_ms);
    _ = try self.window.handle(.{ .mouse_up = b }, self.now_ms);
    try self.settle();
}

/// Two clicks in a row at a point.
pub fn doubleClick(self: *Headless, x: f32, y: f32) Error!void {
    try self.click(x, y);
    try self.pointer(x, y, 2, .{}, .{ x, y });
}

/// Clicks the secondary button at a point, as a context menu opens.
pub fn rightClick(self: *Headless, x: f32, y: f32) Error!void {
    try self.clickWith(.right, x, y);
}

/// Clicks the middle button at a point, which pastes in an input what was last selected.
pub fn middleClick(self: *Headless, x: f32, y: f32) Error!void {
    try self.clickWith(.middle, x, y);
}

fn clickWith(self: *Headless, button: core.event.MouseButton, x: f32, y: f32) Error!void {
    const b: core.event.Button = .{ .window = 0, .x = x, .y = y, .button = button, .clicks = 1, .mods = .{} };
    _ = try self.window.handle(.{ .mouse_moved = .{ .window = 0, .x = x, .y = y, .mods = .{} } }, self.now_ms);
    _ = try self.window.handle(.{ .mouse_down = b }, self.now_ms);
    _ = try self.window.handle(.{ .mouse_up = b }, self.now_ms);
    try self.settle();
}

/// Presses the primary button at a point, as the `clicks`th click in a row, and moves to `to`
/// with it held before releasing: a drag, or a click when `to` is the same point.
pub fn pointer(self: *Headless, x: f32, y: f32, clicks: u8, mods: core.event.Mods, to: [2]f32) Error!void {
    const down: core.event.Button = .{ .window = 0, .x = x, .y = y, .button = .left, .clicks = clicks, .mods = mods };
    _ = try self.window.handle(.{ .mouse_moved = .{ .window = 0, .x = x, .y = y, .mods = mods } }, self.now_ms);
    _ = try self.window.handle(.{ .mouse_down = down }, self.now_ms);
    try self.settle();
    var up = down;
    up.x, up.y = to;
    _ = try self.window.handle(.{ .mouse_moved = .{ .window = 0, .x = to[0], .y = to[1], .mods = mods } }, self.now_ms);
    _ = try self.window.handle(.{ .mouse_up = up }, self.now_ms);
    try self.settle();
}

/// Turns the wheel at a point by `notches` (positive scrolls down); `advance` lets the smooth
/// scroll run.
pub fn wheel(self: *Headless, x: f32, y: f32, notches: f32) Error!void {
    _ = try self.window.handle(.{ .mouse_wheel = .{ .window = 0, .x = x, .y = y, .dx = 0, .dy = notches * 120, .mods = .{} } }, self.now_ms);
    try self.settle();
}

/// Taps a point with a finger on a touch screen, which clicks what is there.
pub fn tap(self: *Headless, x: f32, y: f32) Error!void {
    try self.touch(.start, x, y);
    try self.touch(.end, x, y);
}

/// Holds a finger on a point until it does what that does there, and lifts it.
pub fn longPress(self: *Headless, x: f32, y: f32) Error!void {
    try self.touch(.start, x, y);
    try self.advance(600);
    try self.touch(.end, x, y);
}

/// Moves a finger from one point to another over `ms`, at a steady speed, and lifts it there;
/// `advance` lets what it scrolled go on.
pub fn swipe(self: *Headless, from: [2]f32, to: [2]f32, ms: u32) Error!void {
    try self.touch(.start, from[0], from[1]);
    const steps = @max(1, ms / 16);
    for (1..steps + 1) |i| {
        const f = @as(f32, @floatFromInt(i)) / @as(f32, @floatFromInt(steps));
        try self.advance(@divFloor(ms, steps));
        try self.touch(.move, from[0] + (to[0] - from[0]) * f, from[1] + (to[1] - from[1]) * f);
    }
    try self.touch(.end, to[0], to[1]);
}

/// One step of a finger on a touch screen.
pub fn touch(self: *Headless, phase: core.event.Touch.Phase, x: f32, y: f32) Error!void {
    _ = try self.window.handle(.{ .touch = .{ .window = 0, .finger = 1, .x = x, .y = y, .phase = phase } }, self.now_ms);
    try self.settle();
}

/// Spreads two fingers on a touchpad with the pointer at a point, to `scale` times as far.
pub fn pinch(self: *Headless, x: f32, y: f32, scale: f32) Error!void {
    for ([_]core.event.Pinch.Phase{ .start, .move, .end }) |phase| {
        _ = try self.window.handle(.{ .pinch = .{ .window = 0, .x = x, .y = y, .phase = phase, .scale = if (phase == .move) scale else 1, .mods = .{} } }, self.now_ms);
    }
    try self.settle();
}

/// Presses keystrokes separated by spaces: "tab", "ctrl-s", "g g".
pub fn press(self: *Headless, keys: []const u8) Error!void {
    var it = std.mem.tokenizeScalar(u8, keys, ' ');
    while (it.next()) |name| {
        const ks = try input.Keystroke.parse(name);
        _ = try self.window.handle(.{ .key_down = .{ .window = 0, .code = ks.code, .mods = ks.mods, .repeat = false } }, self.now_ms);
        try self.settle();
    }
}

/// Releases a single keystroke name (e.g. "a", "ctrl-s").
pub fn keyUp(self: *Headless, name: []const u8) Error!void {
    const ks = try input.Keystroke.parse(name);
    _ = try self.window.handle(.{ .key_up = .{ .window = 0, .code = ks.code, .mods = ks.mods, .repeat = false } }, self.now_ms);
    try self.settle();
}

/// Sends a committed UTF-8 text input event to the focused element.
pub fn textInput(self: *Headless, s: []const u8) Error!void {
    _ = try self.window.handle(.{ .text_input = .{ .window = 0, .text = s } }, self.now_ms);
    try self.settle();
}

/// Sends an IME composition editing event to the focused element.
pub fn textEditing(self: *Headless, s: []const u8, start: i32, length: i32) Error!void {
    _ = try self.window.handle(.{ .text_editing = .{ .window = 0, .text = s, .start = start, .length = length } }, self.now_ms);
    try self.settle();
}

/// Presses the primary button at a point and holds it: `move` then drags, until `release`.
pub fn hold(self: *Headless, x: f32, y: f32) Error!void {
    _ = try self.window.handle(.{ .mouse_moved = .{ .window = 0, .x = x, .y = y, .mods = .{} } }, self.now_ms);
    _ = try self.window.handle(.{ .mouse_down = .{ .window = 0, .x = x, .y = y, .button = .left, .clicks = 1, .mods = .{} } }, self.now_ms);
    try self.settle();
}

pub fn release(self: *Headless, x: f32, y: f32) Error!void {
    _ = try self.window.handle(.{ .mouse_up = .{ .window = 0, .x = x, .y = y, .button = .left, .clicks = 1, .mods = .{} } }, self.now_ms);
    try self.settle();
}

/// Drags files from another app to a point and drops them.
pub fn dropFiles(self: *Headless, x: f32, y: f32, paths: []const []const u8) Error!void {
    _ = try self.window.handle(.{ .drop_moved = .{ .window = 0, .x = x, .y = y, .mods = .{} } }, self.now_ms);
    try self.settle();
    _ = try self.window.handle(.{ .dropped = .{ .window = 0, .x = x, .y = y, .paths = paths } }, self.now_ms);
    try self.settle();
}

/// Drops text from another app at a point.
pub fn dropText(self: *Headless, x: f32, y: f32, s: []const u8) Error!void {
    _ = try self.window.handle(.{ .dropped = .{ .window = 0, .x = x, .y = y, .text = s } }, self.now_ms);
    try self.settle();
}

/// What a box dragged out of the window (`hold`, then `move` past its edge) offers other apps;
/// null when none is out.
pub fn draggedOut(self: *const Headless) ?core.event.DragOut {
    return if (self.window.input.dragging.isOut()) self.window.input.dragging.out else null;
}

/// Lets go of what is dragged out over another app, which takes it or does not.
pub fn dropOutside(self: *Headless, taken: bool) Error!void {
    _ = try self.window.handle(.{ .drag_out_done = .{ .window = 0, .dropped = taken } }, self.now_ms);
    try self.settle();
}

/// Waits for the images asked for to load, and draws with them.
pub fn loadImages(self: *Headless) Error!void {
    _ = self.window.app.landImages(true);
    try self.settle();
}

/// Waits for the jobs running off the UI thread, lands them, and draws.
pub fn finishTasks(self: *Headless) Error!void {
    _ = self.window.app.landTasks(true);
    try self.settle();
}

/// Lets time pass, for key sequences that time out and smooth scrolls.
pub fn advance(self: *Headless, ms: i64) Error!void {
    self.now_ms += ms;
    try self.window.tick(self.now_ms);
    try self.settle();
}

/// The laid-out tree, one box per line, indented by depth: kind, text, role and accessible
/// name in brackets, then x, y, width and height in logical pixels.
pub fn dump(self: *Headless, w: *std.Io.Writer) (Error || std.Io.Writer.Error)!void {
    const shown = try self.window.app.shownRoot(self.window.root) orelse return;
    try dumpElement(shown.root, 0, w);
}

pub fn dumpAlloc(self: *Headless, gpa: std.mem.Allocator) (Error || std.Io.Writer.Error)![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    try self.dump(&out.writer);
    return out.toOwnedSlice();
}

/// The window as a screen reader has it: what is there by role, name and value. Good until the
/// next call that changes something.
pub fn access(self: *Headless) error{OutOfMemory}!*const a11y.Tree {
    if (self.tree == null) self.tree = .init(self.window.app.gpa);
    try self.window.access(&self.tree.?, "");
    return &self.tree.?;
}

/// `access` as text, a line for each: `button "Save" focused`. The caller frees it.
pub fn accessText(self: *Headless, gpa: std.mem.Allocator) error{OutOfMemory}![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    (try self.access()).dump(&out.writer) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

/// Clicks what has the role and name, wherever it is: `try h.clickOn(.button, "Save")`.
pub fn clickOn(self: *Headless, role: Role, name: []const u8) (Error || error{NotThere})!void {
    try self.act(role, name, .click);
}

/// Types `s` in place of what the input named `name` holds, and leaves focus in it.
pub fn fill(self: *Headless, role: Role, name: []const u8, s: []const u8) (Error || error{NotThere})!void {
    try self.act(role, name, .focus);
    try self.act(role, name, .{ .set_text = s });
}

/// Does to what has the role and name what a screen reader can.
pub fn act(self: *Headless, role: Role, name: []const u8, what: input.Act) (Error || error{NotThere})!void {
    const n = (try self.access()).find(role, name) orelse return error.NotThere;
    const did = if (n.link) |l| try self.window.act(l[0], .{ .link = l[1] }, self.now_ms) else try self.window.act(n.id, what, self.now_ms);
    if (!did) return error.NotThere;
    try self.settle();
}

/// Picks the item named `text` in the app's tray icon's menu or its menu bar, as the system
/// tells of one.
pub fn pickMenu(self: *Headless, text: []const u8) (Error || error{NotThere})!void {
    const m = &self.window.app.menus;
    const it = named(if (m.tray) |t| t.menu else &.{}, text) orelse for (m.bar) |menu| {
        if (named(menu.items, text)) |found| break found;
    } else return error.NotThere;
    if (it.disabled) return error.NotThere;
    _ = try self.window.dispatch(it.action orelse return error.NotThere, self.now_ms);
    try self.settle();
}

fn named(items: []const App.Menus.Menu.Item, text: []const u8) ?App.Menus.Menu.Item {
    for (items) |it| {
        if (std.mem.eql(u8, it.text, text)) return it;
        if (named(it.submenu, text)) |found| return found;
    }
    return null;
}

/// Clicks the notification the app showed with this title; it is gone then.
pub fn clickNotification(self: *Headless, title: []const u8) (Error || error{NotThere})!void {
    const m = &self.window.app.menus;
    const i = for (m.notices.items, 0..) |n, i| {
        if (std.mem.eql(u8, n.what.title, title)) break i;
    } else return error.NotThere;
    const n = m.notices.orderedRemove(i);
    defer m.freeNotice(n);
    if (m.clicked(n.id)) |a| _ = try self.window.dispatch(a, self.now_ms);
    try self.settle();
}

pub const Picture = struct {
    /// Pixels for each logical one.
    scale: f32 = 1,
    /// Behind what the view paints: the look's when null.
    background: ?Color = null,
};

/// Draws the window as it is now and writes it to `path` as a PNG: `try h.savePicture(io,
/// "settings.png", .{ .scale = 2 })`. Needs a GPU, or a software Vulkan driver.
pub fn savePicture(self: *Headless, io: std.Io, path: []const u8, opts: Picture) !void {
    const gpa = self.window.app.gpa;
    var platform = try Platform.init();
    defer platform.deinit();
    var renderer = try Renderer.initHeadless(gpa, .{});
    defer renderer.deinit();
    const size = self.window.size;
    self.window.resize(size, opts.scale);
    try self.settle();
    self.window.dirty = true;
    _ = try self.window.draw(renderer.atlas());
    const px: [2]u32 = .{ @intFromFloat(@round(size[0] * opts.scale)), @intFromFloat(@round(size[1] * opts.scale)) };
    const pixels = try renderer.snapshot(gpa, &self.window.scene, px, opts.background orelse self.window.app.shown.named.get(.background));
    defer gpa.free(pixels);
    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    var buf: [64 * 1024]u8 = undefined;
    var w = file.writer(io, &buf);
    try core.png.writeRgba(&w.interface, px[0], px[1], pixels);
    try w.interface.flush();
}

fn dumpElement(el: *const Element, depth: usize, w: *std.Io.Writer) std.Io.Writer.Error!void {
    if (el.computed.display == .none) return;
    try w.splatByteAll(' ', depth * 2);
    try w.writeAll(@tagName(el.kind));
    if (el.kind == .text) try w.print(" \"{s}\"", .{el.data.text});
    if (el.kind == .rich) {
        try w.writeAll(" \"");
        for (el.data.rich.spans) |s| try w.writeAll(s.text);
        try w.writeAll("\"");
    }
    if (el.a11y) |a| {
        try w.print(" [{t}", .{a.role});
        if (a.label) |l| try w.print(" \"{s}\"", .{l});
        if (a.toggled) |t| try w.print(" {t}", .{t});
        if (a.active) try w.writeAll(" active");
        if (a.range) |r| try w.print(" {d}", .{round(r.value)});
        try w.writeAll("]");
    }
    const b = el.bounds;
    try w.print(" {d} {d} {d}x{d}\n", .{ round(b.x), round(b.y), round(b.w), round(b.h) });
    var it = el.iterator();
    while (it.next()) |c| try dumpElement(c, depth + 1, w);
}

fn round(v: f32) f32 {
    return @round(v * 100) / 100;
}

/// An atlas that has every glyph already: text lays out and paints, nothing rasterizes.
pub const null_atlas: scene.Atlas = .{ .ptr = undefined, .vtable = &.{ .get = nullGet, .insert = nullInsert } };

fn nullGet(_: *anyopaque, key: scene.Atlas.Key) ?scene.Atlas.Tile {
    return .{ .kind = key.kind, .texture = 0, .uv = @splat(0), .size = .{ 0, 0 }, .origin = .{ 0, 0 } };
}

fn nullInsert(_: *anyopaque, key: scene.Atlas.Key, _: scene.Atlas.Bitmap) scene.Atlas.Error!scene.Atlas.Tile {
    return nullGet(undefined, key).?;
}
