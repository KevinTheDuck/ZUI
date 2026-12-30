//! Runs an app without a window or a GPU, for tests. Simulated input is processed in the same way
//! as in a real window, and each input is followed by the frames it causes. `dump` writes the
//! layout tree as text for snapshot tests.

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
/// Each is drawn on a device of its own.
pictures: u32 = 0,

pub const Error = Window.Error || error{InvalidKey};
pub const Role = element.A11y.Role;

pub fn init(app: *App, root: anytype, size: [2]f32) Headless {
    return .{ .window = .init(app, root, size, 1) };
}

pub fn deinit(self: *Headless) void {
    if (self.tree) |*t| t.deinit();
    self.window.deinit();
}

/// Renders frames until nothing changes.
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

/// Double-clicks at a point.
pub fn doubleClick(self: *Headless, x: f32, y: f32) Error!void {
    try self.click(x, y);
    try self.pointer(x, y, 2, .{}, .{ x, y });
}

/// Clicks the secondary button at a point.
pub fn rightClick(self: *Headless, x: f32, y: f32) Error!void {
    try self.clickWith(.right, x, y);
}

/// Clicks the middle button at a point. On Linux, this pastes the primary selection into an input.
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

/// Presses the primary button at a point, moves to `to` and releases it. `clicks` is the number of
/// consecutive clicks.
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

/// Turns the wheel at a point. Positive values scroll down. Call `advance` to complete smooth
/// scrolling.
pub fn wheel(self: *Headless, x: f32, y: f32, notches: f32) Error!void {
    _ = try self.window.handle(.{ .mouse_wheel = .{ .window = 0, .x = x, .y = y, .dx = 0, .dy = notches * 120, .mods = .{} } }, self.now_ms);
    try self.settle();
}

/// Taps a point on a touch screen.
pub fn tap(self: *Headless, x: f32, y: f32) Error!void {
    try self.touch(.start, x, y);
    try self.touch(.end, x, y);
}

/// Performs a long press on a touch screen.
pub fn longPress(self: *Headless, x: f32, y: f32) Error!void {
    try self.touch(.start, x, y);
    try self.advance(600);
    try self.touch(.end, x, y);
}

/// Moves a finger from one point to another over `ms` milliseconds and lifts it. Call `advance` to
/// continue momentum scrolling.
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

/// Sends a single touch event.
pub fn touch(self: *Headless, phase: core.event.Touch.Phase, x: f32, y: f32) Error!void {
    _ = try self.window.handle(.{ .touch = .{ .window = 0, .finger = 1, .x = x, .y = y, .phase = phase } }, self.now_ms);
    try self.settle();
}

/// Performs a pinch gesture on a touchpad with the given scale factor.
pub fn pinch(self: *Headless, x: f32, y: f32, scale: f32) Error!void {
    for ([_]core.event.Pinch.Phase{ .start, .move, .end }) |phase| {
        _ = try self.window.handle(.{ .pinch = .{ .window = 0, .x = x, .y = y, .phase = phase, .scale = if (phase == .move) scale else 1, .mods = .{} } }, self.now_ms);
    }
    try self.settle();
}

/// Presses keys separated by spaces, such as "tab", "ctrl-s" or "g g".
pub fn press(self: *Headless, keys: []const u8) Error!void {
    var it = std.mem.tokenizeScalar(u8, keys, ' ');
    while (it.next()) |name| {
        const ks = try input.Keystroke.parse(name);
        _ = try self.window.handle(.{ .key_down = .{ .window = 0, .code = ks.code, .mods = ks.mods, .repeat = false } }, self.now_ms);
        try self.settle();
    }
}

/// Releases a key, such as "a" or "ctrl-s".
pub fn keyUp(self: *Headless, name: []const u8) Error!void {
    const ks = try input.Keystroke.parse(name);
    _ = try self.window.handle(.{ .key_up = .{ .window = 0, .code = ks.code, .mods = ks.mods, .repeat = false } }, self.now_ms);
    try self.settle();
}

/// Sends text input to the focused element.
pub fn textInput(self: *Headless, s: []const u8) Error!void {
    _ = try self.window.handle(.{ .text_input = .{ .window = 0, .text = s } }, self.now_ms);
    try self.settle();
}

/// Sends an IME composition event to the focused element.
pub fn textEditing(self: *Headless, s: []const u8, start: i32, length: i32) Error!void {
    _ = try self.window.handle(.{ .text_editing = .{ .window = 0, .text = s, .start = start, .length = length } }, self.now_ms);
    try self.settle();
}

/// Presses and holds the primary button at a point. Use `move` to drag and `release` to release it.
pub fn hold(self: *Headless, x: f32, y: f32) Error!void {
    _ = try self.window.handle(.{ .mouse_moved = .{ .window = 0, .x = x, .y = y, .mods = .{} } }, self.now_ms);
    _ = try self.window.handle(.{ .mouse_down = .{ .window = 0, .x = x, .y = y, .button = .left, .clicks = 1, .mods = .{} } }, self.now_ms);
    try self.settle();
}

pub fn release(self: *Headless, x: f32, y: f32) Error!void {
    _ = try self.window.handle(.{ .mouse_up = .{ .window = 0, .x = x, .y = y, .button = .left, .clicks = 1, .mods = .{} } }, self.now_ms);
    try self.settle();
}

/// Drops files from another app at a point.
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

/// Returns the data offered to other apps by an element that was dragged out of the window, or
/// null.
pub fn draggedOut(self: *const Headless) ?core.event.DragOut {
    return if (self.window.input.dragging.isOut()) self.window.input.dragging.out else null;
}

/// Drops the dragged data outside of the window. `taken` is whether another app accepted it.
pub fn dropOutside(self: *Headless, taken: bool) Error!void {
    _ = try self.window.handle(.{ .drag_out_done = .{ .window = 0, .dropped = taken } }, self.now_ms);
    try self.settle();
}

/// Waits for pending images to load, then renders.
pub fn loadImages(self: *Headless) Error!void {
    _ = self.window.app.landImages(true);
    try self.settle();
}

/// Waits for running jobs to finish, calls their handlers, then renders.
pub fn finishTasks(self: *Headless) Error!void {
    _ = self.window.app.landTasks(true);
    try self.settle();
}

/// Advances the clock by `ms` milliseconds.
pub fn advance(self: *Headless, ms: i64) Error!void {
    self.now_ms += ms;
    try self.window.tick(self.now_ms);
    try self.settle();
}

/// Writes the layout tree, one element per line: kind, text, role and accessible name in brackets,
/// followed by position and size in logical pixels.
pub fn dump(self: *Headless, w: *std.Io.Writer) (Error || std.Io.Writer.Error)!void {
    const shown = try self.window.app.shownRoot(self.window.root) orelse return;
    try dumpElement(shown.root, 0, w);
}

pub fn dumpAlloc(self: *Headless, gpa: std.mem.Allocator) Error![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    self.dump(&out.writer) catch |e| switch (e) {
        error.WriteFailed => return error.OutOfMemory,
        else => |other| return other,
    };
    return out.toOwnedSlice();
}

/// Returns the accessibility tree. Valid until the next call that changes the window.
pub fn access(self: *Headless) error{OutOfMemory}!*const a11y.Tree {
    if (self.tree == null) self.tree = .init(self.window.app.gpa);
    try self.window.access(&self.tree.?, "");
    return &self.tree.?;
}

/// Returns the accessibility tree as text, one element per line, such as `button "Save" focused`.
/// Caller owns the returned memory.
pub fn accessText(self: *Headless, gpa: std.mem.Allocator) error{OutOfMemory}![]u8 {
    var out: std.Io.Writer.Allocating = .init(gpa);
    defer out.deinit();
    (try self.access()).dump(&out.writer) catch return error.OutOfMemory;
    return out.toOwnedSlice();
}

/// Clicks the element with this role and name: `try h.clickOn(.button, "Save")`.
pub fn clickOn(self: *Headless, role: Role, name: []const u8) (Error || error{NotThere})!void {
    try self.act(role, name, .click);
}

/// Replaces the text of the input named `name` with `s` and leaves it focused.
pub fn fill(self: *Headless, role: Role, name: []const u8, s: []const u8) (Error || error{NotThere})!void {
    try self.act(role, name, .focus);
    try self.act(role, name, .{ .set_text = s });
}

/// Performs an accessibility action on the element with this role and name.
pub fn act(self: *Headless, role: Role, name: []const u8, what: input.Act) (Error || error{NotThere})!void {
    const n = (try self.access()).find(role, name) orelse return error.NotThere;
    const did = if (n.link) |l| try self.window.act(l[0], .{ .link = l[1] }, self.now_ms) else try self.window.act(n.id, what, self.now_ms);
    if (!did) return error.NotThere;
    try self.settle();
}

/// Selects the item named `text` in the tray menu or the app's menus.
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

/// Clicks the notification with this title and removes it.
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
    /// The number of device pixels per logical pixel.
    scale: f32 = 1,
    /// The background color. The background color of the current look when null.
    background: ?Color = null,
};

/// Renders the window and saves it to `path` as a PNG file: `try h.savePicture(io, "settings.png",
/// .{ .scale = 2 })`. Requires a GPU or a software Vulkan driver.
pub fn savePicture(self: *Headless, io: std.Io, path: []const u8, opts: Picture) !void {
    const gpa = self.window.app.gpa;
    var platform = try Platform.init();
    defer platform.deinit();
    var renderer = try Renderer.initHeadless(gpa, .{});
    defer renderer.deinit();
    renderer.device.restarts = self.pictures;
    self.pictures += 1;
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
