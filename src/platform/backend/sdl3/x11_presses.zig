//! Drops the mouse buttons X11 tells of twice. SDL listens to each device and to the pointer they
//! move, and takes the second for the first while the button is held. A window manager that looks at
//! each press before the app holds back the pointer's, so a button let go by then clicks again.

const std = @import("std");
const c = @import("sdl3");

const Head = extern struct { type: c_int, serial: c_ulong = 0, send_event: c_int = 0, display: ?*anyopaque = null };
/// An event of an extension, and what those of XInput 2 begin with.
const Generic = extern struct { head: Head, extension: c_int, evtype: c_int, cookie: c_uint, data: ?*const Button };
const Button = extern struct {
    head: Head,
    extension: c_int = 0,
    evtype: c_int,
    time: c_ulong,
    device: c_int,
    source: c_int,
    detail: c_int,
    root: c_ulong = 0,
    window: c_ulong,
};

const generic_event = 35;
const press = 4;
const release = 5;

/// The last press and release of a device that SDL took.
var taken: [2]?Button = .{ null, null };

/// Before any other hook, which this must follow again: SDL has room for one.
pub fn listen() void {
    c.SDL_SetX11EventHook(hook, null);
}

fn hook(_: ?*anyopaque, e: ?*c.XEvent) callconv(.c) bool {
    const g: *const Generic = @ptrCast(@alignCast(e.?));
    if (g.head.type != generic_event or g.evtype != press and g.evtype != release) return true;
    return keep(g.data orelse return true, focused());
}

/// SDL takes a device's buttons only for the window the pointer is in.
fn focused() c_ulong {
    const window = c.SDL_GetMouseFocus() orelse return 0;
    return @intCast(c.SDL_GetNumberProperty(c.SDL_GetWindowProperties(window), c.SDL_PROP_WINDOW_X11_WINDOW_NUMBER, 0));
}

fn keep(b: *const Button, focus: c_ulong) bool {
    const last = &taken[@intFromBool(b.evtype == release)];
    if (b.device == b.source) {
        if (b.window == focus) last.* = b.*;
        return true;
    }
    const l = last.* orelse return true;
    return l.time != b.time or l.source != b.source or l.detail != b.detail;
}

test "a click that a window manager held back is not told of again" {
    defer taken = .{ null, null };
    const event = struct {
        fn event(evtype: c_int, time: c_ulong, device: c_int) Button {
            return .{ .head = .{ .type = generic_event }, .evtype = evtype, .time = time, .device = device, .source = 9, .detail = 1, .window = 7 };
        }
    }.event;
    const pointer = 2;
    for ([_]Button{ event(press, 100, 9), event(release, 101, 9) }) |b| try std.testing.expect(keep(&b, 7));
    for ([_]Button{ event(press, 100, pointer), event(release, 101, pointer) }) |b| try std.testing.expect(!keep(&b, 7));
    // The next one, and one SDL did not take from the device.
    try std.testing.expect(keep(&event(press, 200, pointer), 7));
    try std.testing.expect(keep(&event(press, 300, 9), 0));
    try std.testing.expect(keep(&event(press, 300, pointer), 0));
}
