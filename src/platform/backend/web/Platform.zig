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
};

desktop: Desktop = .{},

/// The loop, once `main` has started it.
var held: ?struct { ctx: *anyopaque, turn: *const fn (*anyopaque) bool } = null;
/// Whether the canvas has lost what was drawn on it.
var exposed = false;
/// How long the page may leave the loop alone, in milliseconds.
var rest: i32 = 0;
const until_event = -1;
const ended = -2;

/// Gives the page `turn`, a step of the loop, false once the app ended.
pub fn hold(ctx: *anyopaque, turn: *const fn (*anyopaque) bool) noreturn {
    held = .{ .ctx = ctx, .turn = turn };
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

/// Has the canvas drawn again at the next step.
export fn zui_exposed() void {
    exposed = true;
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

pub fn setCursor(_: *Platform, _: event.Cursor) void {}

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

pub fn pollEvent(_: *Platform) ?event.Event {
    if (!exposed) return null;
    exposed = false;
    return .{ .exposed = Window.only };
}

/// Does not wait: the page calls again after `ms`, or when something happens. With an event, that
/// is right away, as what it changes may need another step.
pub fn waitEventTimeout(self: *Platform, ms: i32) ?event.Event {
    if (self.pollEvent()) |e| return e;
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

/// The date and time, now or `at` seconds after 1970 began, in UTC.
pub fn dateTime(at: ?i64) core.DateTime {
    const s = at orelse @as(i64, @intCast(clock(.REALTIME) / std.time.ns_per_s));
    const in_day: u32 = @intCast(@mod(s, std.time.s_per_day));
    return .{
        .date = .fromDays(std.math.lossyCast(i32, @divFloor(s, std.time.s_per_day))),
        .time = .{ .hour = @intCast(in_day / 3600), .minute = @intCast(in_day / 60 % 60), .second = @intCast(in_day % 60) },
    };
}

pub fn readLocale(_: *core.Locale) void {}

pub fn systemTheme() event.SystemTheme {
    return .unknown;
}

pub fn openUrl(_: [*:0]const u8) bool {
    return false;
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

test "a date and time from seconds" {
    const t = dateTime(1_000_000_000);
    try std.testing.expectEqual(core.Date.of(2001, 9, 9).?, t.date);
    try std.testing.expectEqual(core.Time.of(1, 46, 40).?, t.time);
    try std.testing.expectEqual(core.Date.of(1969, 12, 31).?, dateTime(-1).date);
}

test "a canvas that lost its picture is drawn again, once" {
    var p = try init();
    zui_exposed();
    try std.testing.expectEqual(event.Event{ .exposed = Window.only }, p.pollEvent());
    try std.testing.expectEqual(null, p.pollEvent());
}

test "waiting tells how long the page may leave the loop alone" {
    var p = try init();
    _ = p.waitEventTimeout(40);
    try std.testing.expectEqual(40, rest);
    _ = p.waitEvent();
    try std.testing.expectEqual(until_event, rest);
    rest = 0;
    zui_exposed();
    try std.testing.expect(p.waitEvent() != null);
    try std.testing.expectEqual(0, rest);
    wake();
    try std.testing.expectEqual(0, rest);
}
