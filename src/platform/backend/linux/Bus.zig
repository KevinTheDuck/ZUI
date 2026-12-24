//! The user's message bus, through which the desktop shows tray icons and notifications: just
//! enough of D-Bus to call, answer and hear signals. A thread reads; everything else is the
//! main thread's, which takes what came with `next`.

const std = @import("std");
const linux = std.os.linux;
const wire = @import("wire.zig");

const Bus = @This();
const gpa = std.heap.c_allocator;

pub const Message = wire.Message;
pub const Body = wire.Body;
pub const Reader = wire.Reader;

const longest = 1 << 24;

fd: i32,
serial: u32 = 0,
/// What the bus calls the app, as `:1.42`.
name: []u8 = &.{},
wake: *const fn () void,
thread: ?std.Thread = null,
lock: std.atomic.Mutex = .unlocked,
/// Messages that came, oldest first.
waiting: std.ArrayList(*Message) = .empty,

/// Null when the user has no bus, or it does not answer. `wake` is called on another thread as
/// messages come.
pub fn open(address: []const u8, wake: *const fn () void) ?*Bus {
    const self = gpa.create(Bus) catch return null;
    self.* = .{ .fd = connect(address) orelse {
        gpa.destroy(self);
        return null;
    }, .wake = wake };
    self.greet() catch {
        self.close();
        return null;
    };
    self.thread = std.Thread.spawn(.{}, listen, .{self}) catch {
        self.close();
        return null;
    };
    return self;
}

pub fn close(self: *Bus) void {
    // It ends the thread's read.
    _ = linux.shutdown(self.fd, linux.SHUT.RDWR);
    if (self.thread) |t| t.join();
    _ = linux.close(self.fd);
    for (self.waiting.items) |m| m.free(gpa);
    self.waiting.deinit(gpa);
    gpa.free(self.name);
    gpa.destroy(self);
}

/// The oldest message not taken yet; the caller frees it.
pub fn next(self: *Bus) ?*Message {
    self.hold();
    defer self.lock.unlock();
    return if (self.waiting.items.len == 0) null else self.waiting.orderedRemove(0);
}

pub fn free(m: *Message) void {
    m.free(gpa);
}

pub const Call = struct {
    to: []const u8,
    path: []const u8,
    interface: []const u8,
    member: []const u8,
    signature: []const u8 = "",
    body: []const u8 = "",
};

/// Calls a method; the serial its answer comes with, or null when the bus is gone.
pub fn call(self: *Bus, c: Call) ?u32 {
    return self.send(.{ .kind = .call, .path = c.path, .interface = c.interface, .member = c.member, .destination = c.to, .signature = c.signature, .body = c.body });
}

/// Answers call `m`, if it wants one.
pub fn answer(self: *Bus, m: *const Message, signature: []const u8, body: []const u8) void {
    if (m.no_reply) return;
    _ = self.send(.{ .kind = .answer, .reply_to = m.serial, .destination = m.sender, .signature = signature, .body = body });
}

pub fn refuse(self: *Bus, m: *const Message) void {
    if (m.no_reply) return;
    _ = self.send(.{ .kind = .failure, .reply_to = m.serial, .destination = m.sender, .failure = "org.freedesktop.DBus.Error.UnknownMethod" });
}

pub fn signal(self: *Bus, path: []const u8, interface: []const u8, member: []const u8, signature: []const u8, body: []const u8) void {
    _ = self.send(.{ .kind = .signal, .path = path, .interface = interface, .member = member, .signature = signature, .body = body });
}

/// Asks for the signals `rule` matches.
pub fn hear(self: *Bus, rule: []const u8) void {
    var b: Body = .{ .gpa = gpa };
    defer b.deinit();
    b.str(rule);
    _ = self.call(.{ .to = "org.freedesktop.DBus", .path = "/org/freedesktop/DBus", .interface = "org.freedesktop.DBus", .member = "AddMatch", .signature = "s", .body = b.done() orelse return });
}

fn send(self: *Bus, m: Message) ?u32 {
    self.serial += 1;
    var out = m;
    out.serial = self.serial;
    const bytes = out.encode(gpa) catch return null;
    defer gpa.free(bytes);
    writeAll(self.fd, bytes) catch return null;
    return self.serial;
}

fn greet(self: *Bus) !void {
    var buf: [128]u8 = undefined;
    var uid: [10]u8 = undefined;
    const digits = std.fmt.bufPrint(&uid, "{d}", .{linux.getuid()}) catch unreachable;
    try writeAll(self.fd, std.fmt.bufPrint(&buf, "\x00AUTH EXTERNAL {x}\r\n", .{digits}) catch unreachable);
    var n: usize = 0;
    while (std.mem.indexOf(u8, buf[0..n], "\r\n") == null) {
        if (n == buf.len) return error.Refused;
        n += try readSome(self.fd, buf[n..]);
    }
    if (!std.mem.startsWith(u8, &buf, "OK ")) return error.Refused;
    try writeAll(self.fd, "BEGIN\r\n");
    const hello = self.call(.{ .to = "org.freedesktop.DBus", .path = "/org/freedesktop/DBus", .interface = "org.freedesktop.DBus", .member = "Hello" }) orelse return error.Gone;
    while (true) {
        const m = try self.read();
        defer m.free(gpa);
        if (m.reply_to != hello) continue;
        if (m.kind != .answer) return error.Refused;
        var r = m.reader();
        self.name = try gpa.dupe(u8, try r.str());
        return;
    }
}

fn listen(self: *Bus) void {
    while (true) {
        const m = self.read() catch |err| switch (err) {
            // One this cannot read is left out.
            error.Bad => continue,
            else => return,
        };
        {
            self.hold();
            defer self.lock.unlock();
            self.waiting.append(gpa, m) catch {
                m.free(gpa);
                continue;
            };
        }
        self.wake();
    }
}

fn hold(self: *Bus) void {
    while (!self.lock.tryLock()) std.Thread.yield() catch {};
}

fn read(self: *Bus) error{ Gone, Bad, OutOfMemory }!*Message {
    var head: [16]u8 = undefined;
    try readAll(self.fd, &head);
    const n = wire.sizeOf(&head) orelse return error.Gone;
    if (n > longest) return error.Gone;
    const bytes = try gpa.alloc(u8, n);
    errdefer gpa.free(bytes);
    @memcpy(bytes[0..16], &head);
    try readAll(self.fd, bytes[16..]);
    const m = try gpa.create(Message);
    errdefer gpa.destroy(m);
    m.* = try .decode(bytes);
    return m;
}

/// Connects to the first of `address`'s sockets that answers.
fn connect(address: []const u8) ?i32 {
    var each = std.mem.splitScalar(u8, address, ';');
    while (each.next()) |one| {
        const rest = if (std.mem.startsWith(u8, one, "unix:")) one["unix:".len..] else continue;
        var pairs = std.mem.splitScalar(u8, rest, ',');
        while (pairs.next()) |pair| {
            const eq = std.mem.indexOfScalar(u8, pair, '=') orelse continue;
            const abstract = std.mem.eql(u8, pair[0..eq], "abstract");
            if (!abstract and !std.mem.eql(u8, pair[0..eq], "path")) continue;
            var at: linux.sockaddr.un = .{ .path = @splat(0) };
            const lead: usize = @intFromBool(abstract);
            const path = unescape(pair[eq + 1 ..], at.path[lead .. at.path.len - 1]) orelse continue;
            const fd = linux.socket(linux.AF.UNIX, linux.SOCK.STREAM | linux.SOCK.CLOEXEC, 0);
            if (linux.errno(fd) != .SUCCESS) return null;
            const len = @offsetOf(linux.sockaddr.un, "path") + path.len + 1;
            if (linux.errno(linux.connect(@intCast(fd), @ptrCast(&at), @intCast(len))) == .SUCCESS) return @intCast(fd);
            _ = linux.close(@intCast(fd));
        }
    }
    return null;
}

/// An address's value, whose unusual bytes are written `%2f`.
fn unescape(s: []const u8, out: []u8) ?[]u8 {
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (n += 1) {
        if (n == out.len) return null;
        if (s[i] == '%') {
            if (i + 3 > s.len) return null;
            out[n] = std.fmt.parseInt(u8, s[i + 1 ..][0..2], 16) catch return null;
            i += 3;
        } else {
            out[n] = s[i];
            i += 1;
        }
    }
    return out[0..n];
}

fn readAll(fd: i32, into: []u8) error{Gone}!void {
    var n: usize = 0;
    while (n < into.len) n += try readSome(fd, into[n..]);
}

fn readSome(fd: i32, into: []u8) error{Gone}!usize {
    while (true) {
        const n = linux.read(fd, into.ptr, into.len);
        switch (linux.errno(n)) {
            .SUCCESS => return if (n == 0) error.Gone else n,
            .INTR => {},
            else => return error.Gone,
        }
    }
}

fn writeAll(fd: i32, bytes: []const u8) error{Gone}!void {
    var left = bytes;
    while (left.len > 0) {
        const n = linux.sendto(fd, left.ptr, left.len, linux.MSG.NOSIGNAL, null, 0);
        switch (linux.errno(n)) {
            .SUCCESS => left = left[n..],
            .INTR => {},
            else => return error.Gone,
        }
    }
}

test unescape {
    var buf: [8]u8 = undefined;
    try std.testing.expectEqualStrings("/a b", unescape("/a%20b", &buf).?);
    try std.testing.expectEqual(null, unescape("/a%2", &buf));
    try std.testing.expectEqual(null, unescape("/far/too/long", &buf));
}
