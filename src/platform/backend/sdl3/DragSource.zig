//! Drags out of a window to other apps, by the system the app is on. SDL has none of its own.

const std = @import("std");
const builtin = @import("builtin");
const c = @import("sdl3");
const event = @import("core").event;

const DragSource = @This();

/// macOS has no drags out yet.
const supported = builtin.os.tag != .macos;
/// Or another system with Wayland or X11.
const linux = supported and builtin.os.tag != .windows;
const Wayland = if (linux) @import("drag/wayland.zig") else void;
const X11 = if (linux) @import("drag/x11.zig") else void;
const Windows = if (builtin.os.tag == .windows) @import("drag/windows.zig") else void;

const gpa = std.heap.c_allocator;

system: System = .none,
/// The window the drag is from; 0 when none is out.
window: event.WindowId = 0,

const System = if (linux) union(enum) { none, wayland: *Wayland, x11: *X11 } else if (supported) union(enum) { none, windows: *Windows } else union(enum) { none };

/// Before any window opens: Wayland tells of presses only from then on.
pub fn init() DragSource {
    if (linux) if (Wayland.init(gpa)) |w| return .{ .system = .{ .wayland = w } };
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
    if (self.system == .none) {
        if (linux) {
            if (X11.init(gpa, window)) |x| self.system = .{ .x11 = x };
        } else if (Windows.init(gpa)) |w| self.system = .{ .windows = w };
    }
    const started = switch (self.system) {
        .none => false,
        inline else => |s| s.start(window, out),
    };
    self.window = if (started) c.SDL_GetWindowID(window) else 0;
    return started;
}

/// The user event that says the fingers left a touchpad they scrolled on.
pub const scroll_released = 3;

/// Whether the last scroll was by a touchpad; null where the system does not tell.
pub fn touchpad(self: *const DragSource) ?bool {
    if (!linux) return null;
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
    if (!linux) return null;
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
    if (linux) _ = @import("drag/uris.zig");
    if (Windows != void) _ = Windows;
}
