//! The curves transitions and animations follow over their time.

const std = @import("std");

pub const Easing = union(enum) {
    linear,
    cubic_bezier: CubicBezier,
    steps: u16,
    spring: Spring,

    pub const ease: Easing = .cubic(0.25, 0.1, 0.25, 1.0);
    pub const ease_in: Easing = .cubic(0.42, 0.0, 1.0, 1.0);
    pub const ease_out: Easing = .cubic(0.0, 0.0, 0.58, 1.0);
    pub const ease_in_out: Easing = .cubic(0.42, 0.0, 0.58, 1.0);

    pub fn cubic(x1: f32, y1: f32, x2: f32, y2: f32) Easing {
        return .{ .cubic_bezier = .init(x1, y1, x2, y2) };
    }

    pub fn apply(self: Easing, p: f32) f32 {
        const x = std.math.clamp(p, 0.0, 1.0);
        return switch (self) {
            .linear => x,
            .cubic_bezier => |c| c.solve(x),
            .steps => |n| if (n == 0) x else @min(1.0, @floor(x * @as(f32, @floatFromInt(n))) / @as(f32, @floatFromInt(n))),
            .spring => |s| s.sample(x),
        };
    }
};

/// A cubic Bézier curve. Results match browsers.
pub const CubicBezier = struct {
    ax: f64,
    bx: f64,
    cx: f64,
    ay: f64,
    by: f64,
    cy: f64,

    pub fn init(x1: f32, y1: f32, x2: f32, y2: f32) CubicBezier {
        const cx = 3.0 * @as(f64, x1);
        const bx = 3.0 * (@as(f64, x2) - x1) - cx;
        const cy = 3.0 * @as(f64, y1);
        const by = 3.0 * (@as(f64, y2) - y1) - cy;
        return .{ .cx = cx, .bx = bx, .ax = 1.0 - cx - bx, .cy = cy, .by = by, .ay = 1.0 - cy - by };
    }

    pub fn solve(self: CubicBezier, x: f32) f32 {
        if (x <= 0.0) return 0.0;
        if (x >= 1.0) return 1.0;
        return @floatCast(self.sampleY(self.solveT(x)));
    }

    /// Returns the slope of the curve at progress `x`.
    pub fn slope(self: CubicBezier, x: f32) f32 {
        const t = self.solveT(std.math.clamp(@as(f64, x), 0, 1));
        const dx = self.sampleDerivX(t);
        if (dx == 0) return 0;
        return @floatCast(self.sampleDerivY(t) / dx);
    }

    fn sampleDerivY(self: CubicBezier, t: f64) f64 {
        return (3.0 * self.ay * t + 2.0 * self.by) * t + self.cy;
    }

    fn sampleX(self: CubicBezier, t: f64) f64 {
        return ((self.ax * t + self.bx) * t + self.cx) * t;
    }

    fn sampleY(self: CubicBezier, t: f64) f64 {
        return ((self.ay * t + self.by) * t + self.cy) * t;
    }

    fn sampleDerivX(self: CubicBezier, t: f64) f64 {
        return (3.0 * self.ax * t + 2.0 * self.bx) * t + self.cx;
    }

    fn solveT(self: CubicBezier, x: f64) f64 {
        const epsilon = 1e-7;
        var t = x;
        for (0..8) |_| {
            const err = self.sampleX(t) - x;
            if (@abs(err) < epsilon) return t;
            const d = self.sampleDerivX(t);
            if (@abs(d) < 1e-6) break;
            t -= err / d;
        }
        var lo: f64 = 0.0;
        var hi: f64 = 1.0;
        t = x;
        while (hi - lo >= epsilon) {
            const v = self.sampleX(t);
            if (@abs(v - x) < epsilon) return t;
            if (x > v) lo = t else hi = t;
            t = (hi - lo) * 0.5 + lo;
        }
        return t;
    }
};

pub const Spring = struct {
    damping: f32 = 0.8,
    stiffness: f32 = 14.0,

    /// Returns the value at time `t`. A damping below 1 overshoots, 1 is critically damped, and
    /// values above 1 are slower. Negative values are treated as 0.
    pub fn sample(self: Spring, t: f32) f32 {
        const z = @max(self.damping, 0);
        const w = @max(self.stiffness, 0);
        const off = @sqrt(@abs(1.0 - z * z));
        if (off < 1e-3) return 1.0 - (1.0 + w * t) * @exp(-w * t);
        if (z > 1.0) {
            const slow = z - off;
            const fast = z + off;
            return 1.0 - (fast * @exp(-slow * w * t) - slow * @exp(-fast * w * t)) / (2 * off);
        }
        const wd = w * off;
        return 1.0 - @exp(-z * w * t) * (@cos(wd * t) + z / off * @sin(wd * t));
    }
};

const testing = std.testing;

test "ease matches browsers at the midpoint" {
    try testing.expectApproxEqAbs(@as(f32, 0.8024034), Easing.ease.apply(0.5), 1e-5);
}

test "endpoints are exact" {
    const curves = [_]Easing{ .linear, .ease, .ease_in, .ease_out, .ease_in_out, .cubic(0.2, 0.8, 0.2, 1) };
    for (curves) |c| {
        try testing.expectEqual(@as(f32, 0), c.apply(0));
        try testing.expectEqual(@as(f32, 1), c.apply(1));
    }
}

test "spring bezier overshoots" {
    const spring: Easing = .cubic(0.34, 1.56, 0.64, 1);
    var peak: f32 = 0;
    for (0..101) |i| peak = @max(peak, spring.apply(@as(f32, @floatFromInt(i)) / 100.0));
    try testing.expect(peak > 1.05 and peak < 1.15);
}

test "identity bezier" {
    try testing.expectApproxEqAbs(@as(f32, 0.3), Easing.cubic(0, 0, 1, 1).apply(0.3), 1e-5);
}

test "steps jump at interval ends" {
    const s: Easing = .{ .steps = 4 };
    try testing.expectEqual(@as(f32, 0), s.apply(0.2));
    try testing.expectEqual(@as(f32, 0.25), s.apply(0.3));
    try testing.expectEqual(@as(f32, 1), s.apply(1));
}

test "critically damped spring does not overshoot" {
    const s = Spring{ .damping = 1, .stiffness = 12 };
    try testing.expect(s.sample(1) > 0.99);
    try testing.expect(s.sample(0.5) <= 1);
}

test "a spring of any damping starts at 0 and settles, and one with no stiffness stays" {
    for ([_]f32{ 0.2, 0.999, 1, 1.001, 3 }) |z| {
        const s: Spring = .{ .damping = z, .stiffness = 14 };
        try testing.expectApproxEqAbs(@as(f32, 0), s.sample(0), 1e-4);
        try testing.expectApproxEqAbs(@as(f32, 1), s.sample(10), 1e-2);
    }
    // More damping is slower past 1.
    try testing.expect((Spring{ .damping = 3 }).sample(0.2) < (Spring{ .damping = 1 }).sample(0.2));
    try testing.expectEqual(@as(f32, 0), (Spring{ .stiffness = 0 }).sample(1));
    try testing.expect(std.math.isFinite((Spring{ .damping = -2 }).sample(1)));
}
