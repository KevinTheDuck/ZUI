//! The app's menus in the bar at the top of the screen.

const std = @import("std");
const core = @import("core");
const desktop = @import("../../desktop.zig");
const objc = @import("objc.zig");

const Id = objc.Id;
const MenuItem = desktop.MenuItem;
const KeyCode = core.event.KeyCode;

var told: ?desktop.Told = null;
/// What the items call.
var target: ?Id = null;

/// Puts `menus` in the bar in place of what is there; each is an item whose items are the menu's.
pub fn set(menus: []const MenuItem, tell: desktop.Told) void {
    const pool = objc.objc_autoreleasePoolPush();
    defer objc.objc_autoreleasePoolPop(pool);
    told = tell;
    if (target == null) target = makeTarget();
    const app = objc.send(?Id, objc.objc_getClass("NSApplication") orelse return, "sharedApplication", .{}) orelse return;
    objc.send(void, app, "setMainMenu:", .{menu("", menus) orelse return});
}

fn menu(title: []const u8, items: []const MenuItem) ?Id {
    const m = objc.send(Id, objc.new("NSMenu") orelse return null, "autorelease", .{});
    objc.send(void, m, "setTitle:", .{objc.string(title)});
    // Items are on or off as the app says.
    objc.send(void, m, "setAutoenablesItems:", .{false});
    for (items) |it| objc.send(void, m, "addItem:", .{item(it) orelse continue});
    return m;
}

fn item(it: MenuItem) ?Id {
    const class = objc.objc_getClass("NSMenuItem") orelse return null;
    if (it.separator) return objc.send(?Id, class, "separatorItem", .{});
    const made = objc.send(Id, objc.new("NSMenuItem") orelse return null, "autorelease", .{});
    objc.send(void, made, "setTitle:", .{objc.string(it.text)});
    objc.send(void, made, "setEnabled:", .{!it.disabled});
    if (it.checked) |on| objc.send(void, made, "setState:", .{@as(isize, @intFromBool(on))});
    if (it.items.len > 0) {
        objc.send(void, made, "setSubmenu:", .{menu(it.text, it.items) orelse return made});
        return made;
    }
    objc.send(void, made, "setTag:", .{@as(isize, it.id)});
    if (target) |t| objc.send(void, made, "setTarget:", .{t});
    objc.send(void, made, "setAction:", .{objc.sel_registerName("zuiPick:")});
    if (it.keys) |k| {
        var buf: [4]u8 = undefined;
        if (keyOf(k.code, &buf)) |s| {
            objc.send(void, made, "setKeyEquivalent:", .{objc.string(s)});
            objc.send(void, made, "setKeyEquivalentModifierMask:", .{maskOf(k.mods)});
        }
    }
    return made;
}

/// The character AppKit knows the key by.
fn keyOf(code: KeyCode, buf: *[4]u8) ?[]const u8 {
    const v: u32 = switch (code) {
        .up => 0xf700,
        .down => 0xf701,
        .left => 0xf702,
        .right => 0xf703,
        .home => 0xf729,
        .end => 0xf72b,
        .page_up => 0xf72c,
        .page_down => 0xf72d,
        .delete => 0xf728,
        .backspace => 0x08,
        else => blk: {
            const v: u32 = @intCast(@backingInt(code));
            for (1..13) |n| if (code == KeyCode.function(@intCast(n))) break :blk 0xf703 + @as(u32, @intCast(n));
            break :blk if (v < 0x110000) v else return null;
        },
    };
    const n = std.unicode.utf8Encode(@intCast(v), buf) catch return null;
    return buf[0..n];
}

fn maskOf(m: core.event.Mods) usize {
    var out: usize = 0;
    if (m.shift) out |= 1 << 17;
    if (m.ctrl) out |= 1 << 18;
    if (m.alt) out |= 1 << 19;
    if (m.super) out |= 1 << 20;
    return out;
}

fn makeTarget() ?Id {
    const class = objc.objc_allocateClassPair(objc.objc_getClass("NSObject"), "ZuiMenuTarget", 0) orelse return null;
    _ = objc.class_addMethod(class, objc.sel_registerName("zuiPick:"), @ptrCast(&picked), "v@:@");
    objc.objc_registerClassPair(class);
    return objc.new("ZuiMenuTarget");
}

fn picked(_: Id, _: objc.Sel, from: Id) callconv(.c) void {
    // Its keys reach the window too, whose keymap runs what they are bound to.
    if (objc.send(?Id, objc.send(Id, objc.objc_getClass("NSApplication").?, "sharedApplication", .{}), "currentEvent", .{})) |e| {
        const key_down = 10;
        if (objc.send(usize, e, "type", .{}) == key_down) return;
    }
    const id = objc.send(isize, from, "tag", .{});
    if (id > 0) if (told) |t| t.menu(@intCast(id));
}
