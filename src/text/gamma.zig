//! Skia's mask gamma, which Chromium applies to grayscale glyph coverage: a table per text color
//! luminance (eight levels) that thickens light text on dark and thins dark text on light, as
//! blending in linear light would.

const std = @import("std");
const Color = @import("core").Color;

/// Skia's SK_GAMMA_EXPONENT and SK_GAMMA_CONTRAST as Chromium builds it on Linux.
pub const exponent: f32 = 1.2;
pub const contrast: f32 = 0.2;

pub const levels = 8;

/// The luminance level of a text color.
pub fn level(color: Color) u8 {
    const luma = 0.2126 * toLuma(color.r) + 0.7152 * toLuma(color.g) + 0.0722 * toLuma(color.b);
    const lum: u32 = @intFromFloat(@round(fromLuma(luma) * 255));
    return @intCast(lum >> 5);
}

fn toLuma(x: f32) f32 {
    return std.math.pow(f32, std.math.clamp(x, 0, 1), exponent);
}

fn fromLuma(x: f32) f32 {
    return std.math.pow(f32, std.math.clamp(x, 0, 1), 1 / exponent);
}

/// The coverage correction for text of luminance `lvl`.
pub fn table(lvl: u8) [256]u8 {
    const q: u32 = lvl;
    const src = @as(f32, @floatFromInt(q << 5 | q << 2 | q >> 1)) / 255;
    const lin_src = toLuma(src);
    // Skia guesses the background as the opposite luminance.
    const dst = 1 - src;
    const lin_dst = toLuma(dst);
    const adjusted = contrast * lin_dst;
    var out: [256]u8 = undefined;
    for (&out, 0..) |*v, i| {
        const raw = @as(f32, @floatFromInt(i)) / 255;
        const a = raw + (1 - raw) * adjusted * raw;
        if (@abs(src - dst) < 1.0 / 256.0) {
            v.* = @intFromFloat(@round(255 * a));
            continue;
        }
        const lin_out = lin_src * a + (1 - a) * lin_dst;
        const result = (fromLuma(lin_out) - dst) / (src - dst);
        v.* = @intFromFloat(std.math.clamp(@round(255 * result), 0, 255));
    }
    return out;
}

test "light text gains coverage and dark text loses it" {
    const white = table(level(.white));
    const black = table(level(.black));
    try std.testing.expect(white[128] > 128);
    try std.testing.expect(black[128] < 128);
    try std.testing.expectEqual(@as(u8, 255), white[255]);
    try std.testing.expectEqual(@as(u8, 0), black[0]);
}
