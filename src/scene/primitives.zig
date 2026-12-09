const std = @import("std");
const Color = @import("core").Color;

pub const Bounds = extern struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,
};

pub const Rgba = extern struct {
    r: f32,
    g: f32,
    b: f32,
    a: f32,

    pub fn from(c: Color) Rgba {
        return .{ .r = c.r, .g = c.g, .b = c.b, .a = c.a };
    }
};

/// Top, right, bottom, left.
pub const Edges = extern struct {
    top: f32 = 0,
    right: f32 = 0,
    bottom: f32 = 0,
    left: f32 = 0,

    pub fn all(v: f32) Edges {
        return .{ .top = v, .right = v, .bottom = v, .left = v };
    }
};

pub const Corners = extern struct {
    top_left: f32 = 0,
    top_right: f32 = 0,
    bottom_right: f32 = 0,
    bottom_left: f32 = 0,

    pub fn all(v: f32) Corners {
        return .{ .top_left = v, .top_right = v, .bottom_right = v, .bottom_left = v };
    }

    /// CSS shrinks all radii by one factor when adjacent radii exceed a side.
    pub fn fit(self: Corners, w: f32, h: f32) Corners {
        var f: f32 = 1;
        f = @min(f, ratio(w, self.top_left + self.top_right));
        f = @min(f, ratio(w, self.bottom_left + self.bottom_right));
        f = @min(f, ratio(h, self.top_left + self.bottom_left));
        f = @min(f, ratio(h, self.top_right + self.bottom_right));
        return .{
            .top_left = @max(self.top_left * f, 0),
            .top_right = @max(self.top_right * f, 0),
            .bottom_right = @max(self.bottom_right * f, 0),
            .bottom_left = @max(self.bottom_left * f, 0),
        };
    }

    fn ratio(side: f32, sum: f32) f32 {
        return if (sum > side and sum > 0) side / sum else 1;
    }
};

pub const Quad = extern struct {
    bounds: Bounds,
    background: Rgba,
    border_color: Rgba,
    border_widths: Edges,
    corner_radii: Corners,
};

pub const Shadow = extern struct {
    bounds: Bounds,
    corner_radii: Corners,
    color: Rgba,
    blur: f32,
    _pad: [3]f32 = .{ 0, 0, 0 },
};

comptime {
    std.debug.assert(@sizeOf(Quad) == 80);
    std.debug.assert(@sizeOf(Shadow) == 64);
}

test "radii shrink together when they overflow a side" {
    const r = Corners.all(80).fit(100, 300);
    try std.testing.expectEqual(@as(f32, 50), r.top_left);
    try std.testing.expectEqual(@as(f32, 50), r.bottom_right);
}
