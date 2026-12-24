//! What is called of libwayland, which SDL has loaded, on the connection SDL has.

const std = @import("std");
const c = @import("sdl3");

pub const Proxy = opaque {};
pub const Interface = opaque {};
pub const Arg = extern union { i: i32, u: u32, s: ?[*:0]const u8, o: ?*Proxy, n: u32, h: i32 };

/// Null when the app is not on Wayland.
pub fn display() ?*Proxy {
    return @ptrCast(c.SDL_GetPointerProperty(c.SDL_GetGlobalProperties(), c.SDL_PROP_GLOBAL_VIDEO_WAYLAND_WL_DISPLAY_POINTER, null));
}

/// The functions and interfaces `Fns` names, one field each.
pub fn load(comptime Fns: type) ?Fns {
    const lib = c.SDL_LoadObject("libwayland-client.so.0") orelse return null;
    var fns: Fns = undefined;
    inline for (@typeInfo(Fns).@"struct".field_names) |name| {
        const sym = c.SDL_LoadFunction(lib, name) orelse return null;
        @field(fns, name) = @ptrCast(@alignCast(sym));
    }
    return fns;
}
