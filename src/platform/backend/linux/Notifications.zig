//! Notifications, as the desktop's service shows them.

const std = @import("std");
const desktop = @import("../../desktop.zig");
const Bus = @import("Bus.zig");

const Notifications = @This();
const Body = Bus.Body;

const service = "org.freedesktop.Notifications";
const path = "/org/freedesktop/Notifications";

/// How many shown ones it knows; an older one clicked does nothing.
const most = 64;

gpa: std.mem.Allocator,
bus: *Bus,
/// The app's name and id, copied.
name: []const u8,
id: []const u8,
shown: std.ArrayList(Shown) = .empty,
/// Asked first, as whether `<` in a body starts a tag depends on the service.
capabilities: ?u32 = null,
markup: ?bool = null,
/// Those that wait to know that.
waiting: std.ArrayList(desktop.Notification) = .empty,

const Shown = struct {
    /// The app's id for it, and the service's once it answered call `serial`.
    ours: u32,
    serial: u32,
    theirs: ?u32 = null,
};

pub fn open(gpa: std.mem.Allocator, bus: *Bus, name: []const u8, id: []const u8) error{OutOfMemory}!Notifications {
    const own_name = try gpa.dupe(u8, name);
    errdefer gpa.free(own_name);
    const own_id = try gpa.dupe(u8, id);
    bus.hear("type='signal',sender='" ++ service ++ "',interface='" ++ service ++ "'");
    return .{ .gpa = gpa, .bus = bus, .name = own_name, .id = own_id, .capabilities = bus.call(.{ .to = service, .path = path, .interface = service, .member = "GetCapabilities" }) };
}

pub fn deinit(self: *Notifications) void {
    for (self.waiting.items) |n| self.forget(n);
    self.waiting.deinit(self.gpa);
    self.shown.deinit(self.gpa);
    self.gpa.free(self.name);
    self.gpa.free(self.id);
}

fn forget(self: *Notifications, n: desktop.Notification) void {
    self.gpa.free(n.title);
    self.gpa.free(n.body);
}

pub fn show(self: *Notifications, n: desktop.Notification) error{OutOfMemory}!void {
    if (self.markup != null) return self.send(n);
    var own = n;
    own.title = try self.gpa.dupe(u8, n.title);
    errdefer self.gpa.free(own.title);
    own.body = try self.gpa.dupe(u8, n.body);
    errdefer self.gpa.free(own.body);
    try self.waiting.append(self.gpa, own);
}

fn send(self: *Notifications, n: desktop.Notification) error{OutOfMemory}!void {
    if (self.shown.items.len == most) _ = self.shown.orderedRemove(0);
    try self.shown.ensureUnusedCapacity(self.gpa, 1);
    var b: Body = .{ .gpa = self.gpa };
    defer b.deinit();
    b.str(self.name);
    b.u(0);
    b.str(self.id);
    b.str(n.title);
    if (self.markup.?) {
        const body = try escaped(self.gpa, n.body);
        defer self.gpa.free(body);
        b.str(body);
    } else b.str(n.body);
    const actions = b.open(4);
    if (n.clickable) {
        b.str("default");
        b.str("");
    }
    b.close(actions);
    const hints = b.open(8);
    if (self.id.len > 0) {
        b.entry("desktop-entry", "s");
        b.str(self.id);
    }
    b.close(hints);
    b.i(-1);
    const serial = self.bus.call(.{ .to = service, .path = path, .interface = service, .member = "Notify", .signature = "susssasa{sv}i", .body = b.done() orelse return error.OutOfMemory }) orelse return;
    self.shown.appendAssumeCapacity(.{ .ours = n.id, .serial = serial });
}

fn escaped(gpa: std.mem.Allocator, s: []const u8) error{OutOfMemory}![]u8 {
    var out: std.ArrayList(u8) = .empty;
    errdefer out.deinit(gpa);
    for (s) |c| try out.appendSlice(gpa, switch (c) {
        '<' => "&lt;",
        '>' => "&gt;",
        '&' => "&amp;",
        else => &.{c},
    });
    return out.toOwnedSlice(gpa);
}

/// Takes a message for the notifications; whether it was one.
pub fn handle(self: *Notifications, m: *const Bus.Message, told: desktop.Told) bool {
    var r = m.reader();
    switch (m.kind) {
        .call => return false,
        .answer, .failure => {
            if (self.capabilities != null and m.reply_to == self.capabilities.?) {
                self.capabilities = null;
                self.markup = m.kind == .answer and has(&r, "body-markup");
                for (self.waiting.items) |n| {
                    self.send(n) catch {};
                    self.forget(n);
                }
                self.waiting.clearRetainingCapacity();
                return true;
            }
            for (self.shown.items, 0..) |*s, i| if (s.theirs == null and s.serial == m.reply_to) {
                if (m.kind == .answer) if (r.u()) |id| {
                    s.theirs = id;
                    return true;
                } else |_| {};
                std.log.warn("the desktop did not show a notification ({s})", .{m.failure});
                _ = self.shown.orderedRemove(i);
                return true;
            };
            return false;
        },
        .signal => {
            const clicked = m.is(service, "ActionInvoked");
            if (!clicked and !m.is(service, "NotificationClosed")) return false;
            const id = r.u() catch return true;
            for (self.shown.items, 0..) |s, i| if (s.theirs == id) {
                if (clicked) told.notification(s.ours) else _ = self.shown.orderedRemove(i);
                return true;
            };
            return true;
        },
    }
}

fn has(r: anytype, what: []const u8) bool {
    const end = r.array(4) catch return false;
    while (r.at < end) if (std.mem.eql(u8, r.str() catch return false, what)) return true;
    return false;
}
