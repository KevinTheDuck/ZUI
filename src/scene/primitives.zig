//! What the GPU draws, laid out as the shaders read it.

const std = @import("std");
const Color = @import("core").Color;

pub const Bounds = extern struct {
    x: f32,
    y: f32,
    w: f32,
    h: f32,

    pub const everything: Bounds = .{ .x = -1e9, .y = -1e9, .w = 2e9, .h = 2e9 };

    /// Grown by `v` on each side, or shrunk by a negative one down to nothing.
    pub fn outset(self: Bounds, v: f32) Bounds {
        return .{ .x = self.x - v, .y = self.y - v, .w = @max(self.w + 2 * v, 0), .h = @max(self.h + 2 * v, 0) };
    }

    pub fn inset(self: Bounds, e: Edges) Bounds {
        return .{ .x = self.x + e.left, .y = self.y + e.top, .w = @max(self.w - e.left - e.right, 0), .h = @max(self.h - e.top - e.bottom, 0) };
    }

    pub fn offset(self: Bounds, dx: f32, dy: f32) Bounds {
        return .{ .x = self.x + dx, .y = self.y + dy, .w = self.w, .h = self.h };
    }

    /// The smallest bounds that contain both.
    pub fn unite(self: Bounds, o: Bounds) Bounds {
        const x = @min(self.x, o.x);
        const y = @min(self.y, o.y);
        return .{ .x = x, .y = y, .w = @max(self.x + self.w, o.x + o.w) - x, .h = @max(self.y + self.h, o.y + o.h) - y };
    }

    pub fn intersect(self: Bounds, o: Bounds) Bounds {
        const x0 = @max(self.x, o.x);
        const y0 = @max(self.y, o.y);
        const x1 = @min(self.x + self.w, o.x + o.w);
        const y1 = @min(self.y + self.h, o.y + o.h);
        return .{ .x = x0, .y = y0, .w = @max(x1 - x0, 0), .h = @max(y1 - y0, 0) };
    }

    pub fn overlaps(self: Bounds, o: Bounds) bool {
        return self.x < o.x + o.w and o.x < self.x + self.w and self.y < o.y + o.h and o.y < self.y + self.h;
    }

    pub fn isEmpty(self: Bounds) bool {
        return !(self.w > 0 and self.h > 0);
    }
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

    pub fn scaled(self: Corners, k: f32) Corners {
        return .{ .top_left = self.top_left * k, .top_right = self.top_right * k, .bottom_right = self.bottom_right * k, .bottom_left = self.bottom_left * k };
    }

    /// The padding-box radii inside a border.
    pub fn inner(self: Corners, e: Edges) Corners {
        return .{
            .top_left = @max(self.top_left - @max(e.left, e.top), 0),
            .top_right = @max(self.top_right - @max(e.top, e.right), 0),
            .bottom_right = @max(self.bottom_right - @max(e.right, e.bottom), 0),
            .bottom_left = @max(self.bottom_left - @max(e.bottom, e.left), 0),
        };
    }

    /// Spread grows or shrinks rounded corners and leaves square ones square.
    pub fn spread(self: Corners, s: f32) Corners {
        return .{
            .top_left = spreadOne(self.top_left, s),
            .top_right = spreadOne(self.top_right, s),
            .bottom_right = spreadOne(self.bottom_right, s),
            .bottom_left = spreadOne(self.bottom_left, s),
        };
    }

    fn spreadOne(r: f32, s: f32) f32 {
        return if (r > 0) @max(r + s, 0) else 0;
    }

    fn ratio(side: f32, sum: f32) f32 {
        return if (sum > side and sum > 0) side / sum else 1;
    }
};

pub const Paint = enum(u32) { solid = 0, linear = 1, radial = 2 };

pub const repeating_flag: u32 = 0x100;

pub const Stop = extern struct {
    color: Rgba,
    offset: f32,
    _pad: [3]f32 = .{ 0, 0, 0 },
};

/// How a border side is drawn: a line, dashes three times its width long, round dots, or
/// two lines a third of its width apart.
pub const BorderStyle = enum(u2) { solid, dashed, dotted, double };

pub const Quad = extern struct {
    bounds: Bounds,
    background: Rgba,
    /// Top, right, bottom, left.
    border_colors: [4]Rgba,
    border_widths: Edges,
    corner_radii: Corners,
    /// Linear: start and end points. Radial: center and radii. Relative to the padding box.
    paint_geometry: [4]f32 = .{ 0, 0, 0, 0 },
    paint: u32 = 0,
    first_stop: u32 = 0,
    stop_count: u32 = 0,
    transform: u32 = 0,
    clip: u32 = 0,
    opacity: f32 = 1,
    order: u32 = 0,
    /// Each side's border style, two bits a side from the top's lowest: see `BorderStyle`.
    border_styles: u32 = 0,
    /// Where the gradient's tile is, relative to the padding box: offset x, y and size w, h;
    /// a zero size is the padding box.
    tile: [4]f32 = .{ 0, 0, 0, 0 },
    /// The left, top, right and bottom of the middle that is not drawn, as a cover fills it or
    /// there is nothing in it; empty for none.
    hole: [4]f32 = .{ 0, 0, 0, 0 },
};

pub const Shadow = extern struct {
    bounds: Bounds,
    corner_radii: Corners,
    /// The casting box: outer shadows paint outside it, inset shadows inside it.
    box: Bounds,
    box_radii: Corners,
    color: Rgba,
    blur: f32,
    inset: u32,
    transform: u32 = 0,
    clip: u32 = 0,
    order: u32 = 0,
    /// How far past `bounds` an outer shadow shows.
    reach: f32 = 0,
    _pad: [2]u32 = .{ 0, 0 },
};

/// Atlas coverage tinted with one color.
pub const MonoSprite = extern struct {
    bounds: Bounds,
    color: Rgba,
    uv: [4]f32,
    transform: u32 = 0,
    clip: u32 = 0,
    order: u32 = 0,
    texture: u32 = 0,
};

/// A premultiplied RGBA atlas image.
pub const PolySprite = extern struct {
    bounds: Bounds,
    corner_radii: Corners,
    uv: [4]f32,
    opacity: f32 = 1,
    grayscale: u32 = 0,
    transform: u32 = 0,
    clip: u32 = 0,
    order: u32 = 0,
    texture: u32 = 0,
    _pad: [2]u32 = .{ 0, 0 },
};

/// The whole device pixels an opaque quad fills on its own. Drawn first, front to back, so the GPU
/// skips what they hide.
pub const Cover = extern struct {
    /// Left, top, right and bottom, in device pixels.
    rect: [4]f32,
    color: Rgba,
    order: u32,
    _pad: [3]u32 = .{ 0, 0, 0 },
};

/// A rounded rectangle in the space of `inverse`'s source transform, chained to `parent`.
pub const Clip = extern struct {
    inverse: [4]f32,
    inverse_t: [2]f32,
    parent: u32,
    /// Logical pixels per local unit.
    px: f32,
    bounds: Bounds,
    radii: Corners,
};

comptime {
    std.debug.assert(@sizeOf(Quad) == 208);
    std.debug.assert(@sizeOf(Shadow) == 112);
    std.debug.assert(@sizeOf(Clip) == 64);
    std.debug.assert(@sizeOf(Cover) == 48);
    std.debug.assert(@sizeOf(Stop) == 32);
    std.debug.assert(@sizeOf(MonoSprite) == 64);
    std.debug.assert(@sizeOf(PolySprite) == 80);
}

test "radii shrink together when they overflow a side" {
    const r = Corners.all(80).fit(100, 300);
    try std.testing.expectEqual(@as(f32, 50), r.top_left);
    try std.testing.expectEqual(@as(f32, 50), r.bottom_right);
}

test "bounds intersect and overlap" {
    const a: Bounds = .{ .x = 0, .y = 0, .w = 10, .h = 10 };
    const b: Bounds = .{ .x = 10, .y = 0, .w = 10, .h = 10 };
    try std.testing.expect(!a.overlaps(b));
    try std.testing.expect(a.intersect(b).isEmpty());
    try std.testing.expect(a.overlaps(b.offset(-1, 5)));
}

test "bounds that are not a size are empty, and shrink no further than nothing" {
    const nan = @import("std").math.nan(f32);
    const testing = @import("std").testing;
    try testing.expect((Bounds{ .x = 0, .y = 0, .w = nan, .h = 5 }).isEmpty());
    try testing.expectEqual(@as(f32, 0), (Bounds{ .x = 0, .y = 0, .w = 4, .h = 40 }).outset(-3).w);
}
