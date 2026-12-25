//! What UI Automation and COM are called with. An object has a `Face` for each interface it
//! answers to, which starts with its table of methods, in the order the system's header has them.

const std = @import("std");
const Value = @import("meaning.zig").Value;

/// For what the system may hold on to after the app is done with it.
pub const gpa = std.heap.smp_allocator;

pub const Method = *const anyopaque;
pub const Face = extern struct { table: [*]const Method };
pub const Handle = *anyopaque;
pub const Proc = *const fn (Handle, u32, usize, isize) callconv(.winapi) isize;

pub const Guid = extern struct {
    a: u32,
    b: u16,
    c: u16,
    d: [8]u8,

    /// From its usual form, `5347ad7b-c355-46f8-aff5-909033582f63`.
    pub fn of(comptime s: *const [36]u8) Guid {
        comptime {
            @setEvalBranchQuota(100_000);
            var d: [8]u8 = undefined;
            const tail = s[19..23] ++ s[24..36];
            for (&d, 0..) |*b, i| b.* = std.fmt.parseInt(u8, tail[i * 2 ..][0..2], 16) catch unreachable;
            return .{
                .a = std.fmt.parseInt(u32, s[0..8], 16) catch unreachable,
                .b = std.fmt.parseInt(u16, s[9..13], 16) catch unreachable,
                .c = std.fmt.parseInt(u16, s[14..18], 16) catch unreachable,
                .d = d,
            };
        }
    }

    pub fn eql(a: *const Guid, b: Guid) bool {
        return std.meta.eql(a.*, b);
    }
};

pub const unknown: Guid = .of("00000000-0000-0000-c000-000000000046");

pub const ok: i32 = 0;
pub const no_interface = failure(0x80004002);

pub const Error = error{
    OutOfMemory,
    /// The node, or its window, is no longer there.
    Gone,
    Disabled,
    /// It cannot be done to this node.
    Refused,
};

pub fn code(err: Error) i32 {
    return failure(switch (err) {
        error.OutOfMemory => 0x8007000e,
        error.Gone => 0x80040201,
        error.Disabled => 0x80040200,
        error.Refused => 0x80131509,
    });
}

fn failure(v: u32) i32 {
    return @bitCast(v);
}

pub const Point = extern struct { x: f64, y: f64 };
pub const Rect = extern struct { left: f64 = 0, top: f64 = 0, width: f64 = 0, height: f64 = 0 };
pub const Pixel = extern struct { x: i32, y: i32 };
pub const Bstr = ?[*:0]u16;
pub const Array = opaque {};

pub const Kind = enum(u16) { empty = 0, int = 3, double = 5, text = 8, boolean = 11, unknown = 13, _ };

pub const Variant = extern struct {
    kind: Kind = .empty,
    reserved: [3]u16 = @splat(0),
    as: extern union { none: [2]usize, int: i32, double: f64, text: Bstr, boolean: i16, unknown: ?*Face } = .{ .none = .{ 0, 0 } },

    /// Free it with `free` unless it is given away.
    pub fn of(v: Value) error{OutOfMemory}!Variant {
        return switch (v) {
            .none => .{},
            .boolean => |b| .{ .kind = .boolean, .as = .{ .boolean = if (b) -1 else 0 } },
            .int => |i| .{ .kind = .int, .as = .{ .int = i } },
            .double => |d| .{ .kind = .double, .as = .{ .double = d } },
            .text => |s| .{ .kind = .text, .as = .{ .text = try bstr(s) } },
        };
    }

    pub fn free(v: Variant) void {
        if (v.kind == .text) SysFreeString(v.as.text);
    }
};

/// `s` for the system to free. Text that is not UTF-8 is left out.
pub fn bstr(s: []const u8) error{OutOfMemory}!Bstr {
    const wide = std.unicode.utf8ToUtf16LeAlloc(gpa, s) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidUtf8 => return SysAllocStringLen(null, 0) orelse error.OutOfMemory,
    };
    defer gpa.free(wide);
    return SysAllocStringLen(wide.ptr, @intCast(wide.len)) orelse error.OutOfMemory;
}

/// An array of `items` for the system to free, with the references it holds.
pub fn array(comptime T: type, items: []const T) error{OutOfMemory}!*Array {
    const kind: Kind = switch (T) {
        i32 => .int,
        f64 => .double,
        *Face => .unknown,
        else => comptime unreachable,
    };
    const a = SafeArrayCreateVector(@backingInt(kind), 0, @intCast(items.len)) orelse return error.OutOfMemory;
    var data: ?*anyopaque = null;
    if (SafeArrayAccessData(a, &data) != ok) {
        _ = SafeArrayDestroy(a);
        return error.OutOfMemory;
    }
    if (items.len > 0) @memcpy(@as([*]T, @ptrCast(@alignCast(data.?)))[0..items.len], items);
    _ = SafeArrayUnaccessData(a);
    return a;
}

pub extern "oleaut32" fn SysAllocStringLen(?[*]const u16, u32) callconv(.winapi) Bstr;
pub extern "oleaut32" fn SysFreeString(Bstr) callconv(.winapi) void;
extern "oleaut32" fn SafeArrayCreateVector(u16, i32, u32) callconv(.winapi) ?*Array;
extern "oleaut32" fn SafeArrayAccessData(*Array, *?*anyopaque) callconv(.winapi) i32;
extern "oleaut32" fn SafeArrayUnaccessData(*Array) callconv(.winapi) i32;
pub extern "oleaut32" fn SafeArrayDestroy(*Array) callconv(.winapi) i32;
pub extern "oleaut32" fn SafeArrayGetElement(*Array, *const i32, *anyopaque) callconv(.winapi) i32;
pub extern "oleaut32" fn SafeArrayGetUBound(*Array, u32, *i32) callconv(.winapi) i32;

pub extern "uiautomationcore" fn UiaClientsAreListening() callconv(.winapi) i32;
pub extern "uiautomationcore" fn UiaReturnRawElementProvider(Handle, usize, isize, ?*Face) callconv(.winapi) isize;
pub extern "uiautomationcore" fn UiaHostProviderFromHwnd(Handle, *?*Face) callconv(.winapi) i32;
pub extern "uiautomationcore" fn UiaGetReservedNotSupportedValue(*?*Face) callconv(.winapi) i32;
pub extern "uiautomationcore" fn UiaRaiseAutomationEvent(*Face, i32) callconv(.winapi) i32;
pub extern "uiautomationcore" fn UiaRaiseAutomationPropertyChangedEvent(*Face, i32, Variant, Variant) callconv(.winapi) i32;
pub extern "uiautomationcore" fn UiaRaiseStructureChangedEvent(*Face, i32, ?[*]const i32, i32) callconv(.winapi) i32;

pub const Notify = *const fn (*Face, i32, i32, Bstr, Bstr) callconv(.winapi) i32;

pub fn notification() ?Notify {
    const dll = GetModuleHandleW(std.unicode.utf8ToUtf16LeStringLiteral("uiautomationcore.dll")) orelse return null;
    return @ptrCast(@alignCast(GetProcAddress(dll, "UiaRaiseNotificationEvent") orelse return null));
}

extern "kernel32" fn GetModuleHandleW([*:0]const u16) callconv(.winapi) ?Handle;
extern "kernel32" fn GetProcAddress(Handle, [*:0]const u8) callconv(.winapi) ?*const anyopaque;

pub extern "user32" fn SetWindowLongPtrW(Handle, i32, isize) callconv(.winapi) isize;
pub extern "user32" fn GetWindowLongPtrW(Handle, i32) callconv(.winapi) isize;
pub extern "user32" fn CallWindowProcW(?Proc, Handle, u32, usize, isize) callconv(.winapi) isize;
pub extern "user32" fn DefWindowProcW(Handle, u32, usize, isize) callconv(.winapi) isize;
pub extern "user32" fn SetPropW(Handle, [*:0]const u16, ?*anyopaque) callconv(.winapi) i32;
pub extern "user32" fn GetPropW(Handle, [*:0]const u16) callconv(.winapi) ?*anyopaque;
pub extern "user32" fn RemovePropW(Handle, [*:0]const u16) callconv(.winapi) ?*anyopaque;
pub extern "user32" fn ClientToScreen(Handle, *Pixel) callconv(.winapi) i32;
