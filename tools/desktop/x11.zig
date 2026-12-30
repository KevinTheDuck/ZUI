//! Input through the XTEST extension.

const std = @import("std");
const Input = @import("input.zig").Input;

const X11 = @This();
const Display = opaque {};

display: *Display,
x: Functions,
libs: [2]std.DynLib,

const Functions = struct {
    XOpenDisplay: *const fn (?[*:0]const u8) callconv(.c) ?*Display,
    XCloseDisplay: *const fn (*Display) callconv(.c) c_int,
    XDefaultRootWindow: *const fn (*Display) callconv(.c) c_ulong,
    XGetInputFocus: *const fn (*Display, *c_ulong, *c_int) callconv(.c) c_int,
    XTranslateCoordinates: *const fn (*Display, c_ulong, c_ulong, c_int, c_int, *c_int, *c_int, *c_ulong) callconv(.c) c_int,
    XKeysymToKeycode: *const fn (*Display, c_ulong) callconv(.c) u8,
    XQueryPointer: *const fn (*Display, c_ulong, *c_ulong, *c_ulong, *c_int, *c_int, *c_int, *c_int, *c_uint) callconv(.c) c_int,
    XSync: *const fn (*Display, c_int) callconv(.c) c_int,
    XTestFakeMotionEvent: *const fn (*Display, c_int, c_int, c_int, c_ulong) callconv(.c) c_int,
    XTestFakeRelativeMotionEvent: *const fn (*Display, c_int, c_int, c_ulong) callconv(.c) c_int,
    XTestFakeButtonEvent: *const fn (*Display, c_uint, c_int, c_ulong) callconv(.c) c_int,
    XTestFakeKeyEvent: *const fn (*Display, c_uint, c_int, c_ulong) callconv(.c) c_int,
};

pub fn init(_: std.mem.Allocator, _: std.Io, _: *const std.process.Environ.Map) !X11 {
    var libs: [2]std.DynLib = .{ try .open("libX11.so.6"), try .open("libXtst.so.6") };
    var x: Functions = undefined;
    inline for (@typeInfo(Functions).@"struct".field_names) |name| {
        const lib = &libs[@intFromBool(std.mem.startsWith(u8, name, "XTest"))];
        @field(x, name) = lib.lookup(@FieldType(Functions, name), name) orelse return error.MissingFunction;
    }
    return .{ .display = x.XOpenDisplay(null) orelse return error.NoDisplay, .x = x, .libs = libs };
}

pub fn deinit(self: *X11) void {
    _ = self.x.XCloseDisplay(self.display);
    for (&self.libs) |*l| l.close();
}

fn focus(self: *X11) ?c_ulong {
    var window: c_ulong = 0;
    var revert: c_int = 0;
    _ = self.x.XGetInputFocus(self.display, &window, &revert);
    // None and PointerRoot.
    return if (window <= 1 or window == self.x.XDefaultRootWindow(self.display)) null else window;
}

pub fn focused(self: *X11) bool {
    return self.focus() != null;
}

fn move(self: *X11, to: Input.Point) !void {
    const window = self.focus() orelse return error.NoFocus;
    var x: c_int = 0;
    var y: c_int = 0;
    var child: c_ulong = 0;
    _ = self.x.XTranslateCoordinates(self.display, window, self.x.XDefaultRootWindow(self.display), @intFromFloat(to.x * to.scale), @intFromFloat(to.y * to.scale), &x, &y, &child);
    // The server may drop a movement.
    for (0..10) |_| {
        _ = self.x.XTestFakeMotionEvent(self.display, -1, x, y, 0);
        _ = self.x.XSync(self.display, 0);
        if (self.pointerIsAt(x, y)) return;
    }
    return error.PointerNotMoved;
}

fn pointerIsAt(self: *X11, x: c_int, y: c_int) bool {
    var windows: [2]c_ulong = undefined;
    var at: [4]c_int = undefined;
    var held: c_uint = 0;
    _ = self.x.XQueryPointer(self.display, self.x.XDefaultRootWindow(self.display), &windows[0], &windows[1], &at[0], &at[1], &at[2], &at[3], &held);
    return at[0] == x and at[1] == y;
}

const left = 1;

fn button(self: *X11, which: c_uint, down: bool) void {
    _ = self.x.XTestFakeButtonEvent(self.display, which, @intFromBool(down), 0);
    _ = self.x.XSync(self.display, 0);
}

pub fn click(self: *X11, at: Input.Point) !void {
    try self.pressDown(at);
    try self.release();
}

pub fn pressDown(self: *X11, at: Input.Point) !void {
    try self.move(at);
    self.button(left, true);
}

pub fn release(self: *X11) !void {
    self.button(left, false);
}

pub fn moveBy(self: *X11, dx: i32) !void {
    _ = self.x.XTestFakeRelativeMotionEvent(self.display, dx, 0, 0);
    _ = self.x.XSync(self.display, 0);
}

pub fn wheelDown(self: *X11, at: Input.Point) !void {
    try self.move(at);
    const down = 5;
    self.button(down, true);
    self.button(down, false);
}

pub fn press(self: *X11, key: Input.Key, hold: Input.Hold) !void {
    const control = 0xffe3;
    const code = self.x.XKeysymToKeycode(self.display, switch (key) {
        .down => 0xff54,
        .enter => 0xff0d,
        else => @tagName(key)[0],
    });
    const with = self.x.XKeysymToKeycode(self.display, control);
    if (hold == .shortcut) _ = self.x.XTestFakeKeyEvent(self.display, with, 1, 0);
    for ([_]c_int{ 1, 0 }) |down| _ = self.x.XTestFakeKeyEvent(self.display, code, down, 0);
    if (hold == .shortcut) _ = self.x.XTestFakeKeyEvent(self.display, with, 0, 0);
    _ = self.x.XSync(self.display, 0);
}
