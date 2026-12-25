//! Takes messages from other processes through a window that is never shown.

const std = @import("std");

const Handover = @This();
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

const CopyData = extern struct {
    kind: usize = kind,
    len: u32,
    bytes: ?[*]const u8,
};

extern "user32" fn RegisterClassExW(*const Class) callconv(.winapi) u16;
extern "user32" fn CreateWindowExW(u32, [*:0]const u16, ?[*:0]const u16, u32, i32, i32, i32, i32, ?Handle, ?Handle, ?Handle, ?*anyopaque) callconv(.winapi) ?Handle;
extern "user32" fn DefWindowProcW(Handle, u32, usize, isize) callconv(.winapi) isize;
extern "user32" fn DestroyWindow(Handle) callconv(.winapi) i32;
extern "user32" fn SetWindowLongPtrW(Handle, i32, isize) callconv(.winapi) isize;
extern "user32" fn GetWindowLongPtrW(Handle, i32) callconv(.winapi) isize;
extern "user32" fn FindWindowExW(?Handle, ?Handle, ?[*:0]const u16, ?[*:0]const u16) callconv(.winapi) ?Handle;
extern "user32" fn SendMessageTimeoutW(Handle, u32, usize, isize, u32, u32, *usize) callconv(.winapi) isize;
extern "user32" fn GetWindowThreadProcessId(Handle, *u32) callconv(.winapi) u32;
extern "user32" fn AllowSetForegroundWindow(u32) callconv(.winapi) i32;
extern "kernel32" fn GetModuleHandleW(?[*:0]const u16) callconv(.winapi) ?Handle;

const class = std.unicode.utf8ToUtf16LeStringLiteral("ZuiHandover");
/// Marks the messages as ours: "ZUI1".
const kind = 0x3149555a;
/// WM_COPYDATA.
const copy_data = 0x4a;
/// GWLP_USERDATA.
const user_data = -21;
const timeout_ms = 3000;

/// Receives messages on the thread that opened the window. `bytes` last for the call.
pub const Receiver = struct {
    ctx: *anyopaque,
    take: *const fn (ctx: *anyopaque, bytes: []const u8) void,
};

window: Handle,

/// Takes messages sent to `name` from now on. `receiver` must outlive the result.
pub fn open(gpa: std.mem.Allocator, name: []const u8, receiver: *const Receiver) error{ OutOfMemory, NoWindow }!Handover {
    const title = try wide(gpa, name);
    defer gpa.free(title);
    const instance = GetModuleHandleW(null);
    // Fails if it is registered already.
    _ = RegisterClassExW(&.{ .proc = heard, .instance = instance, .name = class });
    const window = CreateWindowExW(0, class, title, 0, 0, 0, 0, 0, messagesOnly(), null, instance, null) orelse return error.NoWindow;
    _ = SetWindowLongPtrW(window, user_data, @bitCast(@intFromPtr(receiver)));
    return .{ .window = window };
}

pub fn close(self: Handover) void {
    _ = DestroyWindow(self.window);
}

/// Sends `bytes` to the process that takes messages for `name`, and lets it come to the
/// foreground. Returns false if there is none.
pub fn send(gpa: std.mem.Allocator, name: []const u8, bytes: []const u8) error{ OutOfMemory, NotTaken }!bool {
    const title = try wide(gpa, name);
    defer gpa.free(title);
    const window = FindWindowExW(messagesOnly(), null, class, title) orelse return false;
    var process: u32 = 0;
    _ = GetWindowThreadProcessId(window, &process);
    _ = AllowSetForegroundWindow(process);
    const data: CopyData = .{ .len = @intCast(bytes.len), .bytes = bytes.ptr };
    var taken: usize = 0;
    if (SendMessageTimeoutW(window, copy_data, 0, @bitCast(@intFromPtr(&data)), 0, timeout_ms, &taken) == 0 or taken == 0) return error.NotTaken;
    return true;
}

fn heard(window: Handle, what: u32, w: usize, l: isize) callconv(.winapi) isize {
    if (what != copy_data) return DefWindowProcW(window, what, w, l);
    const receiver = @as(?*const Receiver, @ptrFromInt(@as(usize, @bitCast(GetWindowLongPtrW(window, user_data))))) orelse return 0;
    const data: *const CopyData = @ptrFromInt(@as(usize, @bitCast(l)));
    if (data.kind != kind) return 0;
    receiver.take(receiver.ctx, if (data.bytes) |b| b[0..data.len] else "");
    return 1;
}

/// HWND_MESSAGE.
fn messagesOnly() Handle {
    return @ptrFromInt(@as(usize, @bitCast(@as(isize, -3))));
}

fn wide(gpa: std.mem.Allocator, s: []const u8) error{OutOfMemory}![:0]u16 {
    return std.unicode.wtf8ToWtf16LeAllocZ(gpa, s) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidWtf8 => gpa.dupeSentinel(u16, &.{}, 0),
    };
}

test "messages reach the window of their name" {
    const gpa = std.testing.allocator;
    const Got = struct {
        bytes: std.ArrayList(u8) = .empty,
        fn take(ctx: *anyopaque, bytes: []const u8) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.bytes.print(std.testing.allocator, "[{s}]", .{bytes}) catch unreachable;
        }
    };
    var got: Got = .{};
    defer got.bytes.deinit(gpa);
    const receiver: Receiver = .{ .ctx = &got, .take = Got.take };
    try std.testing.expect(!try send(gpa, "zui test ü", "early"));
    const h = try open(gpa, "zui test ü", &receiver);
    try std.testing.expect(try send(gpa, "zui test ü", "one"));
    try std.testing.expect(try send(gpa, "zui test ü", ""));
    try std.testing.expect(!try send(gpa, "zui test", "other"));
    h.close();
    try std.testing.expect(!try send(gpa, "zui test ü", "late"));
    try std.testing.expectEqualStrings("[one][]", got.bytes.items);
}
