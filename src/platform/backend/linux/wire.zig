//! D-Bus messages as bytes.

const std = @import("std");

pub const Message = struct {
    kind: Kind = .call,
    no_reply: bool = false,
    serial: u32 = 0,
    reply_to: u32 = 0,
    path: []const u8 = "",
    interface: []const u8 = "",
    member: []const u8 = "",
    failure: []const u8 = "",
    destination: []const u8 = "",
    sender: []const u8 = "",
    signature: []const u8 = "",
    body: []const u8 = "",
    /// What the rest points into, of one that came.
    bytes: []u8 = &.{},

    pub const Kind = enum(u8) { call = 1, answer = 2, failure = 3, signal = 4 };

    pub fn free(m: *Message, gpa: std.mem.Allocator) void {
        gpa.free(m.bytes);
        gpa.destroy(m);
    }

    pub fn reader(m: *const Message) Reader {
        return .{ .bytes = m.body };
    }

    pub fn is(m: *const Message, interface: []const u8, member: []const u8) bool {
        return std.mem.eql(u8, m.interface, interface) and std.mem.eql(u8, m.member, member);
    }

    pub fn encode(m: *const Message, gpa: std.mem.Allocator) error{OutOfMemory}![]u8 {
        var b: Body = .{ .gpa = gpa };
        errdefer b.deinit();
        b.byte('l');
        b.byte(@backingInt(m.kind));
        b.byte(@intFromBool(m.no_reply));
        b.byte(1);
        b.u(@intCast(m.body.len));
        b.u(m.serial);
        const fields = b.open(8);
        const parts = [_]struct { u8, []const u8, []const u8 }{
            .{ 1, "o", m.path },        .{ 2, "s", m.interface }, .{ 3, "s", m.member },    .{ 4, "s", m.failure },
            .{ 6, "s", m.destination }, .{ 7, "s", m.sender },    .{ 8, "g", m.signature },
        };
        for (parts) |p| if (p[2].len > 0) {
            b.pad(8);
            b.byte(p[0]);
            b.sig(p[1]);
            if (p[1][0] == 'g') b.sig(p[2]) else b.str(p[2]);
        };
        if (m.reply_to != 0) {
            b.pad(8);
            b.byte(5);
            b.sig("u");
            b.u(m.reply_to);
        }
        b.close(fields);
        b.pad(8);
        b.raw(m.body);
        _ = b.done() orelse return error.OutOfMemory;
        return b.bytes.toOwnedSlice(gpa);
    }

    /// The message `bytes` hold, which it keeps.
    pub fn decode(bytes: []u8) error{Bad}!Message {
        const whole = sizeOf(bytes[0..16]) orelse return error.Bad;
        if (whole != bytes.len) return error.Bad;
        var m: Message = .{
            .kind = switch (bytes[1]) {
                1...4 => |k| @fromBackingInt(k),
                else => return error.Bad,
            },
            .no_reply = bytes[2] & 1 != 0,
            .serial = std.mem.readInt(u32, bytes[8..12], .little),
            .bytes = bytes,
        };
        const body_len = std.mem.readInt(u32, bytes[4..8], .little);
        m.body = bytes[bytes.len - body_len ..];
        var r: Reader = .{ .bytes = bytes[0 .. bytes.len - body_len], .at = 12 };
        const end = try r.array(8);
        while (r.at < end) {
            try r.pad(8);
            const code = try r.byte();
            const kind = try r.sig();
            if (kind.len != 1) return error.Bad;
            switch (kind[0]) {
                's', 'o' => {
                    const s = try r.str();
                    switch (code) {
                        1 => m.path = s,
                        2 => m.interface = s,
                        3 => m.member = s,
                        4 => m.failure = s,
                        6 => m.destination = s,
                        7 => m.sender = s,
                        else => {},
                    }
                },
                'g' => m.signature = try r.sig(),
                'u' => {
                    const v = try r.u();
                    if (code == 5) m.reply_to = v;
                },
                else => return error.Bad,
            }
        }
        return m;
    }
};

/// How long the message that starts with `head` is; null when it is not one.
pub fn sizeOf(head: *const [16]u8) ?usize {
    // Everyone on this machine writes numbers the way it does.
    if (head[0] != 'l' or head[3] != 1) return null;
    const body = std.mem.readInt(u32, head[4..8], .little);
    const fields = std.mem.readInt(u32, head[12..16], .little);
    if (body > 1 << 27 or fields > 1 << 26) return null;
    return std.mem.alignForward(usize, 16 + @as(usize, fields), 8) + body;
}

/// Values written one after the other. One that finds no memory leaves the whole without a
/// `done`.
pub const Body = struct {
    gpa: std.mem.Allocator,
    bytes: std.ArrayList(u8) = .empty,
    failed: bool = false,

    pub fn deinit(b: *Body) void {
        b.bytes.deinit(b.gpa);
    }

    pub fn done(b: *const Body) ?[]const u8 {
        return if (b.failed) null else b.bytes.items;
    }

    pub fn raw(b: *Body, s: []const u8) void {
        b.bytes.appendSlice(b.gpa, s) catch {
            b.failed = true;
        };
    }

    pub fn pad(b: *Body, to: usize) void {
        const n = b.bytes.items.len;
        b.raw("\x00\x00\x00\x00\x00\x00\x00\x00"[0 .. std.mem.alignForward(usize, n, to) - n]);
    }

    pub fn byte(b: *Body, v: u8) void {
        b.raw(&.{v});
    }

    pub fn u(b: *Body, v: u32) void {
        b.pad(4);
        b.raw(&std.mem.toBytes(std.mem.nativeToLittle(u32, v)));
    }

    pub fn i(b: *Body, v: i32) void {
        b.u(@bitCast(v));
    }

    pub fn double(b: *Body, v: f64) void {
        b.pad(8);
        b.raw(&std.mem.toBytes(std.mem.nativeToLittle(u64, @bitCast(v))));
    }

    pub fn boolean(b: *Body, v: bool) void {
        b.u(@intFromBool(v));
    }

    /// A string or an object's path. A byte that is no text would have the bus drop the app.
    pub fn str(b: *Body, s: []const u8) void {
        if (std.mem.indexOfScalar(u8, s, 0) != null or !std.unicode.utf8ValidateSlice(s)) return b.str("");
        b.u(@intCast(s.len));
        b.raw(s);
        b.byte(0);
    }

    pub fn sig(b: *Body, s: []const u8) void {
        b.byte(@intCast(s.len));
        b.raw(s);
        b.byte(0);
    }

    pub const Array = struct { len_at: usize, start: usize };

    /// Starts an array of values aligned to `each` bytes, which `close` ends.
    pub fn open(b: *Body, each: usize) Array {
        b.u(0);
        const len_at = b.bytes.items.len -| 4;
        b.pad(each);
        return .{ .len_at = len_at, .start = b.bytes.items.len };
    }

    pub fn close(b: *Body, a: Array) void {
        if (b.failed) return;
        std.mem.writeInt(u32, b.bytes.items[a.len_at..][0..4], @intCast(b.bytes.items.len - a.start), .little);
    }

    /// An entry of an `a{sv}`: its name and its value's type; the value goes after it.
    pub fn entry(b: *Body, name: []const u8, signature: []const u8) void {
        b.pad(8);
        b.str(name);
        b.sig(signature);
    }
};

pub const Reader = struct {
    bytes: []const u8,
    at: usize = 0,

    pub fn pad(r: *Reader, to: usize) error{Bad}!void {
        const n = std.mem.alignForward(usize, r.at, to);
        if (n > r.bytes.len) return error.Bad;
        r.at = n;
    }

    fn take(r: *Reader, n: usize) error{Bad}![]const u8 {
        if (n > r.bytes.len - r.at) return error.Bad;
        defer r.at += n;
        return r.bytes[r.at..][0..n];
    }

    pub fn byte(r: *Reader) error{Bad}!u8 {
        return (try r.take(1))[0];
    }

    pub fn u(r: *Reader) error{Bad}!u32 {
        try r.pad(4);
        return std.mem.readInt(u32, (try r.take(4))[0..4], .little);
    }

    pub fn i(r: *Reader) error{Bad}!i32 {
        return @bitCast(try r.u());
    }

    pub fn double(r: *Reader) error{Bad}!f64 {
        try r.pad(8);
        return @bitCast(std.mem.readInt(u64, (try r.take(8))[0..8], .little));
    }

    pub fn str(r: *Reader) error{Bad}![]const u8 {
        const s = try r.take(try r.u());
        if (try r.byte() != 0) return error.Bad;
        return s;
    }

    pub fn sig(r: *Reader) error{Bad}![]const u8 {
        const s = try r.take(try r.byte());
        if (try r.byte() != 0) return error.Bad;
        return s;
    }

    /// Where the array that starts here ends.
    pub fn array(r: *Reader, each: usize) error{Bad}!usize {
        const n = try r.u();
        try r.pad(each);
        if (n > r.bytes.len - r.at) return error.Bad;
        return r.at + n;
    }
};

test "a message comes back as it was sent, and one cut short or made up is refused" {
    const gpa = std.testing.allocator;
    var b: Body = .{ .gpa = gpa };
    defer b.deinit();
    b.str("héllo");
    b.boolean(true);
    b.double(-0.25);
    const a = b.open(8);
    b.entry("label", "s");
    b.str("Open");
    b.entry("id", "i");
    b.i(-7);
    b.close(a);
    const sent: Message = .{ .kind = .signal, .serial = 9, .reply_to = 4, .path = "/Menu", .interface = "a.b", .member = "Changed", .destination = ":1.2", .signature = "sbda{sv}", .body = b.done().? };
    const bytes = try sent.encode(gpa);
    defer gpa.free(bytes);
    try std.testing.expectEqual(bytes.len, sizeOf(bytes[0..16]).?);
    const m: Message = try .decode(bytes);
    try std.testing.expect(m.kind == .signal and m.serial == 9 and m.reply_to == 4 and m.is("a.b", "Changed"));
    try std.testing.expectEqualStrings("/Menu", m.path);
    try std.testing.expectEqualStrings("sbda{sv}", m.signature);
    var r = m.reader();
    try std.testing.expectEqualStrings("héllo", try r.str());
    try std.testing.expectEqual(@as(u32, 1), try r.u());
    try std.testing.expectEqual(@as(f64, -0.25), try r.double());
    const end = try r.array(8);
    try r.pad(8);
    try std.testing.expectEqualStrings("label", try r.str());
    try std.testing.expectEqualStrings("s", try r.sig());
    try std.testing.expectEqualStrings("Open", try r.str());
    try r.pad(8);
    try std.testing.expectEqualStrings("id", try r.str());
    try std.testing.expectEqualStrings("i", try r.sig());
    try std.testing.expectEqual(@as(i32, -7), try r.i());
    try std.testing.expectEqual(end, r.at);
    try std.testing.expectError(error.Bad, r.u());

    // Whatever comes in, reading it stays within it.
    var random: std.Random.DefaultPrng = .init(1);
    const broken = try gpa.dupe(u8, bytes);
    defer gpa.free(broken);
    for (0..2000) |_| {
        @memcpy(broken, bytes);
        for (0..3) |_| broken[random.random().uintLessThan(usize, broken.len)] = random.random().int(u8);
        const got = Message.decode(broken) catch continue;
        var rest = got.reader();
        _ = rest.str() catch continue;
        _ = rest.u() catch continue;
        _ = rest.array(8) catch continue;
    }
}
