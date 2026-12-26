//! A box's own paint, as Chromium paints it: outer shadows, background layers bottom to top,
//! the border, then inset shadows. Edges snap to device pixels, which border widths are whole
//! numbers of (`Computed.borderWidth`).

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const style = @import("style");
const Scene = scene.Scene;
const Computed = style.Computed;

/// The rect with its edges rounded to device pixels, as Chromium's pixel-snapped rects.
pub fn snap(b: scene.Bounds, scale: f32) scene.Bounds {
    const x0 = nearest(b.x * scale) / scale;
    const y0 = nearest(b.y * scale) / scale;
    return .{ .x = x0, .y = y0, .w = nearest((b.x + b.w) * scale) / scale - x0, .h = nearest((b.y + b.h) * scale) / scale - y0 };
}

/// The device pixel edge nearest `v`, the later of two as near. At fractional scales many edges
/// lie halfway, but for float error, which must not send two that meet different ways.
pub fn nearest(v: f32) f32 {
    return @floor(v + 0.5 + 1.0 / 128.0);
}

pub fn borderWidths(c: *const Computed) scene.Edges {
    return .{ .top = c.border.top, .right = c.border.right, .bottom = c.border.bottom, .left = c.border.left };
}

/// The box's content box when it paints at `b`, in a containing block `cb_width` wide.
pub fn contentBox(c: *const Computed, b: scene.Bounds, cb_width: f32) scene.Bounds {
    const border = borderWidths(c);
    const left = c.padding.left.of(cb_width) + border.left;
    const top = c.padding.top.of(cb_width) + border.top;
    return .{
        .x = b.x + left,
        .y = b.y + top,
        .w = b.w - left - c.padding.right.of(cb_width) - border.right,
        .h = b.h - top - c.padding.bottom.of(cb_width) - border.bottom,
    };
}

/// The content box's corners: the box's own, less its border and padding.
pub fn contentRadii(c: *const Computed, b: scene.Bounds, content: scene.Bounds) scene.Corners {
    const outer = radii(c, b.w, b.h);
    const left = content.x - b.x;
    const top = content.y - b.y;
    const right = b.w - left - content.w;
    const bottom = b.h - top - content.h;
    return .{
        .top_left = @max(0, outer.top_left - @max(left, top)),
        .top_right = @max(0, outer.top_right - @max(right, top)),
        .bottom_right = @max(0, outer.bottom_right - @max(right, bottom)),
        .bottom_left = @max(0, outer.bottom_left - @max(left, bottom)),
    };
}

/// Corner radii; a percentage is of the box's smaller side.
pub fn radii(c: *const Computed, w: f32, h: f32) scene.Corners {
    const r = struct {
        fn f(l: style.Length, bw: f32, bh: f32) f32 {
            return if (l.pct == 0) l.px else @min(l.of(bw), l.of(bh));
        }
    }.f;
    return .{
        .top_left = r(c.radius[0], w, h),
        .top_right = r(c.radius[1], w, h),
        .bottom_right = r(c.radius[2], w, h),
        .bottom_left = r(c.radius[3], w, h),
    };
}

pub fn box(sc: *Scene, gpa: std.mem.Allocator, arena: std.mem.Allocator, atlas: scene.Atlas, c: *const Computed, b: scene.Bounds) error{OutOfMemory}!void {
    const border = borderWidths(c);
    const corners = radii(c, b.w, b.h);
    const shape: Scene.Box = .{ .bounds = b, .radii = corners, .border = border };
    var i = c.shadows.len;
    while (i > 0) {
        i -= 1;
        const s = c.shadows[i];
        if (!s.inset) try sc.addShadow(gpa, shape, shadow(s));
    }

    const pw = b.w - border.left - border.right;
    const ph = b.h - border.top - border.bottom;
    var pending: Scene.QuadOptions = .{ .corner_radii = corners };
    var filled = false;
    i = c.background.len;
    while (i > 0) {
        i -= 1;
        switch (c.background[i]) {
            .solid => |color| {
                if (filled) {
                    try sc.addQuad(gpa, b, pending);
                    pending = .{ .corner_radii = corners };
                }
                pending.background = color;
                filled = true;
            },
            .svg => |doc| {
                // Drawn between the layers below and above it.
                if (filled) {
                    try sc.addQuad(gpa, b, pending);
                    pending = .{ .corner_radii = corners };
                    filled = false;
                }
                const t = layerTile(c, i, pw, ph, doc.size);
                const tile: scene.Bounds = .{ .x = b.x + border.left + t[0], .y = b.y + border.top + t[1], .w = t[2], .h = t[3] };
                try sc.pushClip(gpa, b, corners);
                defer sc.popClip();
                // An image the atlas cannot take is left out, as text glyphs are.
                sc.addSvgTiles(gpa, atlas, doc, tile, b) catch |err| switch (err) {
                    error.OutOfMemory => return error.OutOfMemory,
                    else => {},
                };
            },
            else => |f| {
                const tile = layerTile(c, i, pw, ph, null);
                const g = try gradient(arena, f, tile[2], tile[3]) orelse continue;
                if (pending.gradient != null) {
                    try sc.addQuad(gpa, b, pending);
                    pending = .{ .corner_radii = corners };
                }
                pending.gradient = g;
                pending.tile = tile;
                filled = true;
            },
        }
    }
    const has_border =
        (border.top > 0 and c.border_color.top.a > 0) or
        (border.right > 0 and c.border_color.right.a > 0) or
        (border.bottom > 0 and c.border_color.bottom.a > 0) or
        (border.left > 0 and c.border_color.left.a > 0);
    if (has_border) {
        pending.border_colors = .{ c.border_color.top, c.border_color.right, c.border_color.bottom, c.border_color.left };
        pending.border_widths = border;
        const bs = c.border_style;
        pending.border_styles = .{ @fromBackingInt(@intCast(@backingInt(bs.top))), @fromBackingInt(@intCast(@backingInt(bs.right))), @fromBackingInt(@intCast(@backingInt(bs.bottom))), @fromBackingInt(@intCast(@backingInt(bs.left))) };
    }
    if (filled or has_border) try sc.addQuad(gpa, b, pending);

    i = c.shadows.len;
    while (i > 0) {
        i -= 1;
        const s = c.shadows[i];
        if (s.inset) try sc.addShadow(gpa, shape, shadow(s));
    }
}

/// Layer `i`'s tile in a `pw` × `ph` padding box: `.{ x, y, w, h }`. An `auto` size is the
/// image's own, or the box for a gradient; with one side given, an image keeps its aspect.
/// A position percentage places the tile's own point at the box's, as CSS does.
fn layerTile(c: *const Computed, i: usize, pw: f32, ph: f32, intrinsic: ?[2]f32) [4]f32 {
    var w = if (intrinsic) |s| s[0] else pw;
    var h = if (intrinsic) |s| s[1] else ph;
    if (c.background_size.len > 0) {
        const s = c.background_size[i % c.background_size.len];
        if (!s[0].auto) w = s[0].of(pw);
        if (!s[1].auto) h = s[1].of(ph);
        if (intrinsic) |n| if (n[0] > 0 and n[1] > 0) {
            if (s[0].auto and !s[1].auto) w = h * n[0] / n[1];
            if (s[1].auto and !s[0].auto) h = w * n[1] / n[0];
        };
    }
    var x: f32 = 0;
    var y: f32 = 0;
    if (c.background_position.len > 0) {
        const p = c.background_position[i % c.background_position.len];
        x = p[0].px + p[0].pct / 100 * (pw - w);
        y = p[1].px + p[1].pct / 100 * (ph - h);
    }
    return .{ x, y, w, h };
}

/// The outline: a ring `offset` outside the border box whose corners follow the box's radii.
pub fn outline(sc: *Scene, gpa: std.mem.Allocator, c: *const Computed, b: scene.Bounds, scale: f32) error{OutOfMemory}!void {
    const outline_color = c.outline_color orelse c.color;
    if (c.outline_width <= 0 or outline_color.a <= 0) return;
    const w = @max(1, @floor(c.outline_width * scale)) / scale;
    const grow = c.outline_offset + w;
    const r = radii(c, b.w, b.h).fit(b.w, b.h);
    const outer = struct {
        fn f(v: f32, g: f32) f32 {
            return if (v > 0) @max(0, v + g) else 0;
        }
    }.f;
    try sc.addQuad(gpa, .{ .x = b.x - grow, .y = b.y - grow, .w = b.w + 2 * grow, .h = b.h + 2 * grow }, .{
        .border_color = outline_color,
        .border_widths = .{ .top = w, .right = w, .bottom = w, .left = w },
        .corner_radii = .{
            .top_left = outer(r.top_left, grow),
            .top_right = outer(r.top_right, grow),
            .bottom_right = outer(r.bottom_right, grow),
            .bottom_left = outer(r.bottom_left, grow),
        },
    });
}

fn shadow(s: Computed.Shadow) Scene.ShadowOptions {
    return .{ .color = s.color, .offset_x = s.x, .offset_y = s.y, .blur = s.blur, .spread = s.spread, .inset = s.inset };
}

/// A gradient layer in a `w` × `h` padding box.
fn gradient(arena: std.mem.Allocator, f: Computed.Fill, w: f32, h: f32) error{OutOfMemory}!?Scene.Gradient {
    switch (f) {
        .solid, .svg => return null,
        .linear => |g| {
            const a = std.math.degreesToRadians(g.deg);
            const length = @abs(w * @sin(a)) + @abs(h * @cos(a));
            var out = Scene.Gradient.linear(g.deg, w, h, try stops(arena, g.stops, length));
            out.repeating = g.repeating;
            return out;
        },
        .radial => |g| {
            const cx = g.at[0].of(w);
            const cy = g.at[1].of(h);
            const dx = @max(cx, w - cx);
            const dy = @max(cy, h - cy);
            var r: [2]f32 = if (g.size) |sz| .{ sz[0].of(w), sz[1].of(h) } else if (g.circle)
                @splat(@sqrt(dx * dx + dy * dy))
            else
                .{ dx * std.math.sqrt2, dy * std.math.sqrt2 };
            if (g.circle and g.size != null) r[1] = r[0];
            return .{
                .paint = .radial,
                .geometry = .{ cx, cy, r[0], r[1] },
                .stops = try stops(arena, g.stops, r[0]),
                .repeating = g.repeating,
            };
        },
    }
}

/// CSS color stop fixup: a missing first or last position is 0% or 100%, positions never go
/// back, and missing ones between are spaced evenly.
fn stops(arena: std.mem.Allocator, in: []const Computed.ColorStop, length: f32) error{OutOfMemory}![]const Scene.ColorStop {
    const out = try arena.alloc(Scene.ColorStop, in.len);
    const pos = try arena.alloc(?f32, in.len);
    for (in, out, pos) |s, *o, *p| {
        o.color = s.color;
        p.* = if (s.at) |at| (if (length > 0) at.of(length) / length else 0) else null;
    }
    if (in.len == 0) return out;
    if (pos[0] == null) pos[0] = 0;
    if (pos[in.len - 1] == null) pos[in.len - 1] = 1;
    var high: f32 = pos[0].?;
    for (pos) |*p| if (p.*) |v| {
        high = @max(high, v);
        p.* = high;
    };
    var i: usize = 0;
    while (i < in.len) : (i += 1) {
        if (pos[i] != null) continue;
        var j = i;
        while (pos[j] == null) j += 1;
        const from = pos[i - 1].?;
        const n: f32 = @floatFromInt(j - i + 1);
        for (i..j) |k| pos[k] = from + (pos[j].? - from) * @as(f32, @floatFromInt(k - i + 1)) / n;
    }
    for (out, pos) |*o, p| o.offset = p.?;
    return out;
}

test "stop positions are fixed up as CSS does" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const white = core.Color.white;
    const got = try stops(arena.allocator(), &.{
        .{ .color = white, .at = null },
        .{ .color = white, .at = null },
        .{ .color = white, .at = .{ .pct = 60 } },
        .{ .color = white, .at = .{ .px = 10 } },
        .{ .color = white, .at = null },
    }, 100);
    const want = [_]f32{ 0, 0.3, 0.6, 0.6, 1 };
    for (got, want) |g, w| try std.testing.expectApproxEqAbs(w, g.offset, 1e-6);
}

test "edges halfway between pixels round one way" {
    try std.testing.expectEqual(@as(f32, 157), nearest(156.5));
    try std.testing.expectEqual(@as(f32, 157), nearest(156.49998));
    try std.testing.expectEqual(@as(f32, 156), nearest(156.48));
    try std.testing.expectEqual(@as(f32, -156), nearest(-156.5));
}

test "snapping rounds edges" {
    const b = snap(.{ .x = 10.4, .y = 3.5, .w = 20.3, .h = 7.2 }, 1);
    try std.testing.expectEqual(scene.Bounds{ .x = 10, .y = 4, .w = 21, .h = 7 }, b);
}

/// The corners of an `inset()` clip path that comes to `r`.
pub fn insetRadii(i: @FieldType(Computed.ClipPath, "inset"), r: scene.Bounds) scene.Corners {
    var k: [4]f32 = undefined;
    for (i.radius, &k) |l, *o| o.* = if (l.pct == 0) l.px else @min(l.of(r.w), l.of(r.h));
    const rad: scene.Corners = .{ .top_left = k[0], .top_right = k[1], .bottom_right = k[2], .bottom_left = k[3] };
    return rad.fit(r.w, r.h);
}

/// Pushes the clip a `clip-path` shape makes of the border box `b`; returns the shape's bounds.
pub fn pushClipPath(sc: *Scene, gpa: std.mem.Allocator, arena: std.mem.Allocator, cp: Computed.ClipPath, b: scene.Bounds) error{OutOfMemory}!scene.Bounds {
    switch (cp) {
        .none => return b,
        .inset => |i| {
            const top = i.edges[0].of(b.h);
            const left = i.edges[3].of(b.w);
            const r: scene.Bounds = .{ .x = b.x + left, .y = b.y + top, .w = @max(0, b.w - left - i.edges[1].of(b.w)), .h = @max(0, b.h - top - i.edges[2].of(b.h)) };
            try sc.pushClip(gpa, r, insetRadii(i, r));
            return r;
        },
        .circle => |ci| {
            const x = b.x + ci.at[0].of(b.w);
            const y = b.y + ci.at[1].of(b.h);
            const radius = if (ci.r) |l| l.of(@sqrt(b.w * b.w + b.h * b.h) / std.math.sqrt2) else @min(@min(x - b.x, b.x + b.w - x), @min(y - b.y, b.y + b.h - y));
            const rr = @max(0, radius);
            const r: scene.Bounds = .{ .x = x - rr, .y = y - rr, .w = 2 * rr, .h = 2 * rr };
            try sc.pushClip(gpa, r, .all(rr));
            return r;
        },
        .ellipse => |e| {
            const x = b.x + e.at[0].of(b.w);
            const y = b.y + e.at[1].of(b.h);
            const rx = @max(0, if (e.r[0]) |l| l.of(b.w) else @min(x - b.x, b.x + b.w - x));
            const ry = @max(0, if (e.r[1]) |l| l.of(b.h) else @min(y - b.y, b.y + b.h - y));
            try sc.pushClipEllipse(gpa, .{ x, y }, .{ rx, ry });
            return .{ .x = x - rx, .y = y - ry, .w = 2 * rx, .h = 2 * ry };
        },
        .polygon => |pts| {
            const out = try arena.alloc([2]f32, pts.len);
            var lo: [2]f32 = @splat(std.math.inf(f32));
            var hi: [2]f32 = @splat(-std.math.inf(f32));
            for (pts, out) |q, *o| {
                o.* = .{ b.x + q[0].of(b.w), b.y + q[1].of(b.h) };
                lo = .{ @min(lo[0], o[0]), @min(lo[1], o[1]) };
                hi = .{ @max(hi[0], o[0]), @max(hi[1], o[1]) };
            }
            try sc.pushClipPolygon(gpa, out);
            if (pts.len < 3) return .{ .x = b.x, .y = b.y, .w = 0, .h = 0 };
            return .{ .x = lo[0], .y = lo[1], .w = hi[0] - lo[0], .h = hi[1] - lo[1] };
        },
    }
}
