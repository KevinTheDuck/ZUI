//! Colors as the web app writes them, resolved once at style time instead of on every paint.
//!
//! B2Course's stylesheets use `color-mix(in srgb, …)` over 70 times and theme tokens as hex or
//! `rgba()`. These are parsed and mixed here with CSS semantics so a token table can be generated
//! from tokens.css and match the browser bit for bit (to 1/255).

const std = @import("std");

/// Straight-alpha sRGB, each channel in [0, 1]. This is what CSS computes with; the renderer
/// converts to premultiplied (and linear, where blending needs it) when it uploads instances.
pub const Color = struct {
    r: f32,
    g: f32,
    b: f32,
    a: f32 = 1,

    pub const transparent: Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 };
    pub const white: Color = .{ .r = 1, .g = 1, .b = 1 };
    pub const black: Color = .{ .r = 0, .g = 0, .b = 0 };

    pub fn rgba8(r: u8, g: u8, b: u8, a: f32) Color {
        return .{ .r = @as(f32, @floatFromInt(r)) / 255.0, .g = @as(f32, @floatFromInt(g)) / 255.0, .b = @as(f32, @floatFromInt(b)) / 255.0, .a = a };
    }

    /// `#rgb`, `#rgba`, `#rrggbb` or `#rrggbbaa`.
    pub fn hex(comptime s: []const u8) Color {
        return comptime parseHex(s) catch @compileError("bad hex color: " ++ s);
    }

    pub fn parseHex(s: []const u8) !Color {
        if (s.len == 0 or s[0] != '#') return error.InvalidColor;
        const h = s[1..];
        var c: [4]u8 = .{ 0, 0, 0, 255 };
        switch (h.len) {
            3, 4 => for (h, 0..) |ch, i| {
                const v = try nibble(ch);
                c[i] = v * 17;
            },
            6, 8 => for (0..h.len / 2) |i| {
                c[i] = (try nibble(h[2 * i])) * 16 + try nibble(h[2 * i + 1]);
            },
            else => return error.InvalidColor,
        }
        return rgba8(c[0], c[1], c[2], @as(f32, @floatFromInt(c[3])) / 255.0);
    }

    /// `#…`, `rgb(r, g, b)`, `rgba(r, g, b, a)` or `transparent`: the forms tokens.css uses.
    pub fn parse(s_in: []const u8) !Color {
        const s = std.mem.trim(u8, s_in, " \t\n");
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

    /// `color-mix(in srgb, a p%, b)`: interpolation of premultiplied components, as the CSS
    /// Color 5 spec requires. Mixing with `transparent` therefore keeps the hue: mixing white
    /// 30% with transparent gives white at 30% alpha, not grey.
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

    /// Straight-alpha interpolation, used when animating between two resolved colors
    /// (CSS transitions also interpolate premultiplied; this is that, and the name says so).
    pub fn lerp(a: Color, b: Color, t: f32) Color {
        return mix(b, t, a);
    }

    pub fn eql8(a: Color, b: Color) bool {
        const q = struct {
            fn f(x: f32) i32 {
                return @intFromFloat(@round(x * 255.0));
            }
        };
        return q.f(a.r) == q.f(b.r) and q.f(a.g) == q.f(b.g) and q.f(a.b) == q.f(b.b) and q.f(a.a) == q.f(b.a);
    }
};

fn nibble(c: u8) !u8 {
    return switch (c) {
        '0'...'9' => c - '0',
        'a'...'f' => c - 'a' + 10,
        'A'...'F' => c - 'A' + 10,
        else => error.InvalidColor,
    };
}

const testing = std.testing;

test "hex forms" {
    try testing.expect(Color.hex("#0d0d0d").eql8(Color.rgba8(13, 13, 13, 1)));
    try testing.expect(Color.hex("#fff").eql8(Color.white));
    try testing.expect((try Color.parseHex("#ff000080")).eql8(Color.rgba8(255, 0, 0, 128.0 / 255.0)));
    try testing.expectError(error.InvalidColor, Color.parseHex("#12"));
}

test "rgba() as tokens.css writes it" {
    const c = try Color.parse("rgba(255, 255, 255, 0.075)");
    try testing.expect(c.eql8(Color.rgba8(255, 255, 255, 0.075)));
    try testing.expect((try Color.parse("transparent")).eql8(Color.transparent));
}

test "color-mix with transparent keeps the hue (the ::selection wash)" {
    // color-mix(in srgb, var(--accent) 30%, transparent) with --accent: #ffffff
    const m = Color.mix(Color.white, 0.30, Color.transparent);
    try testing.expect(m.eql8(Color.white.withAlpha(0.30)));
}

test "color-mix of two opaque colors is a plain average" {
    const m = Color.mix(Color.hex("#ff0000"), 0.25, Color.hex("#0000ff"));
    try testing.expect(m.eql8(Color.rgba8(64, 0, 191, 1)));
}
