const std = @import("std");

const Color = @This();

r: f32,
g: f32,
b: f32,
a: f32 = 1,

pub const transparent: Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 };
pub const white: Color = .{ .r = 1, .g = 1, .b = 1 };
pub const black: Color = .{ .r = 0, .g = 0, .b = 0 };

pub const ParseError = error{InvalidColor} || std.fmt.ParseFloatError;

pub fn rgba8(r: u8, g: u8, b: u8, a: f32) Color {
    return .{ .r = unit(r), .g = unit(g), .b = unit(b), .a = a };
}

pub fn hex(comptime s: []const u8) Color {
    return comptime parseHex(s) catch @compileError("bad hex color: " ++ s);
}

pub fn parseHex(s: []const u8) error{InvalidColor}!Color {
    if (s.len == 0 or s[0] != '#') return error.InvalidColor;
    const h = s[1..];
    var c: [4]u8 = .{ 0, 0, 0, 255 };
    switch (h.len) {
        3, 4 => for (h, 0..) |ch, i| {
            c[i] = try nibble(ch) * 17;
        },
        6, 8 => for (0..h.len / 2) |i| {
            c[i] = try nibble(h[2 * i]) * 16 + try nibble(h[2 * i + 1]);
        },
        else => return error.InvalidColor,
    }
    return rgba8(c[0], c[1], c[2], unit(c[3]));
}

pub fn parse(input: []const u8) ParseError!Color {
    const s = std.mem.trim(u8, input, " \t\n");
    if (std.mem.eql(u8, s, "transparent")) return transparent;
    if (s.len > 0 and s[0] == '#') return parseHex(s);
    const open = std.mem.indexOfScalar(u8, s, '(') orelse return error.InvalidColor;
    const name = s[0..open];
    if (!std.mem.eql(u8, name, "rgb") and !std.mem.eql(u8, name, "rgba")) return error.InvalidColor;
    if (s[s.len - 1] != ')') return error.InvalidColor;
    var it = std.mem.tokenizeAny(u8, s[open + 1 .. s.len - 1], ", /");
    var v: [4]f32 = .{ 0, 0, 0, 1 };
    var n: usize = 0;
    while (it.next()) |tok| : (n += 1) {
        if (n >= 4) return error.InvalidColor;
        if (tok[tok.len - 1] == '%') {
            const pct = try std.fmt.parseFloat(f32, tok[0 .. tok.len - 1]);
            v[n] = if (n == 3) pct / 100.0 else pct * 2.55;
        } else {
            v[n] = try std.fmt.parseFloat(f32, tok);
        }
    }
    if (n < 3) return error.InvalidColor;
    return .{ .r = v[0] / 255.0, .g = v[1] / 255.0, .b = v[2] / 255.0, .a = v[3] };
}

pub fn withAlpha(self: Color, a: f32) Color {
    var c = self;
    c.a = a;
    return c;
}

/// `color-mix(in srgb, a p%, b)`. CSS Color 5 interpolates premultiplied components,
/// so mixing with `transparent` keeps the hue.
pub fn mix(a: Color, p_a: f32, b: Color) Color {
    const p = std.math.clamp(p_a, 0.0, 1.0);
    const q = 1.0 - p;
    const alpha = a.a * p + b.a * q;
    if (alpha <= 0) return transparent;
    return .{
        .r = (a.r * a.a * p + b.r * b.a * q) / alpha,
        .g = (a.g * a.a * p + b.g * b.a * q) / alpha,
        .b = (a.b * a.a * p + b.b * b.a * q) / alpha,
        .a = alpha,
    };
}

pub fn lerp(a: Color, b: Color, t: f32) Color {
    return mix(b, t, a);
}

pub fn eql8(a: Color, b: Color) bool {
    return byte(a.r) == byte(b.r) and byte(a.g) == byte(b.g) and byte(a.b) == byte(b.b) and byte(a.a) == byte(b.a);
}

fn unit(v: u8) f32 {
    return @as(f32, @floatFromInt(v)) / 255.0;
}

fn byte(x: f32) i32 {
    return @intFromFloat(@round(x * 255.0));
}

fn nibble(c: u8) error{InvalidColor}!u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => error.InvalidColor,
    };
}

const testing = std.testing;

test "hex forms" {
    try testing.expect(hex("#0d0d0d").eql8(rgba8(13, 13, 13, 1)));
    try testing.expect(hex("#fff").eql8(white));
    try testing.expect((try parseHex("#ff000080")).eql8(rgba8(255, 0, 0, 128.0 / 255.0)));
    try testing.expectError(error.InvalidColor, parseHex("#12"));
}

test "rgba() and transparent" {
    try testing.expect((try parse("rgba(255, 255, 255, 0.075)")).eql8(rgba8(255, 255, 255, 0.075)));
    try testing.expect((try parse("transparent")).eql8(transparent));
}

test "mix with transparent keeps the hue" {
    try testing.expect(mix(white, 0.30, transparent).eql8(white.withAlpha(0.30)));
}

test "mix of opaque colors averages" {
    try testing.expect(mix(hex("#ff0000"), 0.25, hex("#0000ff")).eql8(rgba8(64, 0, 191, 1)));
}
