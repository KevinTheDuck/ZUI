//! The app's tray icon, menu bar and notifications, by the system it is on. What is done with
//! them comes back as events.

const std = @import("std");
const builtin = @import("builtin");
const c = @import("sdl3");
const desktop = @import("../../desktop.zig");

const Desktop = @This();
const os = builtin.os.tag;
const gpa = std.heap.c_allocator;

const Bus = if (os == .linux) @import("../linux/Bus.zig") else void;
const Tray = switch (os) {
    .linux => @import("../linux/Tray.zig"),
    .windows, .macos => @import("Tray.zig"),
    else => void,
};
const Notifications = switch (os) {
    .linux => @import("../linux/Notifications.zig"),
    .windows => @import("../windows/Notifications.zig"),
    else => void,
};

/// What a user event of SDL's tells, in its code; 0 only wakes the loop.
pub const picked = 1;
pub const clicked = 2;

const told: desktop.Told = .{
    .menu = struct {
        fn f(id: u32) void {
            push(picked, id);
        }
    }.f,
    .notification = struct {
        fn f(id: u32) void {
            push(clicked, id);
        }
    }.f,
};

bus: ?*Bus = null,
tray: ?Tray = null,
notifications: ?Notifications = null,

pub fn deinit(self: *Desktop) void {
    if (os == .linux) {
        if (self.tray) |*t| t.deinit();
        if (self.notifications) |*n| n.deinit();
        if (self.bus) |b| b.close();
    } else {
        if (Tray != void) if (self.tray) |t| t.close();
        if (Notifications != void) if (self.notifications) |*n| n.close();
    }
    self.* = .{};
}

/// Shows the tray icon as `what` is now, or none. Whether the system could.
pub fn setTray(self: *Desktop, what: ?desktop.Tray) bool {
    switch (os) {
        .linux => {
            const w = what orelse {
                if (self.tray) |*t| t.deinit();
                self.tray = null;
                // Its bus going takes the icon off the bar, which has no other way.
                if (self.notifications == null) self.closeBus();
                return true;
            };
            if (self.tray == null) self.tray = Tray.open(gpa, self.openBus() orelse return false, appId()) catch return false;
            self.tray.?.set(w) catch return false;
            return true;
        },
        .windows, .macos => {
            const w = what orelse {
                if (self.tray) |t| t.close();
                self.tray = null;
                return true;
            };
            if (self.tray) |*t| t.set(w) else self.tray = Tray.open(w, told);
            return self.tray != null;
        },
        else => return what == null,
    }
}

/// Whether the user has the tray icon to come back to the app by.
pub fn inTray(self: *const Desktop) bool {
    if (Tray == void) return false;
    const t = self.tray orelse return false;
    return if (os == .linux) t.there else true;
}

/// Puts the menus in the system's bar, where it has one.
pub fn setMenus(_: *Desktop, menus: []const desktop.MenuItem) void {
    if (os == .macos) @import("../macos/MenuBar.zig").set(menus, told);
}

/// Whether the system took it.
pub fn notify(self: *Desktop, n: desktop.Notification) bool {
    switch (os) {
        .linux => {
            if (self.notifications == null) {
                self.notifications = Notifications.open(gpa, self.openBus() orelse return false, metadata(c.SDL_PROP_APP_METADATA_NAME_STRING, ""), appId()) catch return false;
            }
            self.notifications.?.show(n) catch return false;
            return true;
        },
        .macos => return @import("../macos/notifications.zig").show(n, told),
        .windows => {
            if (self.notifications == null) self.notifications = Notifications.open(told);
            return if (self.notifications) |*s| s.show(n) else false;
        },
        else => return false,
    }
}

/// Serves what came over the bus since the last time.
pub fn serve(self: *Desktop) void {
    if (os != .linux) return;
    const bus = self.bus orelse return;
    while (bus.next()) |m| {
        defer Bus.free(m);
        // What lets the window that a click shows come to the front, which SDL looks for there.
        if (m.is("org.freedesktop.Notifications", "ActivationToken")) {
            var r = m.reader();
            _ = r.u() catch continue;
            const token = gpa.dupeSentinel(u8, r.str() catch continue, 0) catch continue;
            defer gpa.free(token);
            _ = c.SDL_SetEnvironmentVariable(c.SDL_GetEnvironment(), "XDG_ACTIVATION_TOKEN", token, true);
            continue;
        }
        if (self.tray) |*t| if (t.handle(m, told)) continue;
        if (self.notifications) |*n| if (n.handle(m, told)) continue;
        if (m.kind == .call) bus.refuse(m);
    }
}

fn openBus(self: *Desktop) ?*Bus {
    if (self.bus == null) self.bus = sessionBus();
    return self.bus;
}

/// A connection of its own to the user's bus, or null when there is none.
pub fn sessionBus() ?*Bus {
    const wake = @import("Platform.zig").wake;
    var buf: [256]u8 = undefined;
    const address = if (c.SDL_getenv("DBUS_SESSION_BUS_ADDRESS")) |a|
        std.mem.span(a)
    else if (c.SDL_getenv("XDG_RUNTIME_DIR")) |dir|
        std.fmt.bufPrint(&buf, "unix:path={s}/bus", .{dir}) catch return null
    else
        return null;
    return .open(address, wake);
}

fn closeBus(self: *Desktop) void {
    if (self.bus) |b| b.close();
    self.bus = null;
}

fn appId() []const u8 {
    return metadata(c.SDL_PROP_APP_METADATA_IDENTIFIER_STRING, "zui");
}

fn metadata(name: [*:0]const u8, otherwise: []const u8) []const u8 {
    const s = c.SDL_GetAppMetadataProperty(name);
    return if (s != null) std.mem.span(s) else otherwise;
}

fn push(what: i32, id: u32) void {
    var e = std.mem.zeroes(c.SDL_Event);
    e.user = .{ .type = c.SDL_EVENT_USER, .code = what, .data1 = @ptrFromInt(id) };
    _ = c.SDL_PushEvent(&e);
}

test {
    if (Tray != void) _ = Tray;
    if (Notifications != void) _ = Notifications;
    if (os == .linux) {
        _ = Bus;
        _ = @import("../linux/wire.zig");
        _ = @import("Tray.zig");
    }
    if (os == .macos) {
        _ = @import("../macos/MenuBar.zig");
        _ = @import("../macos/notifications.zig");
    }
}
