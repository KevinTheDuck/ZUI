//! Notifications by the shell, which shows them for an icon in the tray: one of their own, there
//! while a notification is.

const std = @import("std");
const desktop = @import("../../desktop.zig");

const Notifications = @This();
const Handle = *opaque {};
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

const Data = extern struct {
    size: u32 = @sizeOf(Data),
    window: Handle,
    id: u32 = 1,
    flags: u32,
    message: u32 = message,
    icon: ?Handle = null,
    tip: [128]u16 = @splat(0),
    state: u32 = 0,
    state_mask: u32 = 0,
    info: [256]u16 = @splat(0),
    version: u32 = 0,
    title: [64]u16 = @splat(0),
    info_flags: u32 = 0,
    guid: [16]u8 align(4) = @splat(0),
    balloon_icon: ?Handle = null,
};

extern "user32" fn RegisterClassExW(*const Class) callconv(.winapi) u16;
extern "user32" fn CreateWindowExW(u32, [*:0]const u16, ?[*:0]const u16, u32, i32, i32, i32, i32, ?Handle, ?Handle, ?Handle, ?*anyopaque) callconv(.winapi) ?Handle;
extern "user32" fn DefWindowProcW(Handle, u32, usize, isize) callconv(.winapi) isize;
extern "user32" fn DestroyWindow(Handle) callconv(.winapi) i32;
extern "user32" fn LoadIconW(?Handle, usize) callconv(.winapi) ?Handle;
extern "user32" fn EnumThreadWindows(u32, *const fn (Handle, *?Handle) callconv(.winapi) i32, *?Handle) callconv(.winapi) i32;
extern "user32" fn GetClassLongPtrW(Handle, i32) callconv(.winapi) usize;
extern "user32" fn IsWindowVisible(Handle) callconv(.winapi) i32;
extern "user32" fn SendMessageW(Handle, u32, usize, isize) callconv(.winapi) isize;
extern "kernel32" fn GetCurrentThreadId() callconv(.winapi) u32;
extern "kernel32" fn GetModuleHandleW(?[*:0]const u16) callconv(.winapi) ?Handle;
extern "shell32" fn Shell_NotifyIconW(u32, *const Data) callconv(.winapi) i32;

const add = 0;
const change = 1;
const remove = 2;
/// Sent by the icon: WM_APP.
const message = 0x8000;
const balloon_hidden = 0x403;
const balloon_timed_out = 0x404;
const balloon_clicked = 0x405;

window: Handle,

/// The one the shell shows: it replaces the last.
var current: u32 = 0;
var told: ?desktop.Told = null;

pub fn open(tell: desktop.Told) ?Notifications {
    const name = std.unicode.utf8ToUtf16LeStringLiteral("ZuiNotifications");
    const instance = GetModuleHandleW(null);
    // Refused when it is there from before.
    _ = RegisterClassExW(&.{ .proc = heard, .instance = instance, .name = name });
    const messages_only: Handle = @ptrFromInt(@as(usize, @bitCast(@as(isize, -3))));
    told = tell;
    return .{ .window = CreateWindowExW(0, name, null, 0, 0, 0, 0, 0, messages_only, null, instance, null) orelse return null };
}

pub fn close(self: *Notifications) void {
    hide(self.window);
    _ = DestroyWindow(self.window);
}

pub fn show(self: *Notifications, n: desktop.Notification) bool {
    // Icon, message and balloon.
    var d: Data = .{ .window = self.window, .flags = 0x1 | 0x2 | 0x10, .icon = appIcon() };
    put(&d.title, n.title);
    // The shell shows nothing without a text.
    put(&d.info, if (n.body.len > 0) n.body else " ");
    current = n.id;
    return Shell_NotifyIconW(change, &d) != 0 or Shell_NotifyIconW(add, &d) != 0;
}

/// That of the app's windows, else the system's for any app.
fn appIcon() ?Handle {
    const application = 32512;
    var icon: ?Handle = null;
    _ = EnumThreadWindows(GetCurrentThreadId(), iconOf, &icon);
    return icon orelse LoadIconW(null, application);
}

fn iconOf(window: Handle, icon: *?Handle) callconv(.winapi) i32 {
    if (IsWindowVisible(window) == 0) return 1;
    const get_icon = 0x7f;
    const big = 1;
    const of_class = -14;
    const own: usize = @bitCast(SendMessageW(window, get_icon, big, 0));
    icon.* = @ptrFromInt(if (own != 0) own else GetClassLongPtrW(window, of_class));
    return @intFromBool(icon.* == null);
}

fn hide(window: Handle) void {
    _ = Shell_NotifyIconW(remove, &.{ .window = window, .flags = 0 });
}

fn heard(window: Handle, what: u32, w: usize, l: isize) callconv(.winapi) isize {
    if (what != message) return DefWindowProcW(window, what, w, l);
    switch (l & 0xffff) {
        balloon_clicked => {
            hide(window);
            if (told) |t| t.notification(current);
        },
        balloon_hidden, balloon_timed_out => hide(window),
        else => {},
    }
    return 0;
}

/// As much of `s` as fits before the zero, in whole characters.
fn put(out: []u16, s: []const u8) void {
    const view = std.unicode.Utf8View.init(s) catch return;
    var it = view.iterator();
    var n: usize = 0;
    while (it.nextCodepoint()) |cp| {
        const wide: usize = if (cp > 0xffff) 2 else 1;
        if (n + wide >= out.len) return;
        if (wide == 2) {
            const v = cp - 0x10000;
            out[n] = @intCast(0xd800 + (v >> 10));
            out[n + 1] = @intCast(0xdc00 + (v & 0x3ff));
        } else out[n] = @intCast(cp);
        n += wide;
    }
}

test put {
    var out: [4]u16 = @splat(0);
    put(&out, "aé😀");
    try std.testing.expectEqualSlices(u16, &.{ 'a', 0xe9, 0, 0 }, &out);
    put(&out, "a😀b");
    try std.testing.expectEqualSlices(u16, &.{ 'a', 0xd83d, 0xde00, 0 }, &out);
}
