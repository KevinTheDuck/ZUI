//! A 2D affine transform, CSS `matrix(a, b, c, d, tx, ty)`, laid out for the GPU.

const std = @import("std");
const Bounds = @import("primitives.zig").Bounds;

/// A 2D affine transform. Extern, as it is uploaded to the GPU as it is.
pub const Transform = extern struct {
    a: f32 = 1,
    b: f32 = 0,
    c: f32 = 0,
    d: f32 = 1,
    tx: f32 = 0,
    ty: f32 = 0,
    _pad: [2]f32 = .{ 0, 0 },

    pub const identity: Transform = .{};

    pub fn translate(x: f32, y: f32) Transform {
        return .{ .tx = x, .ty = y };
    }

    pub fn scale(sx: f32, sy: f32) Transform {
        return .{ .a = sx, .d = sy };
    }

    pub fn rotate(radians: f32) Transform {
        const s = @sin(radians);
        const k = @cos(radians);
        return .{ .a = k, .b = s, .c = -s, .d = k };
    }

    /// The product `self * rhs`: `rhs` applies first, as in a CSS transform list.
    pub fn mul(self: Transform, rhs: Transform) Transform {
        return .{
            .a = self.a * rhs.a + self.c * rhs.b,
            .b = self.b * rhs.a + self.d * rhs.b,
            .c = self.a * rhs.c + self.c * rhs.d,
            .d = self.b * rhs.c + self.d * rhs.d,
            .tx = self.a * rhs.tx + self.c * rhs.ty + self.tx,
            .ty = self.b * rhs.tx + self.d * rhs.ty + self.ty,
        };
    }

    /// `self` applied about the point (x, y), as with CSS `transform-origin`.
    pub fn around(self: Transform, x: f32, y: f32) Transform {
        return translate(x, y).mul(self).mul(translate(-x, -y));
    }

    pub fn apply(self: Transform, x: f32, y: f32) [2]f32 {
        return .{ self.a * x + self.c * y + self.tx, self.b * x + self.d * y + self.ty };
    }

    pub fn determinant(self: Transform) f32 {
        return self.a * self.d - self.b * self.c;
    }

    /// How many target units one local unit spans, for antialiasing widths.
    pub fn scaleFactor(self: Transform) f32 {
        return @sqrt(@abs(self.determinant()));
    }

    /// Whether it keeps area: one that flattens to a line or a point, or is not a number, has no
    /// inverse.
    pub fn isInvertible(self: Transform) bool {
        const det = @abs(self.determinant());
        return det >= 1e-12 and std.math.isFinite(det) and std.math.isFinite(self.tx) and std.math.isFinite(self.ty);
    }

    pub fn invert(self: Transform) ?Transform {
        if (!self.isInvertible()) return null;
        const det = self.determinant();
        const a = self.d / det;
        const b = -self.b / det;
        const c = -self.c / det;
        const d = self.a / det;
        return .{ .a = a, .b = b, .c = c, .d = d, .tx = -(a * self.tx + c * self.ty), .ty = -(b * self.tx + d * self.ty) };
    }

    pub fn isTranslation(self: Transform) bool {
        return self.a == 1 and self.b == 0 and self.c == 0 and self.d == 1;
    }

    /// The axis-aligned bounds of a transformed rectangle.
    pub fn mapBounds(self: Transform, r: Bounds) Bounds {
        if (self.isTranslation()) return .{ .x = r.x + self.tx, .y = r.y + self.ty, .w = r.w, .h = r.h };
        const pts = [4][2]f32{
            self.apply(r.x, r.y),
            self.apply(r.x + r.w, r.y),
            self.apply(r.x, r.y + r.h),
            self.apply(r.x + r.w, r.y + r.h),
        };
        var lo = pts[0];
        var hi = pts[0];
        for (pts[1..]) |pt| {
            lo = .{ @min(lo[0], pt[0]), @min(lo[1], pt[1]) };
            hi = .{ @max(hi[0], pt[0]), @max(hi[1], pt[1]) };
        }
        return .{ .x = lo[0], .y = lo[1], .w = hi[0] - lo[0], .h = hi[1] - lo[1] };
    }
};

comptime {
    std.debug.assert(@sizeOf(Transform) == 32);
}

test "inverse undoes a rotation about a point" {
    const t = Transform.rotate(0.7).mul(.scale(2, 3)).around(40, 10);
    const inv = t.invert().?;
    const p = inv.apply(t.apply(5, -7)[0], t.apply(5, -7)[1]);
    try std.testing.expectApproxEqAbs(@as(f32, 5), p[0], 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, -7), p[1], 1e-4);
}

test "mapBounds of a quarter turn" {
    const r = Transform.rotate(std.math.pi / 2.0).mapBounds(.{ .x = 0, .y = 0, .w = 10, .h = 4 });
    try std.testing.expectApproxEqAbs(@as(f32, -4), r.x, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 4), r.w, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 10), r.h, 1e-4);
}
