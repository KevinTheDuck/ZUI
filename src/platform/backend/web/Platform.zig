//! The page an app runs in. The page calls `zui_turn` for each step of the loop, which never
//! waits: what the loop would wait for is how long the page may leave it alone.

const std = @import("std");
const core = @import("core");
const event = core.event;
const asked = @import("../../desktop.zig");
const Window = @import("Window.zig");

const Platform = @This();
pub const FileDialog = asked.FileDialog;
pub const FileDialogDone = asked.FileDialogDone;
pub const Error = error{ PlatformInit, Clipboard, OutOfMemory };

/// What the page does for the app, in `zui.js`.
const page = struct {
    /// Leaves `main` where it is, with all on its stack, and calls `zui_turn` from then on.
    extern "zui" fn hold() noreturn;
    extern "zui" fn set_cursor(name: [*]const u8, len: usize) void;
    extern "zui" fn open_url(url: [*]const u8, len: usize) bool;
    extern "zui" fn prefers_dark() bool;
    extern "zui" fn prefers_less_motion() bool;
    /// Minutes the user's clock is ahead of UTC `seconds` after 1970 began.
    extern "zui" fn clock_ahead(seconds: f64) i32;
    /// Writes the user's two-letter country, or zeros; then the order of a date as a
    /// `Locale.Order`, and 1 for a clock of 24 hours.
    extern "zui" fn locale(to: *[4]u8) void;
};

/// The app's loop, which the page steps.
pub const Loop = struct {
    ctx: *anyopaque,
    /// Runs a step; false once the app ended.
    turn: *const fn (*anyopaque) bool,
    /// Handles an event; whether it did something in the app.
    take: *const fn (*anyopaque, event.Event) bool,
};

desktop: Desktop = .{},
cursor: event.Cursor = .default,

/// The loop, once `main` has started it.
var held: ?Loop = null;
/// How long the page may leave the loop alone, in milliseconds.
var rest: i32 = 0;
const until_event = -1;
const ended = -2;

/// Leaves `loop` to the page.
pub fn hold(loop: Loop) noreturn {
    held = loop;
    page.hold();
}

/// Runs a step. How many milliseconds until the next, unless something happens before; -1 when
/// only that needs one, -2 when the app has ended.
export fn zui_turn() i32 {
    const loop = held orelse return ended;
    rest = 0;
    if (loop.turn(loop.ctx)) return rest;
    held = null;
    return ended;
}

// The page tells of events as they come, in logical pixels from the canvas's top left. Where one
// can be for the page as well, the answer is whether the app took it.

fn take(e: event.Event) bool {
    const loop = held orelse return false;
    return loop.take(loop.ctx, e);
}

/// Keys follow macOS's customs: told before the app starts.
export fn zui_mac() void {
    event.browser_on_mac = true;
}

const Told = enum(u32) { close, resized, scale_changed, exposed, seen, unseen, focus_lost, mouse_left, theme, motion };

export fn zui_event(what: Told) void {
    _ = take(switch (what) {
        .close => .quit,
        .resized => .{ .resized = Window.only },
        .scale_changed => .{ .scale_changed = Window.only },
        .exposed => .{ .exposed = Window.only },
        .seen => .{ .restored = Window.only },
        .unseen => .{ .occluded = Window.only },
        .focus_lost => .{ .focus_lost = Window.only },
        .mouse_left => .{ .mouse_left = Window.only },
        .theme => .{ .system_theme = systemTheme() },
        .motion => .{ .reduced_motion = reducedMotion() },
    });
}

fn modsOf(bits: u32) event.Mods {
    return @bitCast(@as(u8, @truncate(bits)));
}

export fn zui_moved(x: f32, y: f32, mods: u32) void {
    _ = take(.{ .mouse_moved = .{ .window = Window.only, .x = x, .y = y, .mods = modsOf(mods) } });
}

/// `button` counts as the page's does: left, middle, right.
export fn zui_button(down: bool, x: f32, y: f32, button: u32, clicks: u32, mods: u32) void {
    const b: event.Button = .{
        .window = Window.only,
        .x = x,
        .y = y,
        .button = switch (button) {
            0 => .left,
            1 => .middle,
            2 => .right,
            else => .other,
        },
        .clicks = @intCast(std.math.clamp(clicks, 1, 255)),
        .mods = modsOf(mods),
    };
    _ = take(if (down) .{ .mouse_down = b } else .{ .mouse_up = b });
}

export fn zui_wheel(x: f32, y: f32, dx: f32, dy: f32, touchpad: bool, mods: u32) bool {
    return take(.{ .mouse_wheel = .{ .window = Window.only, .x = x, .y = y, .dx = dx, .dy = dy, .touchpad = touchpad, .mods = modsOf(mods) } });
}

/// `phase` counts as `event.Touch.Phase` does.
export fn zui_touch(phase: u32, finger: u32, x: f32, y: f32, mods: u32) void {
    _ = take(.{ .touch = .{ .window = Window.only, .finger = finger, .x = x, .y = y, .phase = switch (phase) {
        0 => .start,
        1 => .move,
        2 => .end,
        else => .cancel,
    }, .mods = modsOf(mods) } });
}

export fn zui_pinch(phase: u32, x: f32, y: f32, scale: f32, mods: u32) bool {
    return take(.{ .pinch = .{ .window = Window.only, .x = x, .y = y, .phase = switch (phase) {
        0 => .start,
        1 => .move,
        else => .end,
    }, .scale = scale, .mods = modsOf(mods) } });
}

export fn zui_key(down: bool, code: u32, mods: u32, repeat: bool, typed: bool) bool {
    const k: event.Key = .{ .window = Window.only, .code = @fromBackingInt(code), .mods = modsOf(mods), .repeat = repeat, .typed = typed };
    return take(if (down) .{ .key_down = k } else .{ .key_up = k });
}

/// A character typed.
export fn zui_char(char: u32) bool {
    var buf: [4]u8 = undefined;
    const n = std.unicode.utf8Encode(std.math.cast(u21, char) orelse return false, &buf) catch return false;
    return take(.{ .text_input = .{ .window = Window.only, .text = buf[0..n] } });
}

pub fn init() Error!Platform {
    return .{};
}

pub fn deinit(_: *Platform) void {}

/// The page has its own name.
pub fn setApp(_: [:0]const u8, _: [:0]const u8) void {}

/// A page has no folders.
pub fn dataDir(_: std.mem.Allocator, _: [:0]const u8) error{OutOfMemory}!?[]u8 {
    return null;
}

pub fn runtimeDir(_: std.mem.Allocator, _: [:0]const u8) error{OutOfMemory}!?[]u8 {
    return null;
}

pub fn loadFile(_: std.mem.Allocator, _: [:0]const u8) error{OutOfMemory}!?[]u8 {
    return null;
}

pub fn saveFile(_: [:0]const u8, _: []const u8) bool {
    return false;
}

/// CSS has them all, by the same names.
pub fn setCursor(self: *Platform, to: event.Cursor) void {
    if (to == self.cursor) return;
    self.cursor = to;
    switch (to) {
        inline else => |c| {
            const name = comptime name: {
                var css = @tagName(c)[0..].*;
                std.mem.replaceScalar(u8, &css, '_', '-');
                break :name css;
            };
            page.set_cursor(&name, name.len);
        },
    }
}

pub fn setClipboardText(_: *Platform, _: std.mem.Allocator, _: []const u8) Error!void {
    return error.Clipboard;
}

pub fn setPrimarySelection(_: *Platform, _: std.mem.Allocator, _: []const u8) Error!void {
    return error.Clipboard;
}

pub fn primarySelection(_: *Platform, _: std.mem.Allocator) Error![]u8 {
    return error.Clipboard;
}

pub fn clipboardText(_: *Platform, _: std.mem.Allocator) Error![]u8 {
    return error.Clipboard;
}

/// They are handled as they come, not here.
pub fn pollEvent(_: *Platform) ?event.Event {
    return null;
}

/// Does not wait: the page calls again after `ms`, or when something happens.
pub fn waitEventTimeout(_: *Platform, ms: i32) ?event.Event {
    rest = ms;
    return null;
}

pub fn waitEvent(self: *Platform) ?event.Event {
    return self.waitEventTimeout(until_event);
}

/// Has the page call again right away.
pub fn wake() void {
    rest = 0;
}

pub fn sleepNs(_: u64) void {}

/// Milliseconds on the page's clock, for timing input.
pub fn now(_: *const Platform) i64 {
    return @intCast(ticksNs() / std.time.ns_per_ms);
}

pub fn ticksNs() u64 {
    return clock(.MONOTONIC);
}

fn clock(id: std.os.wasi.clockid_t) u64 {
    var t: std.os.wasi.timestamp_t = 0;
    return if (std.os.wasi.clock_time_get(id, 1000, &t) == .SUCCESS) t else 0;
}

/// The date and time where the user is, now or `at` seconds after 1970 began.
pub fn dateTime(at: ?i64) core.DateTime {
    const s = at orelse @as(i64, @intCast(clock(.REALTIME) / std.time.ns_per_s));
    return .utc(s +| @as(i64, page.clock_ahead(@floatFromInt(s))) * std.time.s_per_min);
}

/// Sets how the user's browser writes dates, times and numbers, leaving the names.
pub fn readLocale(l: *core.Locale) void {
    var to: [4]u8 = @splat(0);
    page.locale(&to);
    if (to[0] != 0) l.setCountry(to[0..2]);
    l.setOrder(std.enums.fromInt(core.Locale.Order, to[2]) orelse return);
    l.hour24 = to[3] != 0;
}

pub fn systemTheme() event.SystemTheme {
    return if (page.prefers_dark()) .dark else .light;
}

pub fn reducedMotion() bool {
    return page.prefers_less_motion();
}

/// Opens `url` in a tab of its own.
pub fn openUrl(url: [*:0]const u8) bool {
    const s = std.mem.span(url);
    return page.open_url(s.ptr, s.len);
}

pub fn showFileDialog(_: std.mem.Allocator, _: ?*const Window, _: FileDialog, done: FileDialogDone, ctx: *anyopaque) error{OutOfMemory}!void {
    done(ctx, null);
}

pub fn startDragOut(_: *Platform, _: Window, _: event.DragOut) bool {
    return false;
}

pub fn endDragOut(_: *Platform, _: event.WindowId) void {}

/// A page has no tray and no menu bar.
const Desktop = struct {
    pub fn setTray(_: *Desktop, _: ?asked.Tray) bool {
        return false;
    }
    pub fn inTray(_: *const Desktop) bool {
        return false;
    }
    pub fn setMenus(_: *Desktop, _: []const asked.MenuItem) void {}
    pub fn notify(_: *Desktop, _: asked.Notification) bool {
        return false;
    }
};

test "what the page tells comes as events, and says whether the app took it" {
    const App = struct {
        last: ?event.Event = null,

        fn turn(_: *anyopaque) bool {
            return true;
        }
        fn take(ctx: *anyopaque, e: event.Event) bool {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.last = e;
            return e == .key_down;
        }
    };
    var app: App = .{};
    try std.testing.expect(!zui_key(true, 'a', 0, false, false));
    held = .{ .ctx = &app, .turn = App.turn, .take = App.take };
    defer held = null;
    try std.testing.expect(zui_key(true, 'a', 0b0110, false, false));
    try std.testing.expectEqual(event.Mods{ .ctrl = true, .alt = true }, app.last.?.key_down.mods);
    try std.testing.expect(!zui_key(false, 'a', 0, false, false));
    zui_button(true, 3, 4, 2, 0, 1);
    try std.testing.expectEqual(event.Button{ .window = Window.only, .x = 3, .y = 4, .button = .right, .clicks = 1, .mods = .{ .shift = true } }, app.last.?.mouse_down);
    zui_event(.unseen);
    try std.testing.expectEqual(event.Event{ .occluded = Window.only }, app.last.?);
}

test "waiting tells how long the page may leave the loop alone" {
    var p = try init();
    _ = p.waitEventTimeout(40);
    try std.testing.expectEqual(40, rest);
    _ = p.waitEvent();
    try std.testing.expectEqual(until_event, rest);
    wake();
    try std.testing.expectEqual(0, rest);
}
