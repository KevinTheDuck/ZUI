//! When a window may draw again. On Wayland the GPU's driver waits, inside presenting a frame,
//! until the desktop has asked for the one after the last, and it does not ask while the window
//! is covered: the whole app would stand still. So the window hears it for itself, and draws
//! nothing until then. Elsewhere it is always the window's turn.

const c = @import("sdl3");
const Window = @import("Window.zig");
const Platform = @import("Platform.zig");
const on_linux = @import("builtin").os.tag == .linux;
const wayland = @import("wayland.zig");

const FrameTurn = @This();

const Fns = struct {
    wl_proxy_marshal_array_constructor_versioned: *const fn (*wayland.Proxy, u32, ?[*]wayland.Arg, *const wayland.Interface, u32) callconv(.c) ?*wayland.Proxy,
    wl_proxy_add_listener: *const fn (*wayland.Proxy, *const anyopaque, ?*anyopaque) callconv(.c) c_int,
    wl_proxy_destroy: *const fn (*wayland.Proxy) callconv(.c) void,
    wl_callback_interface: *const wayland.Interface,
};

system: ?struct { fns: Fns, surface: *wayland.Proxy } = null,
/// Tells when the desktop wants the next frame; null when it is the window's turn.
waiting: ?*wayland.Proxy = null,
/// A frame was put off.
wanted: bool = false,

pub fn init(window: Window) FrameTurn {
    if (!on_linux or wayland.display() == null) return .{};
    const surface = c.SDL_GetPointerProperty(c.SDL_GetWindowProperties(window.handle), c.SDL_PROP_WINDOW_WAYLAND_SURFACE_POINTER, null) orelse return .{};
    return .{ .system = .{ .fns = wayland.load(Fns) orelse return .{}, .surface = @ptrCast(surface) } };
}

/// Before the window closes.
pub fn deinit(self: *FrameTurn) void {
    self.forget();
}

/// Whether the window may draw. When not, the loop wakes once it may.
pub fn ready(self: *FrameTurn) bool {
    self.wanted = self.waiting != null;
    return !self.wanted;
}

/// Right before a frame is presented, which it goes with. `self` stays where it is.
pub fn take(self: *FrameTurn) void {
    const s = self.system orelse return;
    self.forget();
    var args = [_]wayland.Arg{.{ .n = 0 }};
    self.waiting = s.fns.wl_proxy_marshal_array_constructor_versioned(s.surface, 3, &args, s.fns.wl_callback_interface, 1);
    if (self.waiting) |p| _ = s.fns.wl_proxy_add_listener(p, &listener, self);
}

/// The frame was not presented after all, or the window went off the screen: nothing will tell.
pub fn forget(self: *FrameTurn) void {
    if (self.waiting) |p| self.system.?.fns.wl_proxy_destroy(p);
    self.waiting = null;
}

const listener: extern struct {
    done: *const fn (*FrameTurn, *wayland.Proxy, u32) callconv(.c) void = done,
} = .{};

fn done(self: *FrameTurn, _: *wayland.Proxy, _: u32) callconv(.c) void {
    self.forget();
    if (self.wanted) Platform.wake();
}
