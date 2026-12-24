//! Notifications by the Notification Center, which takes them only from an app in a bundle.

const std = @import("std");
const desktop = @import("../../desktop.zig");
const objc = @import("objc.zig");

const Id = objc.Id;

extern fn dlopen(path: [*:0]const u8, mode: c_int) ?*anyopaque;

var center: ?Id = null;
var asked = false;
var told: ?desktop.Told = null;

/// A block without anything captured, as the compiler lays one out.
fn Block(comptime F: type) type {
    return extern struct {
        isa: *const anyopaque,
        flags: c_int = 1 << 28,
        reserved: c_int = 0,
        invoke: *const F,
        descriptor: *const extern struct { reserved: c_ulong = 0, size: c_ulong } = &.{ .size = 32 },
    };
}
extern const _NSConcreteGlobalBlock: anyopaque;

/// What the system hands a delegate to call once it is done.
const Done = Block(fn (*const anyopaque) callconv(.c) void);

/// Whether the system took it.
pub fn show(n: desktop.Notification, tell: desktop.Told) bool {
    const pool = objc.objc_autoreleasePoolPush();
    defer objc.objc_autoreleasePoolPop(pool);
    told = tell;
    const c = open() orelse return false;
    const content = objc.send(Id, objc.new("UNMutableNotificationContent") orelse return false, "autorelease", .{});
    objc.send(void, content, "setTitle:", .{objc.string(n.title)});
    objc.send(void, content, "setBody:", .{objc.string(n.body)});
    var buf: [16]u8 = undefined;
    const name = std.fmt.bufPrint(&buf, "{d}", .{n.id}) catch return false;
    const request = objc.send(?Id, objc.objc_getClass("UNNotificationRequest") orelse return false, "requestWithIdentifier:content:trigger:", .{ objc.string(name), content, @as(?Id, null) }) orelse return false;
    objc.send(void, c, "addNotificationRequest:withCompletionHandler:", .{ request, @as(?Id, null) });
    return true;
}

fn open() ?Id {
    if (asked) return center;
    asked = true;
    // Without one, asking for the center ends the app.
    const bundle = objc.send(?Id, objc.objc_getClass("NSBundle") orelse return null, "mainBundle", .{}) orelse return null;
    if (objc.send(?Id, bundle, "bundleIdentifier", .{}) == null) return null;
    _ = dlopen("/System/Library/Frameworks/UserNotifications.framework/UserNotifications", 1) orelse return null;
    const c = objc.send(?Id, objc.objc_getClass("UNUserNotificationCenter") orelse return null, "currentNotificationCenter", .{}) orelse return null;
    const class = objc.objc_allocateClassPair(objc.objc_getClass("NSObject"), "ZuiNotified", 0) orelse return null;
    _ = objc.class_addMethod(class, objc.sel_registerName("userNotificationCenter:didReceiveNotificationResponse:withCompletionHandler:"), @ptrCast(&clicked), "v@:@@@?");
    objc.objc_registerClassPair(class);
    if (objc.new("ZuiNotified")) |d| objc.send(void, c, "setDelegate:", .{d});
    const alerts_and_sounds = 1 << 1 | 1 << 2;
    objc.send(void, c, "requestAuthorizationWithOptions:completionHandler:", .{ @as(usize, alerts_and_sounds), &allowed });
    center = c;
    return c;
}

const allowed: Block(fn (*const anyopaque, bool, ?Id) callconv(.c) void) = .{ .isa = &_NSConcreteGlobalBlock, .invoke = answered };

fn answered(_: *const anyopaque, _: bool, _: ?Id) callconv(.c) void {}

fn clicked(_: Id, _: objc.Sel, _: Id, response: Id, done: *const Done) callconv(.c) void {
    defer done.invoke(done);
    const n = objc.send(Id, objc.send(Id, response, "notification", .{}), "request", .{});
    const id = objc.send(Id, n, "identifier", .{});
    const number = objc.send(isize, id, "integerValue", .{});
    if (number > 0) if (told) |t| t.notification(@intCast(number));
}
