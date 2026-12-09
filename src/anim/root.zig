const easing = @import("easing.zig");

pub const Easing = easing.Easing;
pub const CubicBezier = easing.CubicBezier;
pub const Spring = easing.Spring;

test {
    _ = easing;
}
