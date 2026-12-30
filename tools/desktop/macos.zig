//! Input as events posted to the app itself, which needs no permission of the user's.

const std = @import("std");
const Input = @import("input.zig").Input;

const Id = *opaque {};
const Sel = *opaque {};
const Point = extern struct { x: f64, y: f64 };

extern fn objc_getClass(name: [*:0]const u8) ?Id;
extern fn sel_registerName(name: [*:0]const u8) Sel;
extern fn objc_msgSend() void;
extern fn CGMainDisplayID() u32;
extern fn CGDisplayPixelsHigh(display: u32) usize;
extern fn CGWarpMouseCursorPosition(to: Point) i32;

const command = 1 << 20;
/// Which of the two Command keys.
const left_command = 1 << 3;
/// Set for arrow keys.
const function = 1 << 23;

pub fn init(_: std.mem.Allocator, _: std.Io, _: *const std.process.Environ.Map) !@This() {
    return .{};
}

pub fn deinit(_: *@This()) void {}

fn call(comptime F: type, to: Id, name: [*:0]const u8, args: anytype) @typeInfo(F).@"fn".return_type.? {
    return @call(.auto, @as(*const F, @ptrCast(&objc_msgSend)), .{ to, sel_registerName(name) } ++ args);
}

fn class(name: [*:0]const u8) !Id {
    return objc_getClass(name) orelse error.MissingClass;
}

fn application() !Id {
    return call(fn (Id, Sel) callconv(.c) ?Id, try class("NSApplication"), "sharedApplication", .{}) orelse error.NoApplication;
}

fn front() !Id {
    return call(fn (Id, Sel) callconv(.c) ?Id, try application(), "keyWindow", .{}) orelse error.NoFocus;
}

fn numberOf(window: Id) isize {
    return call(fn (Id, Sel) callconv(.c) isize, window, "windowNumber", .{});
}

fn string(s: [:0]const u8) !Id {
    return call(fn (Id, Sel, [*:0]const u8) callconv(.c) ?Id, try class("NSString"), "stringWithUTF8String:", .{s.ptr}) orelse error.InvalidString;
}

fn uptime() !f64 {
    const info = call(fn (Id, Sel) callconv(.c) ?Id, try class("NSProcessInfo"), "processInfo", .{}) orelse return error.NoProcessInfo;
    return call(fn (Id, Sel) callconv(.c) f64, info, "systemUptime", .{});
}

fn post(event: ?Id) !void {
    call(fn (Id, Sel, Id, bool) callconv(.c) void, try application(), "postEvent:atStart:", .{ event orelse return error.InvalidEvent, false });
}

pub fn focused(_: *@This()) bool {
    _ = front() catch return false;
    return true;
}

pub fn click(_: *@This(), at: Input.Point) !void {
    const Kind = enum(usize) { down = 1, up = 2, moved = 5 };
    const window = try front();
    const none: ?Id = null;
    // Cocoa counts from the bottom.
    const inside: Point = .{ .x = at.x, .y = at.height - at.y };
    const on_screen = call(fn (Id, Sel, Point) callconv(.c) Point, window, "convertPointToScreen:", .{inside});
    // SDL reads the cursor's position as well as the events'.
    _ = CGWarpMouseCursorPosition(.{ .x = on_screen.x, .y = @as(f64, @floatFromInt(CGDisplayPixelsHigh(CGMainDisplayID()))) - on_screen.y });
    for ([_]Kind{ .moved, .down, .up }) |kind| try post(call(
        fn (Id, Sel, usize, Point, usize, f64, isize, ?Id, isize, isize, f32) callconv(.c) ?Id,
        try class("NSEvent"),
        "mouseEventWithType:location:modifierFlags:timestamp:windowNumber:context:eventNumber:clickCount:pressure:",
        .{ @backingInt(kind), inside, @as(usize, 0), try uptime(), numberOf(window), none, @as(isize, 0), @as(isize, 1), @as(f32, if (kind == .down) 1 else 0) },
    ));
}

pub fn wheelDown(_: *@This(), _: Input.Point) !void {
    return error.Unsupported;
}

pub fn pressDown(_: *@This(), _: Input.Point) !void {
    return error.Unsupported;
}

pub fn release(_: *@This()) !void {
    return error.Unsupported;
}

pub fn moveBy(_: *@This(), _: i32) !void {
    return error.Unsupported;
}

const KeyKind = enum(usize) { down = 10, up = 11, modifiers = 12 };

pub fn press(_: *@This(), key: Input.Key, hold: Input.Hold) !void {
    const chars: [:0]const u8, const code: u16 = switch (key) {
        .a => .{ "a", 0 },
        .c => .{ "c", 8 },
        .i => .{ "i", 34 },
        .u => .{ "u", 32 },
        .v => .{ "v", 9 },
        .z => .{ "z", 6 },
        .down => .{ "\u{F701}", 125 },
        .enter => .{ "\r", 36 },
    };
    const command_code = 55;
    const mods: usize = if (hold == .shortcut) command | left_command else if (key == .down) function else 0;
    // SDL learns of held modifiers from their own events.
    if (hold == .shortcut) try postKey(.modifiers, "", command_code, mods);
    try postKey(.down, chars, code, mods);
    try postKey(.up, chars, code, mods);
    if (hold == .shortcut) try postKey(.modifiers, "", command_code, 0);
}

fn postKey(kind: KeyKind, chars: [:0]const u8, code: u16, mods: usize) !void {
    const window = try front();
    const text = try string(chars);
    const none: ?Id = null;
    try post(call(
        fn (Id, Sel, usize, Point, usize, f64, isize, ?Id, Id, Id, bool, u16) callconv(.c) ?Id,
        try class("NSEvent"),
        "keyEventWithType:location:modifierFlags:timestamp:windowNumber:context:characters:charactersIgnoringModifiers:isARepeat:keyCode:",
        .{ @backingInt(kind), Point{ .x = 0, .y = 0 }, mods, try uptime(), numberOf(window), none, text, text, false, code },
    ));
}
