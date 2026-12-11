const std = @import("std");
const c = @import("sdl3");
const event = @import("core").event;
const Event = event.Event;

const Platform = @This();

cursors: [@typeInfo(event.Cursor).@"enum".field_names.len]?*c.SDL_Cursor = @splat(null),
cursor: event.Cursor = .default,

pub const Error = error{ PlatformInit, Clipboard, OutOfMemory };

comptime {
    std.debug.assert(@backingInt(event.KeyCode.left) == c.SDLK_LEFT);
    std.debug.assert(@backingInt(event.KeyCode.home) == c.SDLK_HOME);
    std.debug.assert(@backingInt(event.KeyCode.char('c')) == c.SDLK_C);
}

pub fn init() Error!Platform {
    if (!c.SDL_Init(c.SDL_INIT_VIDEO)) return error.PlatformInit;
    return .{};
}

pub fn deinit(self: *Platform) void {
    for (self.cursors) |cur| if (cur) |h| c.SDL_DestroyCursor(h);
    c.SDL_Quit();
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
    });
    if (slot.*) |h| _ = c.SDL_SetCursor(h);
    self.cursor = cursor;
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

/// The clipboard's text, owned by the caller; empty when it holds none.
pub fn clipboardText(_: *Platform, gpa: std.mem.Allocator) Error![]u8 {
    const p = c.SDL_GetClipboardText() orelse return error.Clipboard;
    defer c.SDL_free(p);
    return gpa.dupe(u8, std.mem.span(p));
}

pub fn lastError(_: *const Platform) [*:0]const u8 {
    return c.SDL_GetError();
}

pub fn videoDriver(_: *const Platform) [*:0]const u8 {
    return c.SDL_GetCurrentVideoDriver() orelse "none";
}

pub fn pollEvent(_: *Platform) ?Event {
    var e: c.SDL_Event = undefined;
    while (c.SDL_PollEvent(&e)) {
        if (translate(&e)) |ev| return ev;
    }
    return null;
}

/// Sleeps until an event arrives or `ms` milliseconds pass.
pub fn waitEventTimeout(_: *Platform, ms: i32) ?Event {
    var e: c.SDL_Event = undefined;
    while (c.SDL_WaitEventTimeout(&e, ms)) {
        if (translate(&e)) |ev| return ev;
    }
    return null;
}

/// Milliseconds since the platform started, for timing input.
pub fn now(_: *const Platform) i64 {
    return @intCast(c.SDL_GetTicks());
}

/// A monotonic clock in nanoseconds, for timing.
pub fn ticksNs() u64 {
    return c.SDL_GetTicksNS();
}

/// Sleeps until an event arrives.
pub fn waitEvent(_: *Platform) ?Event {
    var e: c.SDL_Event = undefined;
    while (c.SDL_WaitEvent(&e)) {
        if (translate(&e)) |ev| return ev;
    }
    return null;
}

fn translate(e: *const c.SDL_Event) ?Event {
    return switch (e.type) {
        c.SDL_EVENT_QUIT => .quit,
        c.SDL_EVENT_WINDOW_CLOSE_REQUESTED => .{ .close_requested = e.window.windowID },
        c.SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED => .{ .resized = e.window.windowID },
        c.SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED => .{ .scale_changed = e.window.windowID },
        c.SDL_EVENT_WINDOW_EXPOSED => .{ .exposed = e.window.windowID },
        c.SDL_EVENT_WINDOW_MOUSE_LEAVE => .{ .mouse_left = e.window.windowID },
        // Where the pointer came in, which may be all there is until it moves.
        c.SDL_EVENT_WINDOW_MOUSE_ENTER => blk: {
            var x: f32 = 0;
            var y: f32 = 0;
            _ = c.SDL_GetMouseState(&x, &y);
            const p = logical(e.window.windowID, x, y);
            break :blk .{ .mouse_moved = .{ .window = e.window.windowID, .x = p[0], .y = p[1], .mods = mods(c.SDL_GetModState()) } };
        },
        c.SDL_EVENT_WINDOW_FOCUS_LOST => .{ .focus_lost = e.window.windowID },
        c.SDL_EVENT_MOUSE_MOTION => blk: {
            const p = logical(e.motion.windowID, e.motion.x, e.motion.y);
            break :blk .{ .mouse_moved = .{ .window = e.motion.windowID, .x = p[0], .y = p[1], .mods = mods(c.SDL_GetModState()) } };
        },
        c.SDL_EVENT_MOUSE_BUTTON_DOWN, c.SDL_EVENT_MOUSE_BUTTON_UP => blk: {
            const b = e.button;
            const p = logical(b.windowID, b.x, b.y);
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
            const p = logical(w.windowID, w.mouse_x, w.mouse_y);
            const flip: f32 = if (w.direction == c.SDL_MOUSEWHEEL_FLIPPED) -1 else 1;
            // A notch scrolls 120 px, as Chromium does on Linux and Windows; SDL reports
            // touchpads in fractions of a notch.
            const step: f32 = 120;
            break :blk .{ .mouse_wheel = .{
                .window = w.windowID,
                .x = p[0],
                .y = p[1],
                .dx = w.x * flip * step,
                .dy = -w.y * flip * step,
                .mods = mods(c.SDL_GetModState()),
            } };
        },
        c.SDL_EVENT_KEY_DOWN => .{ .key_down = .{
            .window = e.key.windowID,
            .code = @fromBackingInt(@intCast(e.key.key)),
            .mods = mods(e.key.mod),
            .repeat = e.key.repeat,
        } },
        else => null,
    };
}

/// SDL reports the pointer in window points; layout works in logical pixels.
fn logical(id: c.SDL_WindowID, x: f32, y: f32) [2]f32 {
    const window = c.SDL_GetWindowFromID(id) orelse return .{ x, y };
    const scale = c.SDL_GetWindowDisplayScale(window);
    const k = if (scale > 0) c.SDL_GetWindowPixelDensity(window) / scale else 1;
    return .{ x * k, y * k };
}

fn mods(m: c.SDL_Keymod) event.Mods {
    return .{
        .shift = m & c.SDL_KMOD_SHIFT != 0,
        .ctrl = m & c.SDL_KMOD_CTRL != 0,
        .alt = m & c.SDL_KMOD_ALT != 0,
        .super = m & c.SDL_KMOD_GUI != 0,
    };
}
