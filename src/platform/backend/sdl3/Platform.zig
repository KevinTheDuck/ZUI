//! SDL: events, clipboard, dialogs, cursors and displays.

const std = @import("std");
const builtin = @import("builtin");
const c = @import("sdl3");
const core = @import("core");
const event = core.event;
const Event = event.Event;

const Window = @import("Window.zig");
const DragSource = @import("DragSource.zig");
const Desktop = @import("Desktop.zig");
const asked = @import("../../desktop.zig");
const Platform = @This();
/// Or another system with Wayland or X11.
const linux = builtin.os.tag != .windows and builtin.os.tag != .macos;
pub const FileDialog = asked.FileDialog;
pub const FileDialogDone = asked.FileDialogDone;

cursors: [@typeInfo(event.Cursor).@"enum".field_names.len]?*c.SDL_Cursor = @splat(null),
cursor: event.Cursor = .default,
/// The text an event carries: as long as Windows lets a dropped file's path be.
event_buf: [32 << 10]u8 = undefined,
/// The files and text of a drop, which SDL gives one by one, until the next drop.
drop_arena: std.heap.ArenaAllocator = .init(std.heap.c_allocator),
drop_paths: std.ArrayList([]const u8) = .empty,
drop_text: std.ArrayList(u8) = .empty,
drag_source: DragSource = .{},
/// The tray icon, menu bar and notifications.
desktop: Desktop = .{},
/// The pointer while it is kept in place: over which window, where in its points, and where its
/// moves would have taken it, in logical pixels.
held: ?struct { window: event.WindowId, from: [2]f32, at: [2]f32 } = null,
/// When fingers on a touchpad last scrolled, where the system does not tell them from a wheel.
touchpad_ns: u64 = 0,
meanwhile: ?Meanwhile = null,
/// It is in a wait for events, which the system may keep.
waiting: bool = false,

/// Called to draw while the system keeps a wait for events to itself, as Windows and macOS do while
/// the user moves or resizes a window. It must not wait for events or close a window.
pub const Meanwhile = struct { ctx: *anyopaque, f: *const fn (*anyopaque) void };

pub const Error = error{ PlatformInit, Clipboard, OutOfMemory };

comptime {
    std.debug.assert(@backingInt(event.KeyCode.left) == c.SDLK_LEFT);
    std.debug.assert(@backingInt(event.KeyCode.home) == c.SDLK_HOME);
    std.debug.assert(@backingInt(event.KeyCode.char('c')) == c.SDLK_C);
}

pub fn init() Error!Platform {
    // The last window's close is its own to refuse: SDL would quit the app besides.
    _ = c.SDL_SetHint(c.SDL_HINT_QUIT_ON_LAST_WINDOW_CLOSE, "0");
    // Fingers are told as fingers, not as a mouse too.
    _ = c.SDL_SetHint(c.SDL_HINT_TOUCH_MOUSE_EVENTS, "0");
    // A pointer held in place moves as far as one that is not.
    _ = c.SDL_SetHint(c.SDL_HINT_MOUSE_RELATIVE_SYSTEM_SCALE, "1");
    // The click that brings a window to the front is a click on what is under it, but on macOS.
    if (builtin.os.tag != .macos) _ = c.SDL_SetHint(c.SDL_HINT_MOUSE_FOCUS_CLICKTHROUGH, "1");
    // Text fields draw the word being composed: Windows tells of it only then.
    if (builtin.os.tag == .windows) _ = c.SDL_SetHint(c.SDL_HINT_IME_IMPLEMENTED_UI, "composition");
    if (!c.SDL_Init(c.SDL_INIT_VIDEO)) return error.PlatformInit;
    if (linux) @import("x11_presses.zig").listen();
    return .{ .drag_source = .init() };
}

pub fn deinit(self: *Platform) void {
    if (self.meanwhile != null) c.SDL_RemoveEventWatch(exposed, self);
    self.desktop.deinit();
    self.drag_source.deinit();
    self.drop_arena.deinit();
    for (self.cursors) |cur| if (cur) |h| c.SDL_DestroyCursor(h);
    c.SDL_Quit();
}

/// `self` stays where it is from now on.
pub fn setMeanwhile(self: *Platform, to: Meanwhile) error{OutOfMemory}!void {
    std.debug.assert(self.meanwhile == null);
    if (!c.SDL_AddEventWatch(exposed, self)) return error.OutOfMemory;
    self.meanwhile = to;
}

/// SDL tells of events as they happen, also of those that wait for the system to be done.
fn exposed(userdata: ?*anyopaque, e: [*c]c.SDL_Event) callconv(.c) bool {
    if (e.*.type != c.SDL_EVENT_WINDOW_EXPOSED) return true;
    const self: *Platform = @ptrCast(@alignCast(userdata));
    if (!self.waiting) return true;
    self.waiting = false;
    defer self.waiting = true;
    const to = self.meanwhile.?;
    to.f(to.ctx);
    return true;
}

/// The next event within `ms` milliseconds, or whenever it comes when null.
fn next(self: *Platform, e: *c.SDL_Event, ms: ?i32) bool {
    self.waiting = true;
    defer self.waiting = false;
    const within = ms orelse return c.SDL_WaitEvent(e);
    return if (within > 0) c.SDL_WaitEventTimeout(e, within) else c.SDL_PollEvent(e);
}

/// Tells the system which app this is, before `init`: `id`, as `com.example.notes`, groups its
/// windows and finds its icon where one is installed.
pub fn setApp(name: [:0]const u8, id: [:0]const u8) void {
    _ = c.SDL_SetAppMetadata(name, null, id);
}

/// The folder app `id` keeps its files in, made if it is not there, ending with a separator;
/// null when the system gives none.
pub fn dataDir(gpa: std.mem.Allocator, id: [:0]const u8) error{OutOfMemory}!?[]u8 {
    const p = c.SDL_GetPrefPath(null, id) orelse return null;
    defer c.SDL_free(p);
    return try gpa.dupe(u8, std.mem.span(p));
}

/// As `dataDir`, for what lasts only while the user is logged in, where the system has such a
/// folder.
pub fn runtimeDir(gpa: std.mem.Allocator, id: [:0]const u8) error{OutOfMemory}!?[]u8 {
    if (c.SDL_getenv("XDG_RUNTIME_DIR")) |p| {
        const dir = std.mem.span(p);
        if (dir.len > 0 and dir[0] == '/') return try std.mem.concat(gpa, u8, &.{ std.mem.trimEnd(u8, dir, "/"), "/" });
    }
    return dataDir(gpa, id);
}

/// A small file's bytes, owned by the caller; null when it cannot be read.
pub fn loadFile(gpa: std.mem.Allocator, path: [:0]const u8) error{OutOfMemory}!?[]u8 {
    var n: usize = 0;
    const p: [*]const u8 = @ptrCast(c.SDL_LoadFile(path, &n) orelse return null);
    defer c.SDL_free(@constCast(p));
    return try gpa.dupe(u8, p[0..n]);
}

/// Whether it was written.
pub fn saveFile(path: [:0]const u8, bytes: []const u8) bool {
    return c.SDL_SaveFile(path, bytes.ptr, bytes.len);
}

/// Shows a system cursor over the app's windows.
pub fn setCursor(self: *Platform, cursor: event.Cursor) void {
    if (cursor == self.cursor) return;
    const slot = &self.cursors[@backingInt(cursor)];
    if (slot.* == null) slot.* = c.SDL_CreateSystemCursor(switch (cursor) {
        .default => c.SDL_SYSTEM_CURSOR_DEFAULT,
        .text => c.SDL_SYSTEM_CURSOR_TEXT,
        .pointer => c.SDL_SYSTEM_CURSOR_POINTER,
        .move, .grabbing => c.SDL_SYSTEM_CURSOR_MOVE,
        // SDL has no open hand.
        .grab => c.SDL_SYSTEM_CURSOR_POINTER,
        .not_allowed => c.SDL_SYSTEM_CURSOR_NOT_ALLOWED,
        .col_resize => c.SDL_SYSTEM_CURSOR_EW_RESIZE,
        .row_resize => c.SDL_SYSTEM_CURSOR_NS_RESIZE,
        .nwse_resize => c.SDL_SYSTEM_CURSOR_NWSE_RESIZE,
        .nesw_resize => c.SDL_SYSTEM_CURSOR_NESW_RESIZE,
        .crosshair => c.SDL_SYSTEM_CURSOR_CROSSHAIR,
    });
    // One the system has no shape for leaves the pointer as it is, and is asked for again.
    const h = slot.* orelse return;
    _ = c.SDL_SetCursor(h);
    self.cursor = cursor;
}

/// Hides the pointer and keeps it in place. Until `releasePointer`, its moves over the window go on
/// from there with no edge to stop them.
pub fn holdPointer(self: *Platform, id: event.WindowId) void {
    const window = c.SDL_GetWindowFromID(id) orelse return;
    var from: [2]f32 = undefined;
    _ = c.SDL_GetMouseState(&from[0], &from[1]);
    if (!c.SDL_SetWindowRelativeMouseMode(window, true)) return;
    self.held = .{ .window = id, .from = from, .at = logical(id, from[0], from[1]) };
}

pub fn releasePointer(self: *Platform) void {
    const held = self.held orelse return;
    self.held = null;
    const window = c.SDL_GetWindowFromID(held.window) orelse return;
    // SDL puts the pointer where it has it last.
    c.SDL_WarpMouseInWindow(window, held.from[0], held.from[1]);
    _ = c.SDL_SetWindowRelativeMouseMode(window, false);
}

pub fn setClipboardText(_: *Platform, gpa: std.mem.Allocator, text: []const u8) Error!void {
    const z = try gpa.dupeSentinel(u8, text, 0);
    defer gpa.free(z);
    if (!c.SDL_SetClipboardText(z)) return error.Clipboard;
}

/// The X11 and Wayland primary selection, which a middle click pastes; other systems ignore it.
pub fn setPrimarySelection(_: *Platform, gpa: std.mem.Allocator, text: []const u8) Error!void {
    const z = try gpa.dupeSentinel(u8, text, 0);
    defer gpa.free(z);
    _ = c.SDL_SetPrimarySelectionText(z);
}

/// The text last selected in any app, owned by the caller; empty where there is none.
pub fn primarySelection(_: *Platform, gpa: std.mem.Allocator) Error![]u8 {
    const p = c.SDL_GetPrimarySelectionText() orelse return error.Clipboard;
    defer c.SDL_free(p);
    return gpa.dupe(u8, std.mem.span(p));
}

/// The clipboard's text, owned by the caller; empty when it holds none.
pub fn clipboardText(_: *Platform, gpa: std.mem.Allocator) Error![]u8 {
    const p = c.SDL_GetClipboardText() orelse return error.Clipboard;
    defer c.SDL_free(p);
    const text = std.mem.span(p);
    if (builtin.os.tag != .windows) return gpa.dupe(u8, text);
    // Windows ends lines with CRLF, which SDL writes and leaves in what it reads.
    return std.mem.replaceOwned(u8, gpa, text, "\r\n", "\n");
}

pub fn pollEvent(self: *Platform) ?Event {
    var e: c.SDL_Event = undefined;
    while (self.next(&e, 0)) {
        if (self.translate(&e)) |ev| return ev;
    }
    return null;
}

fn remainingMs(deadline: i64, now_ms: i64) ?i32 {
    if (deadline <= now_ms) return null;
    return @intCast(@min(deadline - now_ms, std.math.maxInt(i32)));
}

/// Sleeps until an event arrives or `ms` milliseconds pass.
pub fn waitEventTimeout(self: *Platform, ms: i32) ?Event {
    if (ms <= 0) return self.pollEvent();
    const deadline = self.now() + ms;
    var e: c.SDL_Event = undefined;
    while (true) {
        const left = remainingMs(deadline, self.now()) orelse return self.pollEvent();
        if (!self.next(&e, left)) return null;
        if (self.translate(&e)) |ev| return ev;
    }
}

/// Milliseconds since the platform started, for timing input.
pub fn now(_: *const Platform) i64 {
    return @intCast(c.SDL_GetTicks());
}

/// Whether the system asks for light or dark apps now; events say when it changes.
pub fn systemTheme() event.SystemTheme {
    return switch (c.SDL_GetSystemTheme()) {
        c.SDL_SYSTEM_THEME_LIGHT => .light,
        c.SDL_SYSTEM_THEME_DARK => .dark,
        else => .unknown,
    };
}

/// Whether the system asks for less motion: SDL does not tell.
pub fn reducedMotion() bool {
    return false;
}

/// A monotonic clock in nanoseconds, for timing.
pub fn ticksNs() u64 {
    return c.SDL_GetTicksNS();
}

/// The date and time where the user is, now or `at` seconds after 1970 began.
pub fn dateTime(at: ?i64) core.DateTime {
    var t: c.SDL_Time = if (at) |s| s *| std.time.ns_per_s else 0;
    var d: c.SDL_DateTime = std.mem.zeroes(c.SDL_DateTime);
    if ((at == null and !c.SDL_GetCurrentTime(&t)) or !c.SDL_TimeToDateTime(t, &d, true)) return .{ .date = .fromDays(0), .time = .{ .hour = 0 } };
    return .{
        .date = core.Date.of(d.year, d.month, d.day) orelse .fromDays(0),
        // A leap second counts as the one before.
        .time = core.Time.of(d.hour, d.minute, @min(d.second, 59)) orelse .{ .hour = 0 },
    };
}

/// Sets how the user's system writes dates, times and numbers, leaving the names.
pub fn readLocale(l: *core.Locale) void {
    var n: c_int = 0;
    if (c.SDL_GetPreferredLocales(&n)) |list| {
        defer c.SDL_free(@ptrCast(list));
        if (n > 0) if (list[0].*.country) |country| l.setCountry(std.mem.span(country));
    }
    var order: c.SDL_DateFormat = undefined;
    var clock: c.SDL_TimeFormat = undefined;
    if (!c.SDL_GetDateTimeLocalePreferences(&order, &clock)) return;
    l.setOrder(switch (order) {
        c.SDL_DATE_FORMAT_DDMMYYYY => .dmy,
        c.SDL_DATE_FORMAT_MMDDYYYY => .mdy,
        else => .ymd,
    });
    l.hour24 = clock == c.SDL_TIME_FORMAT_24HR;
}

/// Sleeps `ns` nanoseconds, to within a fraction of a millisecond.
pub fn sleepNs(ns: u64) void {
    c.SDL_DelayPrecise(ns);
}

/// Opens `url` with the system: a web page in the browser, a file in its app. Whether it did.
pub fn openUrl(url: [*:0]const u8) bool {
    return c.SDL_OpenURL(url);
}

/// Shows a system file dialog over `parent`, without waiting for it. `gpa` is used again as
/// it answers, maybe on another thread.
pub fn showFileDialog(gpa: std.mem.Allocator, parent: ?*const Window, d: FileDialog, done: FileDialogDone, ctx: *anyopaque) error{OutOfMemory}!void {
    const pending = try gpa.create(PendingDialog);
    errdefer gpa.destroy(pending);
    const filters = try gpa.alloc(c.SDL_DialogFileFilter, d.filters.len);
    for (d.filters, filters) |f, *o| o.* = .{ .name = f.name, .pattern = f.pattern };
    pending.* = .{ .gpa = gpa, .done = done, .ctx = ctx, .filters = filters };
    const w = if (parent) |pw| pw.handle else null;
    const list: ?[*]const c.SDL_DialogFileFilter = if (filters.len > 0) filters.ptr else null;
    // On Windows SDL takes what follows the last separator for a file's name. It copies the path.
    var folder: ?[:0]u8 = null;
    defer if (folder) |f| gpa.free(f);
    if (builtin.os.tag == .windows and d.kind != .save) if (d.default) |p| {
        const path = std.mem.span(p);
        if (path.len > 0 and !std.fs.path.isSep(path[path.len - 1])) folder = try std.mem.concatWithSentinel(gpa, u8, &.{ path, "\\" }, 0);
    };
    const default = if (folder) |f| f.ptr else d.default;
    switch (d.kind) {
        .open => c.SDL_ShowOpenFileDialog(PendingDialog.answered, pending, w, list, @intCast(filters.len), default, d.many),
        .save => c.SDL_ShowSaveFileDialog(PendingDialog.answered, pending, w, list, @intCast(filters.len), default),
        .folder => c.SDL_ShowOpenFolderDialog(PendingDialog.answered, pending, w, default, d.many),
    }
}

const PendingDialog = struct {
    gpa: std.mem.Allocator,
    done: FileDialogDone,
    ctx: *anyopaque,
    filters: []c.SDL_DialogFileFilter,

    fn answered(userdata: ?*anyopaque, list: [*c]const [*c]const u8, _: c_int) callconv(.c) void {
        const self: *PendingDialog = @ptrCast(@alignCast(userdata.?));
        defer {
            const gpa = self.gpa;
            gpa.free(self.filters);
            gpa.destroy(self);
        }
        if (list == null) return self.done(self.ctx, null);
        var n: usize = 0;
        while (list[n] != null) n += 1;
        const paths: [*]const [*:0]const u8 = @ptrCast(list);
        self.done(self.ctx, paths[0..n]);
    }
};

/// Hands the press under way in `window` to the system as a drag of `out` to other apps, until a
/// `drag_out_done`; false when the system cannot.
pub fn startDragOut(self: *Platform, window: Window, out: event.DragOut) bool {
    return self.drag_source.start(window.handle, out);
}

/// Calls off the drag out of `window`, if one is.
pub fn endDragOut(self: *Platform, window: event.WindowId) void {
    if (self.drag_source.window == window) self.drag_source.end();
}

/// Wakes a sleeping `waitEvent` / `waitEventTimeout` from any thread.
pub fn wake() void {
    var e = std.mem.zeroes(c.SDL_Event);
    e.type = c.SDL_EVENT_USER;
    _ = c.SDL_PushEvent(&e);
}

/// Sleeps until an event arrives.
pub fn waitEvent(self: *Platform) ?Event {
    var e: c.SDL_Event = undefined;
    while (self.next(&e, null)) {
        if (self.translate(&e)) |ev| return ev;
    }
    return null;
}

fn copyUtf8Truncated(dst: []u8, src: []const u8) []const u8 {
    if (src.len <= dst.len) {
        @memcpy(dst[0..src.len], src);
        return dst[0..src.len];
    }
    var n = dst.len;
    while (n > 0 and (src[n] & 0b1100_0000) == 0b1000_0000) n -= 1;
    @memcpy(dst[0..n], src[0..n]);
    return dst[0..n];
}

fn copyEventText(self: *Platform, raw: [*c]const u8) []const u8 {
    const ptr = raw orelse return &.{};
    return copyUtf8Truncated(&self.event_buf, std.mem.span(ptr));
}

/// Whether fingers on a touchpad scrolled. SDL does not tell: Wayland does, and elsewhere only
/// they go by parts of a notch, though now and then by a whole one.
fn byTouchpad(self: *Platform, w: *const c.SDL_MouseWheelEvent) bool {
    if (self.drag_source.touchpad()) |is| return is;
    const lately = 200 * std.time.ns_per_ms;
    if (w.x == @round(w.x) and w.y == @round(w.y) and (self.touchpad_ns == 0 or w.timestamp -| self.touchpad_ns > lately)) return false;
    self.touchpad_ns = w.timestamp;
    return true;
}

fn translate(self: *Platform, e: *const c.SDL_Event) ?Event {
    return switch (e.type) {
        c.SDL_EVENT_QUIT => .quit,
        c.SDL_EVENT_WINDOW_CLOSE_REQUESTED => .{ .close_requested = e.window.windowID },
        c.SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED,
        c.SDL_EVENT_WINDOW_MAXIMIZED,
        c.SDL_EVENT_WINDOW_ENTER_FULLSCREEN,
        c.SDL_EVENT_WINDOW_LEAVE_FULLSCREEN,
        => .{ .resized = e.window.windowID },
        c.SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED => .{ .scale_changed = e.window.windowID },
        c.SDL_EVENT_WINDOW_EXPOSED => .{ .exposed = e.window.windowID },
        c.SDL_EVENT_WINDOW_MOVED => .{ .moved = e.window.windowID },
        c.SDL_EVENT_WINDOW_MINIMIZED => .{ .minimized = e.window.windowID },
        c.SDL_EVENT_WINDOW_RESTORED => .{ .restored = e.window.windowID },
        c.SDL_EVENT_WINDOW_OCCLUDED => .{ .occluded = e.window.windowID },
        c.SDL_EVENT_WINDOW_MOUSE_LEAVE => if (self.held != null) null else .{ .mouse_left = e.window.windowID },
        // Where the pointer came in, which may be all there is until it moves.
        c.SDL_EVENT_WINDOW_MOUSE_ENTER => blk: {
            if (self.held != null) break :blk null;
            var x: f32 = 0;
            var y: f32 = 0;
            _ = c.SDL_GetMouseState(&x, &y);
            // It may have gone on to another of the app's windows, whose place this is then.
            if (c.SDL_GetMouseFocus() != c.SDL_GetWindowFromID(e.window.windowID)) break :blk null;
            const p = logical(e.window.windowID, x, y);
            break :blk .{ .mouse_moved = .{ .window = e.window.windowID, .x = p[0], .y = p[1], .mods = mods(c.SDL_GetModState()) } };
        },
        c.SDL_EVENT_WINDOW_FOCUS_LOST => .{ .focus_lost = e.window.windowID },
        c.SDL_EVENT_WINDOW_FOCUS_GAINED => .{ .focus_gained = e.window.windowID },
        c.SDL_EVENT_MOUSE_MOTION => blk: {
            const m = e.motion;
            var p = logical(m.windowID, m.x, m.y);
            if (self.held) |*held| if (held.window == m.windowID) {
                const by = logical(m.windowID, m.xrel, m.yrel);
                held.at = .{ held.at[0] + by[0], held.at[1] + by[1] };
                p = held.at;
            };
            break :blk .{ .mouse_moved = .{ .window = e.motion.windowID, .x = p[0], .y = p[1], .mods = mods(c.SDL_GetModState()) } };
        },
        c.SDL_EVENT_MOUSE_BUTTON_DOWN, c.SDL_EVENT_MOUSE_BUTTON_UP => blk: {
            const b = e.button;
            const p = if (self.held) |held| held.at else logical(b.windowID, b.x, b.y);
            const ev: event.Button = .{
                .window = b.windowID,
                .x = p[0],
                .y = p[1],
                .button = switch (b.button) {
                    c.SDL_BUTTON_LEFT => .left,
                    c.SDL_BUTTON_MIDDLE => .middle,
                    c.SDL_BUTTON_RIGHT => .right,
                    else => .other,
                },
                .clicks = b.clicks,
                .mods = mods(c.SDL_GetModState()),
            };
            break :blk if (e.type == c.SDL_EVENT_MOUSE_BUTTON_DOWN) .{ .mouse_down = ev } else .{ .mouse_up = ev };
        },
        c.SDL_EVENT_MOUSE_WHEEL => blk: {
            const w = e.wheel;
            const at = if (self.held) |held| held.from else .{ w.mouse_x, w.mouse_y };
            const p = logical(w.windowID, at[0], at[1]);
            // With natural scrolling SDL gives what the system wants scrolled, flipped already:
            // `w.direction` only tells which way the fingers went.
            // A notch scrolls 120 px, and a touchpad by as much of it, as in Chromium on Linux
            // and Windows. On macOS a wheel's line is 40, and SDL gives a tenth of the pixels
            // the system wants a touchpad to scroll.
            const touchpad = self.byTouchpad(&w);
            const step: f32 = if (builtin.os.tag != .macos) 120 else if (touchpad) 10 else 40;
            break :blk .{ .mouse_wheel = .{
                .window = w.windowID,
                .x = p[0],
                .y = p[1],
                .dx = w.x * step,
                .dy = -w.y * step,
                .touchpad = touchpad,
                .mods = mods(c.SDL_GetModState()),
            } };
        },
        c.SDL_EVENT_FINGER_DOWN, c.SDL_EVENT_FINGER_MOTION, c.SDL_EVENT_FINGER_UP, c.SDL_EVENT_FINGER_CANCELED => blk: {
            const f = e.tfinger;
            // Fingers on a touchpad move the pointer, and a pen is one.
            if (c.SDL_GetTouchDeviceType(f.touchID) != c.SDL_TOUCH_DEVICE_DIRECT) break :blk null;
            var w: c_int = 0;
            var h: c_int = 0;
            if (!c.SDL_GetWindowSize(c.SDL_GetWindowFromID(f.windowID) orelse break :blk null, &w, &h)) break :blk null;
            const p = logical(f.windowID, f.x * @as(f32, @floatFromInt(w)), f.y * @as(f32, @floatFromInt(h)));
            break :blk .{ .touch = .{
                .window = f.windowID,
                .finger = f.fingerID,
                .x = p[0],
                .y = p[1],
                .phase = switch (e.type) {
                    c.SDL_EVENT_FINGER_DOWN => .start,
                    c.SDL_EVENT_FINGER_MOTION => .move,
                    c.SDL_EVENT_FINGER_UP => .end,
                    else => .cancel,
                },
                .mods = mods(c.SDL_GetModState()),
            } };
        },
        c.SDL_EVENT_PINCH_BEGIN, c.SDL_EVENT_PINCH_UPDATE, c.SDL_EVENT_PINCH_END => blk: {
            var x: f32 = 0;
            var y: f32 = 0;
            _ = c.SDL_GetMouseState(&x, &y);
            const id = if (e.pinch.windowID != 0) e.pinch.windowID else c.SDL_GetWindowID(c.SDL_GetMouseFocus() orelse break :blk null);
            const p = logical(id, x, y);
            const update = e.type == c.SDL_EVENT_PINCH_UPDATE;
            break :blk .{ .pinch = .{
                .window = id,
                .x = p[0],
                .y = p[1],
                .phase = if (update) .move else if (e.type == c.SDL_EVENT_PINCH_BEGIN) .start else .end,
                .scale = if (update and e.pinch.scale > 0) e.pinch.scale else 1,
                .mods = mods(c.SDL_GetModState()),
            } };
        },
        c.SDL_EVENT_KEY_DOWN => .{ .key_down = .{
            .window = e.key.windowID,
            .code = @fromBackingInt(@intCast(e.key.key)),
            .mods = mods(e.key.mod),
            .repeat = e.key.repeat,
            .typed = typesOther(e.key.scancode, e.key.mod),
        } },
        c.SDL_EVENT_KEY_UP => .{ .key_up = .{
            .window = e.key.windowID,
            .code = @fromBackingInt(@intCast(e.key.key)),
            .mods = mods(e.key.mod),
            .repeat = e.key.repeat,
        } },
        c.SDL_EVENT_TEXT_INPUT => .{ .text_input = .{
            .window = e.text.windowID,
            .text = self.copyEventText(e.text.text),
        } },
        c.SDL_EVENT_TEXT_EDITING => .{ .text_editing = .{
            .window = e.edit.windowID,
            .text = self.copyEventText(e.edit.text),
            .start = e.edit.start,
            .length = e.edit.length,
        } },
        c.SDL_EVENT_DROP_BEGIN => blk: {
            self.drop_paths = .empty;
            self.drop_text = .empty;
            _ = self.drop_arena.reset(.free_all);
            break :blk null;
        },
        c.SDL_EVENT_DROP_POSITION => blk: {
            const p = logical(e.drop.windowID, e.drop.x, e.drop.y);
            break :blk .{ .drop_moved = .{ .window = e.drop.windowID, .x = p[0], .y = p[1], .mods = mods(c.SDL_GetModState()) } };
        },
        c.SDL_EVENT_DROP_FILE, c.SDL_EVENT_DROP_TEXT => blk: {
            const data: [*:0]const u8 = e.drop.data orelse break :blk null;
            self.noteDrop(e.type == c.SDL_EVENT_DROP_FILE, std.mem.span(data)) catch std.log.err("no memory for all that was dropped", .{});
            break :blk null;
        },
        // It also comes when the pointer leaves with what it drags.
        c.SDL_EVENT_DROP_COMPLETE => blk: {
            const id = e.drop.windowID;
            if (self.drop_paths.items.len == 0 and self.drop_text.items.len == 0) if (self.drag_source.droppedHere()) |out| self.noteOwnDrop(out);
            if (self.drop_paths.items.len == 0 and self.drop_text.items.len == 0) break :blk .{ .drop_left = id };
            const p = logical(id, e.drop.x, e.drop.y);
            break :blk .{ .dropped = .{ .window = id, .x = p[0], .y = p[1], .mods = mods(c.SDL_GetModState()), .paths = self.drop_paths.items, .text = self.drop_text.items } };
        },
        c.SDL_EVENT_USER => switch (e.user.code) {
            Desktop.picked => .{ .menu_picked = @intCast(@intFromPtr(e.user.data1)) },
            Desktop.clicked => .{ .notification_clicked = @intCast(@intFromPtr(e.user.data1)) },
            DragSource.scroll_released => blk: {
                var x: f32 = 0;
                var y: f32 = 0;
                _ = c.SDL_GetMouseState(&x, &y);
                const id = c.SDL_GetWindowID(c.SDL_GetMouseFocus() orelse break :blk null);
                const p = logical(id, x, y);
                break :blk .{ .scroll_released = .{ .window = id, .x = p[0], .y = p[1], .mods = mods(c.SDL_GetModState()) } };
            },
            else => blk: {
                self.desktop.serve();
                break :blk if (self.drag_source.done()) |d| .{ .drag_out_done = d } else .wake;
            },
        },
        c.SDL_EVENT_SYSTEM_THEME_CHANGED => .{ .system_theme = systemTheme() },
        else => null,
    };
}

fn noteOwnDrop(self: *Platform, out: event.DragOut) void {
    for (out.files) |f| self.noteDrop(true, f) catch return;
    if (out.files.len == 0) self.noteDrop(false, out.text) catch return;
}

fn noteDrop(self: *Platform, file: bool, data: []const u8) error{OutOfMemory}!void {
    const gpa = self.drop_arena.allocator();
    if (file) return self.drop_paths.append(gpa, try gpa.dupe(u8, data));
    // SDL gives text line by line.
    if (self.drop_text.items.len > 0) try self.drop_text.append(gpa, '\n');
    try self.drop_text.appendSlice(gpa, data);
}

/// SDL reports the pointer in window points; layout works in logical pixels.
fn logical(id: c.SDL_WindowID, x: f32, y: f32) [2]f32 {
    const window = c.SDL_GetWindowFromID(id) orelse return .{ x, y };
    const k = Window.logicalPerPoint(window);
    return .{ x * k, y * k };
}

/// Whether AltGr, or Option on macOS, makes the key type another character than it does alone.
fn typesOther(code: c.SDL_Scancode, m: c.SDL_Keymod) bool {
    if (m & (c.SDL_KMOD_MODE | c.SDL_KMOD_ALT) == 0 or m & (c.SDL_KMOD_CTRL | c.SDL_KMOD_GUI) != 0) return false;
    const k = c.SDL_GetKeyFromScancode(code, m, false);
    return k >= 0x20 and k != 0x7f and k < 0x40000000 and
        k != c.SDL_GetKeyFromScancode(code, @intCast(m & (c.SDL_KMOD_SHIFT | c.SDL_KMOD_CAPS)), false);
}

fn mods(m: c.SDL_Keymod) event.Mods {
    return .{
        .shift = m & c.SDL_KMOD_SHIFT != 0,
        .ctrl = m & c.SDL_KMOD_CTRL != 0,
        .alt = m & c.SDL_KMOD_ALT != 0,
        .super = m & c.SDL_KMOD_GUI != 0,
    };
}

test "a drop's files come as one event, and one that leaves drops nothing" {
    var p: Platform = .{};
    defer p.drop_arena.deinit();
    const give = struct {
        fn give(to: *Platform, kind: c_uint, data: ?[*:0]const u8) ?Event {
            var e: c.SDL_Event = undefined;
            e.drop = .{ .type = kind, .windowID = 7, .x = 30, .y = 40, .data = data };
            return to.translate(&e);
        }
    }.give;
    for (0..2) |_| {
        try std.testing.expectEqual(null, give(&p, c.SDL_EVENT_DROP_BEGIN, null));
        const over = give(&p, c.SDL_EVENT_DROP_POSITION, null).?.drop_moved;
        try std.testing.expectEqual([2]f32{ 30, 40 }, [2]f32{ over.x, over.y });
        _ = give(&p, c.SDL_EVENT_DROP_FILE, "/a b");
        _ = give(&p, c.SDL_EVENT_DROP_FILE, "/c");
        const d = give(&p, c.SDL_EVENT_DROP_COMPLETE, null).?.dropped;
        try std.testing.expectEqual(@as(usize, 2), d.paths.len);
        try std.testing.expectEqualStrings("/c", d.paths[1]);
        try std.testing.expectEqual([2]f32{ 30, 40 }, [2]f32{ d.x, d.y });
    }
    _ = give(&p, c.SDL_EVENT_DROP_BEGIN, null);
    _ = give(&p, c.SDL_EVENT_DROP_TEXT, "one");
    _ = give(&p, c.SDL_EVENT_DROP_TEXT, "two");
    try std.testing.expectEqualStrings("one\ntwo", give(&p, c.SDL_EVENT_DROP_COMPLETE, null).?.dropped.text);
    _ = give(&p, c.SDL_EVENT_DROP_BEGIN, null);
    try std.testing.expectEqual(@as(event.WindowId, 7), give(&p, c.SDL_EVENT_DROP_COMPLETE, null).?.drop_left);
}

test "a pointer held in place goes on moving from where it was, past any edge" {
    var p: Platform = .{ .held = .{ .window = 7, .from = .{ 10, 20 }, .at = .{ 10, 20 } } };
    var e: c.SDL_Event = undefined;
    for ([_][2]f32{ .{ -30, 21 }, .{ -70, 22 } }) |want| {
        // SDL keeps the place it tells inside the window.
        e.motion = .{ .type = c.SDL_EVENT_MOUSE_MOTION, .windowID = 7, .x = 0, .y = 20, .xrel = -40, .yrel = 1 };
        const at = p.translate(&e).?.mouse_moved;
        try std.testing.expectEqual(want, [2]f32{ at.x, at.y });
    }
    e.window = .{ .type = c.SDL_EVENT_WINDOW_MOUSE_LEAVE, .windowID = 7 };
    try std.testing.expectEqual(null, p.translate(&e));
    e.wheel = .{ .type = c.SDL_EVENT_MOUSE_WHEEL, .windowID = 7, .y = 1, .mouse_x = 0, .mouse_y = 20 };
    try std.testing.expectEqual(@as(f32, 10), p.translate(&e).?.mouse_wheel.x);
}

test "remainingMs tracks deadline and clamps to i32" {
    try std.testing.expectEqual(@as(?i32, 40), remainingMs(100, 60));
    try std.testing.expectEqual(@as(?i32, null), remainingMs(100, 100));
    try std.testing.expectEqual(@as(?i32, null), remainingMs(100, 150));
    try std.testing.expectEqual(@as(?i32, std.math.maxInt(i32)), remainingMs(@as(i64, std.math.maxInt(i32)) + 500, 0));
}

test "copyUtf8Truncated preserves valid UTF-8 codepoint boundaries" {
    var buf: [5]u8 = undefined;
    try std.testing.expectEqualStrings("abc", copyUtf8Truncated(&buf, "abc"));
    try std.testing.expectEqualStrings("abcde", copyUtf8Truncated(&buf, "abcde"));
    try std.testing.expectEqualStrings("abcde", copyUtf8Truncated(&buf, "abcdef"));
    // 4-byte emoji (U+1F600 = F0 9F 98 80) starts at index 2; truncating at 5 must drop the whole rune.
    const text = "ab\xf0\x9f\x98\x80z";
    try std.testing.expectEqualStrings("ab", copyUtf8Truncated(&buf, text));
}
