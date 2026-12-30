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
    extern "zui" fn hold_pointer(on: bool) void;
    extern "zui" fn copy(text: [*]const u8, len: usize) bool;
    /// Puts what the user is pasting in `zui_room`; false when they are not.
    extern "zui" fn pasting() bool;
    extern "zui" fn ask_clipboard() void;
    /// Has the user choose files of the kinds in `accept`, as `.zip,.tar`: see `zui_chosen`.
    extern "zui" fn choose_files(id: u32, accept: ?[*]const u8, len: usize, many: bool) void;
    /// Puts the path of a file to be downloaded as `name` in `zui_room`.
    extern "zui" fn save_as(name: ?[*]const u8, len: usize) void;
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

const Told = enum(u32) { close, resized, scale_changed, exposed, seen, unseen, focus_lost, mouse_left, theme, motion, focus_gained };

export fn zui_event(what: Told) void {
    _ = take(switch (what) {
        .close => .quit,
        .resized => .{ .resized = Window.only },
        .scale_changed => .{ .scale_changed = Window.only },
        .exposed => .{ .exposed = Window.only },
        .seen => .{ .restored = Window.only },
        .unseen => .{ .occluded = Window.only },
        .focus_lost => .{ .focus_lost = Window.only },
        .focus_gained => .{ .focus_gained = Window.only },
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
export fn zui_touch(phase: u32, finger: u32, x: f32, y: f32, mods: u32) bool {
    return take(.{ .touch = .{ .window = Window.only, .finger = finger, .x = x, .y = y, .phase = switch (phase) {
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

/// Where the page puts `len` bytes for its next call, or what it was asked for.
export fn zui_room(len: usize) ?[*]u8 {
    room.clearRetainingCapacity();
    room.resize(room_gpa, len) catch return null;
    // Never null for no bytes.
    return if (len == 0) @ptrFromInt(1) else room.items.ptr;
}

var room: std.ArrayList(u8) = .empty;
const room_gpa = if (@import("builtin").link_libc) std.heap.c_allocator else std.heap.page_allocator;

/// Text typed, which also replaces `before` characters before the selection and `after` after it.
export fn zui_text(text: [*]const u8, len: usize, before: u32, after: u32) bool {
    return take(.{ .text_input = .{ .window = Window.only, .text = text[0..len], .before = before, .after = after } });
}

/// What an input method is composing, with its caret after `cursor` characters.
export fn zui_composing(text: [*]const u8, len: usize, cursor: i32) void {
    _ = take(.{ .text_editing = .{ .window = Window.only, .text = text[0..len], .start = cursor, .length = 0 } });
}

/// The selection moved, its start by `start` characters and its end by `end`.
export fn zui_selected(start: i32, end: i32) void {
    _ = take(.{ .text_selected = .{ .window = Window.only, .start = start, .end = end } });
}

export fn zui_paste(text: [*]const u8, len: usize) void {
    _ = take(.{ .pasted = .{ .window = Window.only, .text = text[0..len] } });
}

pub fn init() Error!Platform {
    return .{};
}

pub fn deinit(_: *Platform) void {}

/// The page has its own name.
pub fn setApp(_: [:0]const u8, _: [:0]const u8) void {}

/// The page's own files, which the browser keeps between visits: see `disk.js`.
pub fn dataDir(gpa: std.mem.Allocator, id: [:0]const u8) error{OutOfMemory}!?[]u8 {
    const dir = try std.fmt.allocPrint(gpa, "/data/{s}/", .{id});
    const cwd = 3;
    _ = std.os.wasi.path_create_directory(cwd, dir.ptr, dir.len);
    return dir;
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

pub fn holdPointer(_: *Platform, _: event.WindowId) void {
    page.hold_pointer(true);
}

pub fn releasePointer(_: *Platform) void {
    page.hold_pointer(false);
}

pub fn setClipboardText(_: *Platform, _: std.mem.Allocator, text: []const u8) Error!void {
    if (!page.copy(text.ptr, text.len)) return error.Clipboard;
}

pub fn setPrimarySelection(_: *Platform, _: std.mem.Allocator, _: []const u8) Error!void {
    return error.Clipboard;
}

pub fn primarySelection(_: *Platform, _: std.mem.Allocator) Error![]u8 {
    return error.Clipboard;
}

/// Only while the user pastes: at other times a browser gives it after asking them, if at all. See
/// `askClipboard`.
pub fn clipboardText(_: *Platform, gpa: std.mem.Allocator) Error![]u8 {
    if (!page.pasting()) return error.Clipboard;
    return gpa.dupe(u8, room.items);
}

/// Has the clipboard's text come as a `pasted` event.
pub fn askClipboard() void {
    page.ask_clipboard();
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

/// Files chosen are read into the page's own, and answered by their paths there. Where to save is
/// answered at once: what is written there is downloaded.
pub fn showFileDialog(gpa: std.mem.Allocator, _: ?*const Window, d: FileDialog, done: FileDialogDone, ctx: *anyopaque) error{OutOfMemory}!void {
    switch (d.kind) {
        .folder => {
            std.log.warn("a page cannot choose folders", .{});
            done(ctx, null);
        },
        .save => {
            const name = if (d.default) |p| std.fs.path.basenamePosix(std.mem.span(p)) else "";
            page.save_as(name.ptr, name.len);
            const path = try gpa.dupeSentinel(u8, room.items, 0);
            defer gpa.free(path);
            done(ctx, &.{path.ptr});
        },
        .open => {
            var accept: std.ArrayList(u8) = .empty;
            defer accept.deinit(gpa);
            for (d.filters) |f| {
                var it = std.mem.tokenizeScalar(u8, std.mem.span(f.pattern), ';');
                while (it.next()) |ext| if (std.mem.eql(u8, ext, "*")) {
                    accept.clearRetainingCapacity();
                    break;
                } else {
                    try accept.appendSlice(gpa, if (accept.items.len > 0) ",." else ".");
                    try accept.appendSlice(gpa, ext);
                };
            }
            const slot = for (&dialogs) |*s| {
                if (s.done == null) break s;
            } else return done(ctx, null);
            slot.* = .{ .done = done, .ctx = ctx };
            page.choose_files(@intCast(slot - &dialogs), accept.items.ptr, accept.items.len, d.many);
        },
    }
}

/// The dialogs that have not answered: a browser may not say that one closed.
var dialogs: [16]struct { done: ?FileDialogDone = null, ctx: *anyopaque = undefined } = @splat(.{});

/// The user chose `paths`, a zero between each two.
export fn zui_chosen(id: u32, paths: [*]const u8, len: usize, failed: bool) void {
    const d = dialogs[id];
    dialogs[id] = .{};
    const done = d.done orelse return;
    if (failed) return done(d.ctx, null);
    var list: Paths = .{};
    defer list.deinit();
    list.split(paths[0..len]) catch return done(d.ctx, null);
    done(d.ctx, list.each.items);
}

/// The paths in a list with zeros between them.
const Paths = struct {
    copy: []u8 = &.{},
    each: std.ArrayList([*:0]const u8) = .empty,

    fn split(self: *Paths, list: []const u8) error{OutOfMemory}!void {
        if (list.len == 0) return;
        self.copy = try room_gpa.alloc(u8, list.len + 1);
        @memcpy(self.copy[0..list.len], list);
        self.copy[list.len] = 0;
        var start: usize = 0;
        for (self.copy, 0..) |c, i| if (c == 0) {
            try self.each.append(room_gpa, self.copy[start..i :0].ptr);
            start = i + 1;
        };
    }

    fn deinit(self: *Paths) void {
        self.each.deinit(room_gpa);
        room_gpa.free(self.copy);
    }
};

/// Something dragged over the canvas from outside, or gone again; whether it can be dropped there.
export fn zui_drag(phase: enum(u32) { move, leave }, x: f32, y: f32, mods: u32) bool {
    return take(switch (phase) {
        .move => .{ .drop_moved = .{ .window = Window.only, .x = x, .y = y, .mods = modsOf(mods) } },
        .leave => .{ .drop_left = Window.only },
    });
}

/// `paths` as for `zui_chosen`.
export fn zui_drop(x: f32, y: f32, mods: u32, paths: [*]const u8, paths_len: usize, text: [*]const u8, len: usize) void {
    var list: Paths = .{};
    defer list.deinit();
    list.split(paths[0..paths_len]) catch {};
    var each: std.ArrayList([]const u8) = .empty;
    defer each.deinit(room_gpa);
    for (list.each.items) |p| each.append(room_gpa, std.mem.span(p)) catch break;
    _ = take(.{ .dropped = .{ .window = Window.only, .x = x, .y = y, .mods = modsOf(mods), .paths = each.items, .text = text[0..len] } });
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
