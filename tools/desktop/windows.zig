//! Input through `SendInput`.

const std = @import("std");
const Input = @import("input.zig").Input;

const Handle = *opaque {};
const Point = extern struct { x: i32, y: i32 };

const Mouse = extern struct { x: i32 = 0, y: i32 = 0, data: i32 = 0, flags: u32, time: u32 = 0, extra: usize = 0 };
const Keyboard = extern struct { key: u16, scan: u16 = 0, flags: u32, time: u32 = 0, extra: usize = 0 };
const Event = extern struct {
    kind: enum(u32) { mouse = 0, keyboard = 1 },
    of: extern union { mouse: Mouse, keyboard: Keyboard },
};

extern "user32" fn GetForegroundWindow() callconv(.winapi) ?Handle;
extern "user32" fn GetWindowThreadProcessId(Handle, *u32) callconv(.winapi) u32;
extern "user32" fn ClientToScreen(Handle, *Point) callconv(.winapi) i32;
extern "user32" fn GetSystemMetrics(i32) callconv(.winapi) i32;
extern "user32" fn SystemParametersInfoW(u32, u32, ?*anyopaque, u32) callconv(.winapi) i32;
extern "user32" fn SendInput(u32, [*]const Event, i32) callconv(.winapi) u32;
extern "kernel32" fn GetCurrentProcessId() callconv(.winapi) u32;

/// Whether the system showed only the outline of a window while it was dragged, as some servers do.
outlines: bool,

pub fn init(_: std.mem.Allocator, _: std.Io, _: *const std.process.Environ.Map) !@This() {
    const get_drag_full_windows = 0x26;
    var full: i32 = 1;
    _ = SystemParametersInfoW(get_drag_full_windows, 0, &full, 0);
    if (full == 0) dragFullWindows(true);
    return .{ .outlines = full == 0 };
}

pub fn deinit(self: *@This()) void {
    if (self.outlines) dragFullWindows(false);
}

/// Until the user signs out.
fn dragFullWindows(on: bool) void {
    const set_drag_full_windows = 0x25;
    _ = SystemParametersInfoW(set_drag_full_windows, @intFromBool(on), null, 0);
}

fn front() ?Handle {
    const window = GetForegroundWindow() orelse return null;
    var process: u32 = 0;
    _ = GetWindowThreadProcessId(window, &process);
    return if (process == GetCurrentProcessId()) window else null;
}

pub fn focused(_: *@This()) bool {
    return front() != null;
}

fn send(events: []const Event) !void {
    if (SendInput(@intCast(events.len), events.ptr, @sizeOf(Event)) != events.len) return error.InputBlocked;
}

fn mouse(flags: u32, data: i32) Event {
    return .{ .kind = .mouse, .of = .{ .mouse = .{ .flags = flags, .data = data } } };
}

/// Queued before what follows it, as a mouse's own: `SetCursorPos` may take effect after a click.
fn moved(to: Input.Point) !Event {
    const move = 0x1;
    const absolute = 0x8000;
    const window = front() orelse return error.NoFocus;
    var at: Point = .{ .x = @intFromFloat(to.x * to.scale), .y = @intFromFloat(to.y * to.scale) };
    if (ClientToScreen(window, &at) == 0) return error.PointerNotMoved;
    var event = mouse(move | absolute, 0);
    event.of.mouse.x = share(at.x, GetSystemMetrics(0));
    event.of.mouse.y = share(at.y, GetSystemMetrics(1));
    return event;
}

/// Of the main screen, which is 65536 wide and high to `SendInput`.
fn share(at: i32, of: i32) i32 {
    return @divFloor(at * 65536 + of - 1, of);
}

fn keyboard(key: u16, up: bool) Event {
    const key_up = 2;
    return .{ .kind = .keyboard, .of = .{ .keyboard = .{ .key = key, .flags = if (up) key_up else 0 } } };
}

const left_down = 0x2;
const left_up = 0x4;

pub fn pressDown(_: *@This(), at: Input.Point) !void {
    try send(&.{ try moved(at), mouse(left_down, 0) });
}

pub fn release(_: *@This()) !void {
    try send(&.{mouse(left_up, 0)});
}

pub fn moveBy(_: *@This(), dx: i32) !void {
    var event = mouse(0x1, 0);
    event.of.mouse.x = dx;
    try send(&.{event});
}

pub fn click(_: *@This(), at: Input.Point) !void {
    try send(&.{ try moved(at), mouse(left_down, 0), mouse(left_up, 0) });
}

pub fn wheelDown(_: *@This(), at: Input.Point) !void {
    const wheel = 0x800;
    const notch = 120;
    try send(&.{ try moved(at), mouse(wheel, -notch) });
}

pub fn press(_: *@This(), key: Input.Key, hold: Input.Hold) !void {
    const control = 0x11;
    const code: u16 = switch (key) {
        .down => 0x28,
        .enter => 0x0d,
        else => std.ascii.toUpper(@tagName(key)[0]),
    };
    switch (hold) {
        .plain => try send(&.{ keyboard(code, false), keyboard(code, true) }),
        .shortcut => try send(&.{ keyboard(control, false), keyboard(code, false), keyboard(code, true), keyboard(control, true) }),
    }
}
