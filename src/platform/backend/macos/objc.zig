//! Sends messages to Objective-C objects.

pub const Id = *opaque {};
pub const Sel = *opaque {};
pub const Class = Id;

pub extern fn objc_getClass(name: [*:0]const u8) ?Class;
pub extern fn sel_registerName(name: [*:0]const u8) Sel;
pub extern fn objc_allocateClassPair(super: ?Class, name: [*:0]const u8, extra: usize) ?Class;
pub extern fn objc_registerClassPair(class: Class) void;
pub extern fn class_addMethod(class: Class, name: Sel, imp: *const anyopaque, types: [*:0]const u8) bool;
extern fn objc_msgSend() void;
pub extern fn objc_autoreleasePoolPush() ?*anyopaque;
pub extern fn objc_autoreleasePoolPop(pool: ?*anyopaque) void;

/// `[to name:args…]`, whose answer is a `T`: an integer, a pointer or nothing.
pub fn send(comptime T: type, to: Id, comptime name: [:0]const u8, args: anytype) T {
    const sel = sel_registerName(name);
    return switch (args.len) {
        0 => @as(*const fn (Id, Sel) callconv(.c) T, @ptrCast(&objc_msgSend))(to, sel),
        1 => @as(*const fn (Id, Sel, @TypeOf(args[0])) callconv(.c) T, @ptrCast(&objc_msgSend))(to, sel, args[0]),
        2 => @as(*const fn (Id, Sel, @TypeOf(args[0]), @TypeOf(args[1])) callconv(.c) T, @ptrCast(&objc_msgSend))(to, sel, args[0], args[1]),
        3 => @as(*const fn (Id, Sel, @TypeOf(args[0]), @TypeOf(args[1]), @TypeOf(args[2])) callconv(.c) T, @ptrCast(&objc_msgSend))(to, sel, args[0], args[1], args[2]),
        else => @compileError("more arguments than needed so far"),
    };
}

/// A new object of class `name`, which the caller releases.
pub fn new(name: [*:0]const u8) ?Id {
    return send(?Id, objc_getClass(name) orelse return null, "new", .{});
}

pub fn release(o: Id) void {
    send(void, o, "release", .{});
}

/// An `NSString` of `s`, released with the pool; an empty one when `s` is no UTF-8.
pub fn string(s: []const u8) Id {
    const class = objc_getClass("NSString").?;
    const made = send(?Id, send(Id, class, "alloc", .{}), "initWithBytes:length:encoding:", .{ s.ptr, s.len, @as(usize, 4) }) orelse
        return send(Id, class, "string", .{});
    return send(Id, made, "autorelease", .{});
}
