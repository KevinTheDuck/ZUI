//! Windows that are never shown, for messages alone.

const std = @import("std");

pub const Handle = *opaque {};
const Proc = *const fn (Handle, u32, usize, isize) callconv(.winapi) isize;

const Class = extern struct {
    size: u32 = @sizeOf(Class),
    style: u32 = 0,
    proc: Proc,
    class_extra: i32 = 0,
    window_extra: i32 = 0,
    instance: ?Handle,
    icon: ?Handle = null,
    cursor: ?Handle = null,
    background: ?Handle = null,
    menu: ?[*:0]const u16 = null,
    name: [*:0]const u16,
    small_icon: ?Handle = null,
};

extern "user32" fn RegisterClassExW(*const Class) callconv(.winapi) u16;
extern "user32" fn CreateWindowExW(u32, [*:0]const u16, ?[*:0]const u16, u32, i32, i32, i32, i32, ?Handle, ?Handle, ?Handle, ?*anyopaque) callconv(.winapi) ?Handle;
extern "user32" fn DestroyWindow(Handle) callconv(.winapi) i32;
extern "kernel32" fn GetModuleHandleW(?[*:0]const u16) callconv(.winapi) ?Handle;

/// Opens a window of `class`, whose messages go to `proc`.
pub fn open(class: [*:0]const u16, title: ?[*:0]const u16, proc: Proc) ?Handle {
    const instance = GetModuleHandleW(null);
    // Refused when it is there from before.
    _ = RegisterClassExW(&.{ .proc = proc, .instance = instance, .name = class });
    return CreateWindowExW(0, class, title, 0, 0, 0, 0, 0, parent(), null, instance, null);
}

pub fn close(window: Handle) void {
    _ = DestroyWindow(window);
}

/// HWND_MESSAGE, which all of them are in.
pub fn parent() Handle {
    return @ptrFromInt(@as(usize, @bitCast(@as(isize, -3))));
}
