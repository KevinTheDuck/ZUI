//! Timing functions with the exact semantics of CSS `<easing-function>`.
//!
//! Parity matters here: the web app animates with `cubic-bezier(0.2, 0.8, 0.2, 1)` (--ease) and
//! `cubic-bezier(0.34, 1.56, 0.64, 1)` (--spring), and a native port only feels identical if the
//! curve is solved the same way browsers solve it. The solver follows WebKit's UnitBezier:
//! a few Newton-Raphson steps on x(t), then bisection if Newton fails to converge.

const std = @import("std");

pub const Easing = union(enum) {
    linear,
    cubic_bezier: CubicBezier,
    /// CSS `steps(n, jump-end)`.
    steps: u16,
    /// A damped spring, for motion that should follow the pointer or be interrupted often.
    /// Not a CSS function; `duration` of the animation is ignored and the spring settles on its own.
    spring: Spring,

    pub const ease: Easing = .{ .cubic_bezier = .init(0.25, 0.1, 0.25, 1.0) };
    pub const ease_in: Easing = .{ .cubic_bezier = .init(0.42, 0.0, 1.0, 1.0) };
    pub const ease_out: Easing = .{ .cubic_bezier = .init(0.0, 0.0, 0.58, 1.0) };
    pub const ease_in_out: Easing = .{ .cubic_bezier = .init(0.42, 0.0, 0.58, 1.0) };

    pub fn cubic(x1: f32, y1: f32, x2: f32, y2: f32) Easing {
        return .{ .cubic_bezier = .init(x1, y1, x2, y2) };
    }

    /// Maps linear progress `p` in [0, 1] to eased progress. Cubic beziers may leave [0, 1]
    /// (overshoot), which is intended: `--spring` overshoots by about 10%.
    pub fn apply(self: Easing, p: f32) f32 {
        const x = std.math.clamp(p, 0.0, 1.0);
        return switch (self) {
            .linear => x,
            .cubic_bezier => |c| c.solve(x),
            .steps => |n| blk: {
                if (n == 0) break :blk x;
                const nf: f32 = @floatFromInt(n);
                break :blk @min(1.0, @floor(x * nf) / nf);
            },
            .spring => |s| s.sample(x),
        };
    }
};

pub const CubicBezier = struct {
    // Polynomial coefficients, precomputed so sampling is three multiply-adds per axis.
    ax: f64,
    bx: f64,
    cx: f64,
    ay: f64,
    by: f64,
    cy: f64,

    pub fn init(x1: f32, y1: f32, x2: f32, y2: f32) CubicBezier {
        const p1x: f64 = x1;
        const p1y: f64 = y1;
        const p2x: f64 = x2;
        const p2y: f64 = y2;
        const cx = 3.0 * p1x;
        const bx = 3.0 * (p2x - p1x) - cx;
        const cy = 3.0 * p1y;
        const by = 3.0 * (p2y - p1y) - cy;
        return .{
            .cx = cx,
            .bx = bx,
            .ax = 1.0 - cx - bx,
            .cy = cy,
            .by = by,
            .ay = 1.0 - cy - by,
        };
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

    /// Finds t with x(t) == x, to well under a hundredth of a pixel over a 4K-wide animation.
    fn solveT(self: CubicBezier, x: f64) f64 {
        const epsilon = 1e-7;
        var t = x;
        var i: usize = 0;
        while (i < 8) : (i += 1) {
            const err = self.sampleX(t) - x;
            if (@abs(err) < epsilon) return t;
            const d = self.sampleDerivX(t);
            if (@abs(d) < 1e-6) break;
            t -= err / d;
        }
        var lo: f64 = 0.0;
        var hi: f64 = 1.0;
        t = x;
        while (lo < hi) {
            const v = self.sampleX(t);
            if (@abs(v - x) < epsilon) return t;
            if (x > v) lo = t else hi = t;
            t = (hi - lo) * 0.5 + lo;
            if (hi - lo < epsilon) break;
        }
        return t;
    }

    pub fn solve(self: CubicBezier, x: f32) f32 {
        if (x <= 0.0) return 0.0;
        if (x >= 1.0) return 1.0;
        return @floatCast(self.sampleY(self.solveT(x)));
    }
};

pub const Spring = struct {
    /// Damping ratio: 1 is critically damped, below 1 overshoots.
    damping: f32 = 0.8,
    /// Angular frequency in radians per unit of progress.
    stiffness: f32 = 14.0,

    pub fn sample(self: Spring, t: f32) f32 {
        const z = self.damping;
        const w = self.stiffness;
        if (z >= 1.0) {
            return 1.0 - (1.0 + w * t) * @exp(-w * t);
        }
        const wd = w * @sqrt(1.0 - z * z);
        return 1.0 - @exp(-z * w * t) * (@cos(wd * t) + (z * w / wd) * @sin(wd * t));
    }
};

const testing = std.testing;

test "css ease matches browsers at the midpoint" {
    // Chrome and WebKit both give 0.80240339 for `ease` at 50%.
    try testing.expectApproxEqAbs(@as(f32, 0.8024034), Easing.ease.apply(0.5), 1e-5);
}

test "endpoints are exact" {
    const curves = [_]Easing{ .linear, .ease, .ease_in, .ease_out, .ease_in_out, Easing.cubic(0.2, 0.8, 0.2, 1) };
    for (curves) |c| {
        try testing.expectEqual(@as(f32, 0), c.apply(0));
        try testing.expectEqual(@as(f32, 1), c.apply(1));
    }
}

test "the app's --spring curve overshoots" {
    const spring = Easing.cubic(0.34, 1.56, 0.64, 1);
    var peak: f32 = 0;
    var i: usize = 0;
    while (i <= 100) : (i += 1) {
        peak = @max(peak, spring.apply(@as(f32, @floatFromInt(i)) / 100.0));
    }
    try testing.expect(peak > 1.05 and peak < 1.15);
}

test "linear-ish bezier is the identity" {
    const lin = Easing.cubic(0, 0, 1, 1);
    try testing.expectApproxEqAbs(@as(f32, 0.3), lin.apply(0.3), 1e-5);
}

test "steps jump at the end of each interval" {
    const s: Easing = .{ .steps = 4 };
    try testing.expectEqual(@as(f32, 0), s.apply(0.2));
    try testing.expectEqual(@as(f32, 0.25), s.apply(0.3));
    try testing.expectEqual(@as(f32, 1), s.apply(1));
}

test "critically damped spring settles without overshoot" {
    const s = Spring{ .damping = 1, .stiffness = 12 };
    try testing.expect(s.sample(1) > 0.99);
    try testing.expect(s.sample(0.5) <= 1);
}
