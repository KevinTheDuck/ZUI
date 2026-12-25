//! Shows the app's windows to screen readers over AT-SPI, the desktop's accessibility bus. It
//! joins that bus only while the desktop says that something listens there, so an app nobody
//! reads has no tree to build.

const std = @import("std");
const platform = @import("platform");
const input = @import("input");
const Tree = @import("../../Tree.zig");
const Place = @import("../../Readers.zig").Place;
const Source = @import("../../Readers.zig").Source;
const answers = @import("answers.zig");
const changes = @import("changes.zig");
const meaning = @import("meaning.zig");

const Bridge = @This();
const Allocator = std.mem.Allocator;
const Bus = platform.Bus;

pub const root_path = "/org/a11y/atspi/accessible/root";
const null_path = "/org/a11y/atspi/null";
const properties = "org.freedesktop.DBus.Properties";
const launcher = "org.a11y.Bus";
const status = "org.a11y.Status";

gpa: Allocator,
/// The app's, copied.
name: []const u8,
/// The user's bus, which says whether anything listens and where.
session: ?*Bus,
/// The calls on it not answered yet.
asked_status: ?u32 = null,
asked_address: ?u32 = null,
wanted: bool = false,
/// The accessibility bus.
bus: ?*Bus = null,
asked_embed: ?u32 = null,
/// What the desktop calls itself there: the app's parent.
desktop: ?struct { name: []const u8, path: []const u8 } = null,
/// The number the desktop gave the app.
id: i32 = 0,
windows: std.ArrayList(*Window) = .empty,
requests: std.ArrayList(Request) = .empty,

pub const Window = struct {
    id: u32,
    tree: Tree,
    /// To be filled before `changed`.
    next: Tree,
    place: Place = .{},
    active: bool = false,
    /// Not shown yet.
    fresh: bool = true,
};

pub const Request = struct {
    window: u32,
    node: u64,
    what: input.Act,
};

/// A node of a window, or the app over them all.
pub const Ref = struct { window: u32 = 0, node: u64 = 0 };

pub fn open(gpa: Allocator, name: []const u8, _: Source) error{OutOfMemory}!Bridge {
    var self: Bridge = .{ .gpa = gpa, .name = try gpa.dupe(u8, name), .session = platform.sessionBus() };
    if (self.session) |s| {
        s.hear("type='signal',sender='" ++ launcher ++ "',interface='" ++ properties ++ "',member='PropertiesChanged',arg0='" ++ status ++ "'");
        self.askStatus();
    }
    return self;
}

pub fn deinit(self: *Bridge) void {
    self.leave();
    self.windows.deinit(self.gpa);
    self.requests.deinit(self.gpa);
    if (self.session) |s| s.close();
    self.gpa.free(self.name);
}

/// A window is there from when it is first shown.
pub fn opened(_: *Bridge, _: u32, _: ?*anyopaque) error{OutOfMemory}!void {}

/// Whether anything reads the app.
pub fn on(self: *const Bridge) bool {
    return self.bus != null;
}

/// What is shown of a window, made when it is not there yet.
pub fn window(self: *Bridge, id: u32) error{OutOfMemory}!*Window {
    for (self.windows.items) |w| if (w.id == id) return w;
    const w = try self.gpa.create(Window);
    errdefer self.gpa.destroy(w);
    w.* = .{ .id = id, .tree = .init(self.gpa), .next = .init(self.gpa) };
    try self.windows.append(self.gpa, w);
    return w;
}

/// Puts `next` in place of the window's tree and tells readers what is different.
pub fn changed(self: *Bridge, w: *Window, place: Place, active: bool) error{OutOfMemory}!void {
    var arena: std.heap.ArenaAllocator = .init(self.gpa);
    defer arena.deinit();
    const events = try changes.between(arena.allocator(), .{ .tree = &w.tree, .active = w.active }, .{ .tree = &w.next, .active = active });
    const title = if (w.next.get(Tree.window_id)) |n| n.name else "";
    w.place = place;
    if (w.fresh) {
        self.emit(.{}, "Object", "ChildrenChanged", "add", @intCast(self.windows.items.len - 1), 0, .{ .node = Tree.window_id }, w.id);
        self.emitWindow(w, "Create", title);
    }
    if (active != w.active) self.emitWindow(w, if (active) "Activate" else "Deactivate", title);
    for (events) |e| {
        // What a window opens with is not news.
        if (w.fresh and e.what == .Announcement) continue;
        self.emit(.{ .window = w.id, .node = e.node }, "Object", @tagName(e.what), e.detail, e.a, e.b, e.with, w.id);
    }
    std.mem.swap(Tree, &w.tree, &w.next);
    w.active = active;
    w.fresh = false;
}

pub fn closed(self: *Bridge, id: u32) void {
    for (self.windows.items, 0..) |w, i| if (w.id == id) {
        if (!w.fresh) {
            self.emitWindow(w, "Destroy", "");
            self.emit(.{}, "Object", "ChildrenChanged", "remove", @intCast(i), 0, .{ .node = Tree.window_id }, w.id);
        }
        self.drop(self.windows.orderedRemove(i));
        return;
    };
}

fn drop(self: *Bridge, w: *Window) void {
    w.tree.deinit();
    w.next.deinit();
    self.gpa.destroy(w);
}

/// The oldest thing a reader asked for that is not done yet; `done` with it after.
pub fn take(self: *Bridge) ?Request {
    return if (self.requests.items.len == 0) null else self.requests.orderedRemove(0);
}

pub fn done(self: *Bridge, r: Request) void {
    if (r.what == .set_text) self.gpa.free(r.what.set_text);
}

pub fn ask(self: *Bridge, r: Request) error{OutOfMemory}!void {
    var own = r;
    if (r.what == .set_text) own.what = .{ .set_text = try self.gpa.dupe(u8, r.what.set_text) };
    errdefer self.done(own);
    try self.requests.append(self.gpa, own);
}

/// Answers what came since the last time.
pub fn serve(self: *Bridge) void {
    if (self.session) |s| while (s.next()) |m| {
        defer Bus.free(m);
        self.heard(m) catch {};
    };
    const bus = self.bus orelse return;
    while (bus.next()) |m| {
        defer Bus.free(m);
        if (m.kind == .answer and self.asked_embed != null and m.reply_to == self.asked_embed.?) {
            self.asked_embed = null;
            self.settle(m) catch {};
        } else if (m.kind == .call) self.answer(bus, m);
    }
}

fn answer(self: *Bridge, bus: *Bus, m: *const Bus.Message) void {
    var arena: std.heap.ArenaAllocator = .init(self.gpa);
    defer arena.deinit();
    var b: Bus.Body = .{ .gpa = arena.allocator() };
    const signature = answers.answer(self, arena.allocator(), m, &b) catch return bus.refuse(m);
    bus.answer(m, signature, b.done() orelse return bus.refuse(m));
}

fn askStatus(self: *Bridge) void {
    var b: Bus.Body = .{ .gpa = self.gpa };
    defer b.deinit();
    b.str(status);
    self.asked_status = self.session.?.call(.{ .to = launcher, .path = "/org/a11y/bus", .interface = properties, .member = "GetAll", .signature = "s", .body = b.done() orelse return });
}

/// A message of the user's bus.
fn heard(self: *Bridge, m: *const Bus.Message) error{ Bad, OutOfMemory }!void {
    if (m.kind == .call) return self.session.?.refuse(m);
    var r = m.reader();
    if (m.is(properties, "PropertiesChanged")) {
        // Which one is not said by all; ask for both.
        self.askStatus();
    } else if (m.kind == .answer and self.asked_status != null and m.reply_to == self.asked_status.?) {
        self.asked_status = null;
        const wanted = try listens(&r);
        if (wanted == self.wanted) return;
        self.wanted = wanted;
        if (!wanted) return self.leave();
        self.asked_address = self.session.?.call(.{ .to = launcher, .path = "/org/a11y/bus", .interface = launcher, .member = "GetAddress" });
    } else if (m.kind == .answer and self.asked_address != null and m.reply_to == self.asked_address.?) {
        self.asked_address = null;
        if (!self.wanted or self.bus != null) return;
        self.bus = .open(try r.str(), platform.Platform.wake);
        self.embed();
    }
}

/// Whether the desktop's `a{sv}` has something listening.
fn listens(r: *Bus.Reader) error{Bad}!bool {
    const end = try r.array(8);
    var any = false;
    while (r.at < end) {
        try r.pad(8);
        const name = try r.str();
        if (!std.mem.eql(u8, try r.sig(), "b")) return any;
        const value = try r.u() != 0;
        if (std.mem.eql(u8, name, "IsEnabled") or std.mem.eql(u8, name, "ScreenReaderEnabled")) any = any or value;
    }
    return any;
}

fn embed(self: *Bridge) void {
    const bus = self.bus orelse return;
    var b: Bus.Body = .{ .gpa = self.gpa };
    defer b.deinit();
    b.str(bus.name);
    b.str(root_path);
    self.asked_embed = bus.call(.{ .to = "org.a11y.atspi.Registry", .path = root_path, .interface = "org.a11y.atspi.Socket", .member = "Embed", .signature = "(so)", .body = b.done() orelse return });
}

fn settle(self: *Bridge, m: *const Bus.Message) error{ Bad, OutOfMemory }!void {
    var r = m.reader();
    const name = try self.gpa.dupe(u8, try r.str());
    errdefer self.gpa.free(name);
    self.forgetDesktop();
    self.desktop = .{ .name = name, .path = try self.gpa.dupe(u8, try r.str()) };
}

fn forgetDesktop(self: *Bridge) void {
    const d = self.desktop orelse return;
    self.gpa.free(d.name);
    self.gpa.free(d.path);
    self.desktop = null;
}

fn leave(self: *Bridge) void {
    if (self.bus) |b| b.close();
    self.bus = null;
    self.asked_embed = null;
    self.forgetDesktop();
    for (self.windows.items) |w| self.drop(w);
    self.windows.clearRetainingCapacity();
    while (self.take()) |r| self.done(r);
}

/// Writes who and where `at` is, as an `(so)`; nobody for null.
pub fn putRef(self: *const Bridge, b: *Bus.Body, at: ?Ref) void {
    b.pad(8);
    const r = at orelse {
        b.str("");
        b.str(null_path);
        return;
    };
    var buf: [96]u8 = undefined;
    b.str(if (self.bus) |bus| bus.name else "");
    b.str(pathOf(r, &buf));
}

pub fn pathOf(at: Ref, buf: *[96]u8) []const u8 {
    if (at.node == 0) return root_path;
    return std.fmt.bufPrint(buf, "/org/a11y/atspi/accessible/{d}/{x}", .{ at.window, at.node }) catch unreachable;
}

pub fn refAt(path: []const u8) ?Ref {
    if (std.mem.eql(u8, path, root_path)) return .{};
    const lead = "/org/a11y/atspi/accessible/";
    if (!std.mem.startsWith(u8, path, lead)) return null;
    const slash = std.mem.indexOfScalarPos(u8, path, lead.len, '/') orelse return null;
    const node = std.fmt.parseInt(u64, path[slash + 1 ..], 16) catch return null;
    if (node == 0) return null;
    return .{ .window = std.fmt.parseInt(u32, path[lead.len..slash], 10) catch return null, .node = node };
}

fn emitWindow(self: *Bridge, w: *const Window, member: []const u8, title: []const u8) void {
    self.emit(.{ .window = w.id, .node = Tree.window_id }, "Window", member, "", 0, 0, .{ .text = title }, w.id);
}

/// `with`'s node is one of `in`.
fn emit(self: *Bridge, at: Ref, comptime kind: []const u8, member: []const u8, detail: []const u8, x: i32, y: i32, with: changes.Event.With, in: u32) void {
    const bus = self.bus orelse return;
    var b: Bus.Body = .{ .gpa = self.gpa };
    defer b.deinit();
    b.str(detail);
    b.i(x);
    b.i(y);
    switch (with) {
        .none => {
            b.sig("i");
            b.i(0);
        },
        .text => |s| {
            b.sig("s");
            b.str(s);
        },
        .number => |v| {
            b.sig("d");
            b.double(v);
        },
        .node => |id| {
            b.sig("(so)");
            self.putRef(&b, .{ .window = in, .node = id });
        },
    }
    b.close(b.open(8));
    var buf: [96]u8 = undefined;
    bus.signal(pathOf(at, &buf), "org.a11y.atspi.Event." ++ kind, member, "siiva{sv}", b.done() orelse return);
}

test "a path names a node and comes back as it" {
    var buf: [96]u8 = undefined;
    for ([_]Ref{ .{}, .{ .window = 7, .node = 1 }, .{ .window = 1, .node = 0xdead_beef_0000_0001 } }) |r|
        try std.testing.expectEqual(r, refAt(pathOf(r, &buf)).?);
    for ([_][]const u8{ "", "/", "/org/a11y/atspi/accessible/", "/org/a11y/atspi/accessible/1", "/org/a11y/atspi/accessible/1/0", "/org/a11y/atspi/accessible/x/1", null_path }) |p|
        try std.testing.expectEqual(null, refAt(p));
}

test {
    _ = answers;
    _ = changes;
    _ = meaning;
}
