//! An sRGB color with alpha, read from and written as CSS writes them.

const std = @import("std");

const Color = @This();

r: f32,
g: f32,
b: f32,
a: f32 = 1,

pub const transparent: Color = .{ .r = 0, .g = 0, .b = 0, .a = 0 };
pub const white: Color = .{ .r = 1, .g = 1, .b = 1 };
pub const black: Color = .{ .r = 0, .g = 0, .b = 0 };
// As CSS names them.
pub const red: Color = parse("red") catch unreachable;
pub const orange: Color = parse("orange") catch unreachable;
pub const yellow: Color = parse("yellow") catch unreachable;
pub const green: Color = parse("green") catch unreachable;
pub const teal: Color = parse("teal") catch unreachable;
pub const blue: Color = parse("blue") catch unreachable;
pub const purple: Color = parse("purple") catch unreachable;
pub const pink: Color = parse("pink") catch unreachable;
pub const gray: Color = parse("gray") catch unreachable;

/// The names of the theme colors. Their values in light and in dark mode are set with
/// `App.setColors` or by the installed `kit.Look`.
pub const Name = enum {
    /// A window's.
    background,
    text,
    /// Quieter text.
    muted,
    /// The background of cards and controls.
    surface,
    border,
    accent,
    /// Text on an accent background.
    on_accent,
    danger,
    success,
    warning,
};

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

/// Parses a CSS color: `#hex`, `rgb()`, `rgba()`, `hsl()`, `hsla()`, a named color or
/// `transparent`.
pub fn parse(input: []const u8) ParseError!Color {
    const s = std.mem.trim(u8, input, " \t\n");
    if (std.ascii.eqlIgnoreCase(s, "transparent")) return transparent;
    if (s.len > 0 and s[0] == '#') return parseHex(s);
    const open = std.mem.indexOfScalar(u8, s, '(') orelse return named(s) orelse error.InvalidColor;
    const name = s[0..open];
    if (s[s.len - 1] != ')') return error.InvalidColor;
    if (std.ascii.eqlIgnoreCase(name, "hsl") or std.ascii.eqlIgnoreCase(name, "hsla")) return hsl(s[open + 1 .. s.len - 1]);
    if (!std.ascii.eqlIgnoreCase(name, "rgb") and !std.ascii.eqlIgnoreCase(name, "rgba")) return error.InvalidColor;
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
    for (v) |x| if (!std.math.isFinite(x)) return error.InvalidColor;
    for (v[0..3]) |*x| x.* = std.math.clamp(x.*, 0, 255);
    return .{ .r = v[0] / 255.0, .g = v[1] / 255.0, .b = v[2] / 255.0, .a = std.math.clamp(v[3], 0, 1) };
}

pub fn withAlpha(self: Color, a: f32) Color {
    var c = self;
    c.a = a;
    return c;
}

/// Returns `color-mix(in srgb, a p%, b)`. Components are interpolated with premultiplied alpha, as
/// specified by CSS Color 5.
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

/// A color as hue in degrees, from 0 to 360, and saturation and value from 0 to 1.
pub const Hsv = struct {
    h: f32 = 0,
    s: f32 = 0,
    v: f32 = 0,

    pub fn color(self: Hsv, alpha: f32) Color {
        const c = self.v * self.s;
        const at = @mod(self.h, 360) / 60;
        const x = c * (1 - @abs(@mod(at, 2) - 1));
        const m = self.v - c;
        const rgb: [3]f32 = switch (@as(u8, @intFromFloat(at))) {
            0 => .{ c, x, 0 },
            1 => .{ x, c, 0 },
            2 => .{ 0, c, x },
            3 => .{ 0, x, c },
            4 => .{ x, 0, c },
            else => .{ c, 0, x },
        };
        return .{ .r = rgb[0] + m, .g = rgb[1] + m, .b = rgb[2] + m, .a = alpha };
    }
};

/// Converts to HSV. The hue of grays and the saturation of black are 0.
pub fn hsv(self: Color) Hsv {
    const most = @max(self.r, self.g, self.b);
    const c = most - @min(self.r, self.g, self.b);
    if (c <= 0) return .{ .v = most };
    const h = if (most == self.r) @mod((self.g - self.b) / c, 6) else if (most == self.g) (self.b - self.r) / c + 2 else (self.r - self.g) / c + 4;
    return .{ .h = h * 60, .s = c / most, .v = most };
}

/// Formats the color as `#rrggbb`, or as `#rrggbbaa` if it is not opaque.
pub fn hexText(self: Color, buf: *[9]u8) []const u8 {
    const channel = struct {
        fn f(x: f32) u8 {
            return @intCast(std.math.clamp(byte(x), 0, 255));
        }
    }.f;
    const a = channel(self.a);
    const all = std.fmt.bufPrint(buf, "#{x:0>2}{x:0>2}{x:0>2}{x:0>2}", .{ channel(self.r), channel(self.g), channel(self.b), a }) catch unreachable;
    return if (a == 255) all[0..7] else all;
}

fn unit(v: u8) f32 {
    return @as(f32, @floatFromInt(v)) / 255.0;
}

/// Past a byte's range colors in motion still differ, but no further than fits.
fn byte(x: f32) i32 {
    if (std.math.isNan(x)) return 0;
    return @intFromFloat(@round(std.math.clamp(x, -1e6, 1e6) * 255.0));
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

/// Returns the CSS color with this name, ignoring case, or null.
pub fn named(name: []const u8) ?Color {
    for (names) |n| if (std.ascii.eqlIgnoreCase(n[0], name)) {
        const v = n[1];
        return rgba8(@truncate(v >> 16), @truncate(v >> 8), @truncate(v), 1);
    };
    return null;
}

/// The arguments of `hsl()`: a hue in degrees (or `deg`, `turn`), saturation and lightness in
/// percent, and an optional alpha.
fn hsl(args: []const u8) ParseError!Color {
    var it = std.mem.tokenizeAny(u8, args, ", /");
    var v: [4]f32 = .{ 0, 0, 0, 1 };
    var n: usize = 0;
    while (it.next()) |tok| : (n += 1) {
        if (n >= 4) return error.InvalidColor;
        v[n] = switch (n) {
            0 => if (std.mem.endsWith(u8, tok, "turn"))
                try std.fmt.parseFloat(f32, tok[0 .. tok.len - 4]) * 360
            else
                try std.fmt.parseFloat(f32, if (std.mem.endsWith(u8, tok, "deg")) tok[0 .. tok.len - 3] else tok),
            1, 2 => try std.fmt.parseFloat(f32, if (std.mem.endsWith(u8, tok, "%")) tok[0 .. tok.len - 1] else tok) / 100,
            else => if (tok[tok.len - 1] == '%') try std.fmt.parseFloat(f32, tok[0 .. tok.len - 1]) / 100 else try std.fmt.parseFloat(f32, tok),
        };
    }
    if (n < 3) return error.InvalidColor;
    for (v) |x| if (!std.math.isFinite(x)) return error.InvalidColor;
    v[3] = std.math.clamp(v[3], 0, 1);
    const h = @mod(v[0], 360) / 30;
    const sat = std.math.clamp(v[1], 0, 1);
    const light = std.math.clamp(v[2], 0, 1);
    const a = sat * @min(light, 1 - light);
    const k = struct {
        fn f(n0: f32, hh: f32, l: f32, aa: f32) f32 {
            const kk = @mod(n0 + hh, 12);
            return l - aa * @max(-1, @min(@min(kk - 3, 9 - kk), 1));
        }
    };
    return .{ .r = k.f(0, h, light, a), .g = k.f(8, h, light, a), .b = k.f(4, h, light, a), .a = v[3] };
}

const names = [_]struct { []const u8, u24 }{
    .{ "aliceblue", 0xf0f8ff },       .{ "antiquewhite", 0xfaebd7 },      .{ "aqua", 0x00ffff },                 .{ "aquamarine", 0x7fffd4 },
    .{ "azure", 0xf0ffff },           .{ "beige", 0xf5f5dc },             .{ "bisque", 0xffe4c4 },               .{ "black", 0x000000 },
    .{ "blanchedalmond", 0xffebcd },  .{ "blue", 0x0000ff },              .{ "blueviolet", 0x8a2be2 },           .{ "brown", 0xa52a2a },
    .{ "burlywood", 0xdeb887 },       .{ "cadetblue", 0x5f9ea0 },         .{ "chartreuse", 0x7fff00 },           .{ "chocolate", 0xd2691e },
    .{ "coral", 0xff7f50 },           .{ "cornflowerblue", 0x6495ed },    .{ "cornsilk", 0xfff8dc },             .{ "crimson", 0xdc143c },
    .{ "cyan", 0x00ffff },            .{ "darkblue", 0x00008b },          .{ "darkcyan", 0x008b8b },             .{ "darkgoldenrod", 0xb8860b },
    .{ "darkgray", 0xa9a9a9 },        .{ "darkgreen", 0x006400 },         .{ "darkgrey", 0xa9a9a9 },             .{ "darkkhaki", 0xbdb76b },
    .{ "darkmagenta", 0x8b008b },     .{ "darkolivegreen", 0x556b2f },    .{ "darkorange", 0xff8c00 },           .{ "darkorchid", 0x9932cc },
    .{ "darkred", 0x8b0000 },         .{ "darksalmon", 0xe9967a },        .{ "darkseagreen", 0x8fbc8f },         .{ "darkslateblue", 0x483d8b },
    .{ "darkslategray", 0x2f4f4f },   .{ "darkslategrey", 0x2f4f4f },     .{ "darkturquoise", 0x00ced1 },        .{ "darkviolet", 0x9400d3 },
    .{ "deeppink", 0xff1493 },        .{ "deepskyblue", 0x00bfff },       .{ "dimgray", 0x696969 },              .{ "dimgrey", 0x696969 },
    .{ "dodgerblue", 0x1e90ff },      .{ "firebrick", 0xb22222 },         .{ "floralwhite", 0xfffaf0 },          .{ "forestgreen", 0x228b22 },
    .{ "fuchsia", 0xff00ff },         .{ "gainsboro", 0xdcdcdc },         .{ "ghostwhite", 0xf8f8ff },           .{ "gold", 0xffd700 },
    .{ "goldenrod", 0xdaa520 },       .{ "gray", 0x808080 },              .{ "green", 0x008000 },                .{ "greenyellow", 0xadff2f },
    .{ "grey", 0x808080 },            .{ "honeydew", 0xf0fff0 },          .{ "hotpink", 0xff69b4 },              .{ "indianred", 0xcd5c5c },
    .{ "indigo", 0x4b0082 },          .{ "ivory", 0xfffff0 },             .{ "khaki", 0xf0e68c },                .{ "lavender", 0xe6e6fa },
    .{ "lavenderblush", 0xfff0f5 },   .{ "lawngreen", 0x7cfc00 },         .{ "lemonchiffon", 0xfffacd },         .{ "lightblue", 0xadd8e6 },
    .{ "lightcoral", 0xf08080 },      .{ "lightcyan", 0xe0ffff },         .{ "lightgoldenrodyellow", 0xfafad2 }, .{ "lightgray", 0xd3d3d3 },
    .{ "lightgreen", 0x90ee90 },      .{ "lightgrey", 0xd3d3d3 },         .{ "lightpink", 0xffb6c1 },            .{ "lightsalmon", 0xffa07a },
    .{ "lightseagreen", 0x20b2aa },   .{ "lightskyblue", 0x87cefa },      .{ "lightslategray", 0x778899 },       .{ "lightslategrey", 0x778899 },
    .{ "lightsteelblue", 0xb0c4de },  .{ "lightyellow", 0xffffe0 },       .{ "lime", 0x00ff00 },                 .{ "limegreen", 0x32cd32 },
    .{ "linen", 0xfaf0e6 },           .{ "magenta", 0xff00ff },           .{ "maroon", 0x800000 },               .{ "mediumaquamarine", 0x66cdaa },
    .{ "mediumblue", 0x0000cd },      .{ "mediumorchid", 0xba55d3 },      .{ "mediumpurple", 0x9370db },         .{ "mediumseagreen", 0x3cb371 },
    .{ "mediumslateblue", 0x7b68ee }, .{ "mediumspringgreen", 0x00fa9a }, .{ "mediumturquoise", 0x48d1cc },      .{ "mediumvioletred", 0xc71585 },
    .{ "midnightblue", 0x191970 },    .{ "mintcream", 0xf5fffa },         .{ "mistyrose", 0xffe4e1 },            .{ "moccasin", 0xffe4b5 },
    .{ "navajowhite", 0xffdead },     .{ "navy", 0x000080 },              .{ "oldlace", 0xfdf5e6 },              .{ "olive", 0x808000 },
    .{ "olivedrab", 0x6b8e23 },       .{ "orange", 0xffa500 },            .{ "orangered", 0xff4500 },            .{ "orchid", 0xda70d6 },
    .{ "palegoldenrod", 0xeee8aa },   .{ "palegreen", 0x98fb98 },         .{ "paleturquoise", 0xafeeee },        .{ "palevioletred", 0xdb7093 },
    .{ "papayawhip", 0xffefd5 },      .{ "peachpuff", 0xffdab9 },         .{ "peru", 0xcd853f },                 .{ "pink", 0xffc0cb },
    .{ "plum", 0xdda0dd },            .{ "powderblue", 0xb0e0e6 },        .{ "purple", 0x800080 },               .{ "rebeccapurple", 0x663399 },
    .{ "red", 0xff0000 },             .{ "rosybrown", 0xbc8f8f },         .{ "royalblue", 0x4169e1 },            .{ "saddlebrown", 0x8b4513 },
    .{ "salmon", 0xfa8072 },          .{ "sandybrown", 0xf4a460 },        .{ "seagreen", 0x2e8b57 },             .{ "seashell", 0xfff5ee },
    .{ "sienna", 0xa0522d },          .{ "silver", 0xc0c0c0 },            .{ "skyblue", 0x87ceeb },              .{ "slateblue", 0x6a5acd },
    .{ "slategray", 0x708090 },       .{ "slategrey", 0x708090 },         .{ "snow", 0xfffafa },                 .{ "springgreen", 0x00ff7f },
    .{ "steelblue", 0x4682b4 },       .{ "tan", 0xd2b48c },               .{ "teal", 0x008080 },                 .{ "thistle", 0xd8bfd8 },
    .{ "tomato", 0xff6347 },          .{ "turquoise", 0x40e0d0 },         .{ "violet", 0xee82ee },               .{ "wheat", 0xf5deb3 },
    .{ "white", 0xffffff },           .{ "whitesmoke", 0xf5f5f5 },        .{ "yellow", 0xffff00 },               .{ "yellowgreen", 0x9acd32 },
};

test "named colors and hsl()" {
    try std.testing.expectEqual(rgba8(211, 211, 211, 1), try parse("lightgrey"));
    try std.testing.expectEqual(rgba8(102, 51, 153, 1), try parse("RebeccaPurple"));
    const first = try parse("hsl(0, 100%, 50%)");
    try std.testing.expectApproxEqAbs(@as(f32, 1), first.r, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0), first.g, 1e-5);
    const second = try parse("hsla(180deg 100% 25% / 50%)");
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), second.g, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), second.b, 1e-5);
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), second.a, 1e-5);
    try std.testing.expectError(error.InvalidColor, parse("notacolor"));
}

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

test "channels are held to their range, and what is no number is no color" {
    try testing.expect((try parse("rgb(1e20, -5, 0 / 9)")).eql8(rgba8(255, 0, 0, 1)));
    for ([_][]const u8{ "rgb(nan, 0, 0)", "rgb(inf, 0, 0)", "hsl(nan, 50%, 50%)", "hsl(10ged, 50%, 50%)" }) |s|
        try testing.expect(std.meta.isError(parse(s)));
    try testing.expect(!(Color{ .r = 1e30, .g = 0, .b = 0, .a = std.math.nan(f32) }).eql8(.black));
}

test "to hue, saturation and value and back, and as hex" {
    var buf: [9]u8 = undefined;
    for ([_][]const u8{ "#000000", "#ffffff", "#808080", "#ff0000", "#00ff00", "#0000ff", "#12a4c9", "#c91254", "#fefa3d", "#7a26ff" }) |s| {
        const c = try parseHex(s);
        const back = c.hsv().color(1);
        try testing.expectEqualStrings(s, back.hexText(&buf));
    }
    try testing.expectApproxEqAbs(@as(f32, 240), hex("#0000ff").hsv().h, 0.01);
    try testing.expectEqualStrings("#ff000080", rgba8(255, 0, 0, 0.5).hexText(&buf));
}
