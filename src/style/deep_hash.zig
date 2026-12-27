//! A hash of a value and everything it points to, for caching what is computed from styles
//! rebuilt each render: a style made again with the same values hashes the same wherever it
//! lives, and one that differs anywhere it reaches hashes differently. Values mix in a word at
//! a time, as styles are mostly empty fields and a hash call per field would cost more than
//! computing the style.

const std = @import("std");
const scene = @import("scene");

/// Two independent 64-bit lanes: caches that take equal hashes for equal values key by both,
/// so two different styles sharing a key is as likely as guessing a 128-bit number.
pub const Hasher = struct {
    a: u64,
    b: u64,

    pub fn init(seed: u64) Hasher {
        return .{ .a = seed ^ 0x2d35_8dcc_aa6c_78a5, .b = seed ^ 0xe703_7ed1_a0b4_28db };
    }

    /// Mixes in one word, as wyhash's multiply-fold does, into each lane with its own secrets.
    pub fn word(self: *Hasher, x: u64) void {
        self.a = mum(self.a ^ 0x8bb8_4b93_962e_acc9, x ^ 0x4b33_a62e_d433_d4a3);
        self.b = mum(self.b ^ 0x5899_65cc_7537_4cc3, x ^ 0x1d8e_4e27_c47d_124f);
    }

    pub fn bytes(self: *Hasher, b: []const u8) void {
        self.word(std.hash.Wyhash.hash(self.a, b));
        self.word(std.hash.Wyhash.hash(self.b, b));
    }

    pub fn final(self: Hasher) u64 {
        return @truncate(self.final128());
    }

    pub fn final128(self: Hasher) u128 {
        var m = self;
        m.word(0xa076_1d64_78bd_642f);
        return @as(u128, m.a) << 64 | m.b;
    }

    fn mum(x: u64, y: u64) u64 {
        const r = @as(u128, x) *% y;
        return @as(u64, @truncate(r)) ^ @as(u64, @truncate(r >> 64));
    }
};

/// Mixes `v` into `h`, following pointers and slices. Floats hash by value, so `-0` is `0`.
/// A struct may do it itself with `hashInto(self, h)`.
pub fn deep(h: *Hasher, v: anytype) void {
    const T = @TypeOf(v);
    switch (@typeInfo(T)) {
        .void, .null => {},
        .bool => h.word(@intFromBool(v)),
        .int => |i| if (i.bits > 64)
            h.bytes(std.mem.asBytes(&v))
        else if (i.signedness == .signed)
            h.word(@bitCast(@as(i64, v)))
        else
            h.word(@as(u64, v)),
        .@"enum" => deep(h, @backingInt(v)),
        .float => {
            const x: f64 = if (v == 0) 0 else v;
            h.word(@bitCast(x));
        },
        .optional => if (v) |x| {
            h.word(1);
            deep(h, x);
        } else h.word(0),
        .array => for (v) |x| deep(h, x),
        .vector => |info| for (0..info.len) |i| deep(h, v[i]),
        .pointer => |p| switch (p.size) {
            .one => switch (@typeInfo(p.child)) {
                .@"fn", .@"opaque" => h.word(@intFromPtr(v)),
                // Copies keep a document by its address (`deep_copy`), so two alike are two.
                .@"struct" => if (p.child == scene.Svg) h.word(@intFromPtr(v)) else deep(h, v.*),
                else => deep(h, v.*),
            },
            .slice => {
                h.word(v.len);
                if (p.child == u8) h.bytes(v) else for (v) |x| deep(h, x);
            },
            .many, .c => h.word(@intFromPtr(v)),
        },
        .@"struct" => |s| if (@hasDecl(T, "hashInto"))
            v.hashInto(h)
        else if (s.layout == .@"packed")
            deep(h, @as(s.backing_integer.?, @bitCast(v)))
        else
            fields(h, &v, s.field_names),
        .@"union" => |u| {
            if (u.tag_type == null) @compileError("untagged union " ++ @typeName(T));
            deep(h, std.meta.activeTag(v));
            switch (v) {
                inline else => |x| deep(h, x),
            }
        },
        else => @compileError("cannot hash " ++ @typeName(T)),
    }
}

/// Which optional fields are set, 64 to a word, then the values there are.
fn fields(h: *Hasher, v: anytype, comptime names: []const [:0]const u8) void {
    var set: u64 = 0;
    comptime var n = 0;
    inline for (names) |name| if (@typeInfo(@TypeOf(@field(v, name))) == .optional) {
        set |= @as(u64, @intFromBool(@field(v, name) != null)) << (n % 64);
        n += 1;
        if (n % 64 == 0) {
            h.word(set);
            set = 0;
        }
    };
    if (n % 64 != 0) h.word(set);
    inline for (names) |name| if (@typeInfo(@TypeOf(@field(v, name))) == .optional) {
        if (@field(v, name)) |x| deep(h, x);
    } else deep(h, @field(v, name));
}

/// The deep hash of `v` alone.
pub fn of(v: anytype) u64 {
    var h: Hasher = .init(0);
    deep(&h, v);
    return h.final();
}

/// Both lanes of the deep hash of `v` alone.
pub fn of128(v: anytype) u128 {
    var h: Hasher = .init(0);
    deep(&h, v);
    return h.final128();
}

test "values that look alike hash alike wherever they live; any difference shows" {
    const Style = @import("Style.zig");
    const a: Style = .{ .opacity = 0.5, .hover = &.{ .opacity = 1 }, .background = .{ .layers = &.{.hex("#123456")} } };
    // The same values, built at run time elsewhere.
    var hover: Style = .{ .opacity = 1 };
    var paints = [_]@import("values.zig").Paint{.color(.hex("#123456"))};
    const b: Style = .{ .opacity = 0.5, .hover = &hover, .background = .{ .layers = &paints } };
    try std.testing.expectEqual(of(a), of(b));
    // A difference behind a pointer shows.
    hover.opacity = 0.9;
    try std.testing.expect(of(a) != of(b));
    hover.opacity = 1;
    paints[0] = .color(.hex("#123457"));
    try std.testing.expect(of(a) != of(b));
    // Negative zero is zero; null is not zero; order matters.
    try std.testing.expectEqual(of(@as(f32, 0)), of(@as(f32, -0.0)));
    try std.testing.expect(of(@as(?f32, null)) != of(@as(?f32, 0)));
    try std.testing.expect(of([2]u8{ 1, 2 }) != of([2]u8{ 2, 1 }));
    try std.testing.expect(of(@as([]const u8, "ab")) != of(@as([]const u8, "ba")));
}

test "optional fields hash by which are set, past 64 of them too" {
    const Pair = struct { a: ?u8 = null, b: ?u8 = null };
    const pairs = [_]Pair{ .{}, .{ .a = 0 }, .{ .b = 0 }, .{ .a = 0, .b = 0 }, .{ .a = 1 }, .{ .b = 1 } };
    for (pairs, 0..) |a, i| for (pairs, 0..) |b, j| try std.testing.expectEqual(i == j, of128(a) == of128(b));

    const Style = @import("Style.zig");
    const none = of128(Style{});
    var seen: std.AutoHashMapUnmanaged(u128, void) = .empty;
    defer seen.deinit(std.testing.allocator);
    inline for (@typeInfo(Style).@"struct".field_names) |name| if (@FieldType(Style, name) == ?f32) {
        var s: Style = .{};
        @field(s, name) = 0;
        try std.testing.expect(of128(s) != none);
        try std.testing.expect(!(try seen.getOrPut(std.testing.allocator, of128(s))).found_existing);
    };
}

test "lengths hash by the terms they have" {
    const Len = @import("values.zig").Len;
    const lens = [_]Len{
        .auto,                      .zero,                      .px(1),                  .px(2),         .d(1),
        .em(1),                     .rem(1),                    .pct(1),                 .pct(0),        .vw(1),
        .vh(1),                     .px(-1),                    Len.px(1).plus(.rem(1)), .fitTo(.px(1)), Len.px(1).plus(.em(1)),
        .token(@fromBackingInt(0)), .token(@fromBackingInt(1)),
    };
    for (lens, 0..) |a, i| for (lens, 0..) |b, j| try std.testing.expectEqual(i == j, of128(a) == of128(b));
    try std.testing.expectEqual(of(Len.zero), of(Len.px(-0.0)));
}

test "documents alike at two addresses are two, as copies keep them by address" {
    const a: scene.Svg = .{ .size = .{ 1, 1 }, .view = .{ 0, 0, 1, 1 }, .parts = &.{} };
    var b = a;
    b.size = .{ 1, 1 };
    try std.testing.expect(of(@as(*const scene.Svg, &a)) != of(@as(*const scene.Svg, &b)));
}

test "an enum as wide as its integer hashes" {
    const Wide = enum(u64) { small = 1, large = 0xffff_ffff_ffff_ffff };
    try std.testing.expect(of(Wide.small) != of(Wide.large));
}
