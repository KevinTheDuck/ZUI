//! Drags out of a window to other apps, by the system the app is on. SDL has none of its own.

const std = @import("std");
const builtin = @import("builtin");
const c = @import("sdl3");
const event = @import("core").event;

const DragSource = @This();

/// Windows and macOS have no drags out yet.
const supported = builtin.os.tag != .windows and builtin.os.tag != .macos;
const Wayland = if (supported) @import("drag/wayland.zig") else void;
const X11 = if (supported) @import("drag/x11.zig") else void;

const gpa = std.heap.c_allocator;

system: union(enum) { none, wayland: *Wayland, x11: *X11 } = .none,
/// The window the drag is from; 0 when none is out.
window: event.WindowId = 0,

/// Before any window opens: Wayland tells of presses only from then on.
pub fn init() DragSource {
    if (supported) if (Wayland.init(gpa)) |w| return .{ .system = .{ .wayland = w } };
    return .{};
}

pub fn deinit(self: *DragSource) void {
    if (supported) switch (self.system) {
        .none => {},
        inline else => |s| s.deinit(),
    };
    self.* = .{};
}

/// Hands the press under way in `window` to the system as a drag of `out`, which must last until
/// it ends; false when it cannot.
pub fn start(self: *DragSource, window: *c.SDL_Window, out: event.DragOut) bool {
    if (!supported) return false;
    if (self.system == .none) if (X11.init(gpa, window)) |x| {
        self.system = .{ .x11 = x };
    };
    const started = switch (self.system) {
        .none => false,
        .wayland => |w| w.start(out),
        .x11 => |x| x.start(window, out),
    };
    self.window = if (started) c.SDL_GetWindowID(window) else 0;
    return started;
}

/// The user event that says the fingers left a touchpad they scrolled on.
pub const scroll_released = 3;

/// Whether the last scroll was by a touchpad; null where the system does not tell.
pub fn touchpad(self: *const DragSource) ?bool {
    if (!supported) return null;
    return switch (self.system) {
        .wayland => |w| w.touchpad(),
        else => null,
    };
}

/// Calls off the drag that is out, if one is.
pub fn end(self: *DragSource) void {
    if (supported) switch (self.system) {
        .none => {},
        inline else => |s| s.end(),
    };
    self.window = 0;
}

/// What is dragged, when it was just dropped on a window of this app and SDL gave nothing of it.
pub fn droppedHere(self: *DragSource) ?event.DragOut {
    if (!supported) return null;
    return switch (self.system) {
        .wayland => |w| w.droppedHere(),
        else => null,
    };
}

/// Tells once that the drag that was out has ended.
pub fn done(self: *DragSource) ?event.DragOutDone {
    if (!supported or self.window == 0) return null;
    const dropped = switch (self.system) {
        .none => null,
        inline else => |s| s.done(),
    } orelse return null;
    defer self.end();
    return .{ .window = self.window, .dropped = dropped };
}

test {
    if (supported) _ = @import("drag/uris.zig");
}
