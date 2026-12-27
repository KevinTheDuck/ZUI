//! Paths filled and stroked: drawn from masks rasterized into the atlas.

const std = @import("std");
const Color = @import("core").Color;
const p = @import("primitives.zig");
const Transform = @import("Transform.zig").Transform;
const Atlas = @import("Atlas.zig");
const Path = @import("Path.zig");
const stroke = @import("stroke.zig");
const raster = @import("raster.zig");
const Scene = @import("Scene.zig");

const Gradient = Scene.Gradient;
const Ink = Scene.Ink;
const MaskOp = Scene.MaskOp;

pub const PathFill = struct {
    ink: Ink,
    rule: Path.FillRule = .nonzero,
};

pub const PathStroke = struct {
    ink: Ink,
    style: stroke.Style = .{},
};

/// `Upload` when the GPU does not take a mask; one the atlas has no room for is left out.
pub const MaskError = error{ OutOfMemory, Upload };

/// Fills `path`, in local coordinates.
pub fn fillPath(self: *Scene, gpa: std.mem.Allocator, atlas: Atlas, path: *const Path, opts: PathFill) MaskError!void {
    try addPath(self, gpa, atlas, path, .{ .fill = opts.rule }, opts.ink);
}

/// Strokes `path`, in local coordinates; the width scales with the transform.
pub fn strokePath(self: *Scene, gpa: std.mem.Allocator, atlas: Atlas, path: *const Path, opts: PathStroke) MaskError!void {
    try addPath(self, gpa, atlas, path, .{ .stroke = opts.style }, opts.ink);
}

pub const PathStyle = union(enum) {
    fill: Path.FillRule,
    stroke: stroke.Style,
};

/// Device pixels a path is drawn in pieces of when it is larger, so that it always fits the
/// atlas and only what shows is made.
pub const path_piece = 256;

// Paths rasterize to coverage masks in device pixels, cached in the atlas by shape, style, ink,
// transform and position within a sixteenth of a pixel, and draw as sprites.
fn addPath(self: *Scene, gpa: std.mem.Allocator, atlas: Atlas, path: *const Path, style: PathStyle, ink: Ink) MaskError!void {
    try self.ensureRoots(gpa);
    if (path.points.items.len == 0 or self.opacity <= 0) return;
    const s = self.scale;
    const t = Transform.scale(s, s).mul(self.transforms.items[self.currentTransform()]);
    if (!t.isInvertible()) return;
    const ix = @floor(t.tx);
    const iy = @floor(t.ty);
    var m = t;
    m.tx = @round((t.tx - ix) * 16) / 16;
    m.ty = @round((t.ty - iy) * 16) / 16;

    // What of it shows, from the box around its points, in device pixels from (ix, iy).
    var lo: [2]f32 = @splat(std.math.inf(f32));
    var hi: [2]f32 = @splat(-std.math.inf(f32));
    for (path.points.items) |q| {
        lo = .{ @min(lo[0], q[0]), @min(lo[1], q[1]) };
        hi = .{ @max(hi[0], q[0]), @max(hi[1], q[1]) };
    }
    const reach: f32 = switch (style) {
        .fill => 0,
        .stroke => |st| st.width / 2 * @max(if (st.join == .miter) st.miter_limit else 1, std.math.sqrt2),
    };
    const box = m.mapBounds((p.Bounds{ .x = lo[0], .y = lo[1], .w = hi[0] - lo[0], .h = hi[1] - lo[1] }).outset(reach)).outset(1);
    if (!(std.math.isFinite(box.x) and std.math.isFinite(box.y) and std.math.isFinite(box.w) and std.math.isFinite(box.h))) return;
    const area = self.visibleArea();
    const shows = box.intersect(.{ .x = area.x * s - ix, .y = area.y * s - iy, .w = area.w * s, .h = area.h * s });
    if (shows.isEmpty()) return;

    const ops = [_]MaskOp{.{ .path = path, .style = style }};
    const key = maskKey(&ops, m);
    if (box.w <= 2 * path_piece and box.h <= 2 * path_piece) return addPiece(self, gpa, atlas, &ops, m, .{ ix, iy }, key, null, ink);
    var y = @floor(shows.y / path_piece) * path_piece;
    while (y < shows.y + shows.h) : (y += path_piece) {
        var x = @floor(shows.x / path_piece) * path_piece;
        while (x < shows.x + shows.w) : (x += path_piece)
            try addPiece(self, gpa, atlas, &ops, m, .{ ix, iy }, key, .{ x, y, x + path_piece, y + path_piece }, ink);
    }
}

fn addPiece(self: *Scene, gpa: std.mem.Allocator, atlas: Atlas, ops: []const MaskOp, m: Transform, at: [2]f32, path_key: u64, window: ?[4]f32, ink: Ink) MaskError!void {
    var h = std.hash.Wyhash.init(path_key);
    if (window) |w| h.update(std.mem.asBytes(&w));
    if (ink == .gradient) hashGradient(&h, ink.gradient);
    const key: Atlas.Key = .{ .kind = if (ink == .color) .mono else .poly, .id = h.final() };
    const tile = atlas.get(key) orelse blk: {
        const mask = try maskOf(gpa, ops, m, window) orelse return;
        defer gpa.free(mask.pixels);
        // Nothing in this piece: remembered as one clear pixel.
        const empty = window != null and std.mem.allEqual(u8, mask.pixels, 0);
        const size: [2]u32 = if (empty) .{ 1, 1 } else mask.size;
        const coverage = mask.pixels[0 .. @as(usize, size[0]) * size[1]];
        const colored: ?[]u8 = if (ink == .gradient) try gradientPixels(gpa, ink.gradient, m, mask.origin, size, coverage) else null;
        defer if (colored) |c| gpa.free(c);
        break :blk atlas.insert(key, .{ .width = size[0], .height = size[1], .pixels = colored orelse coverage, .origin = mask.origin }) catch |err| switch (err) {
            error.AtlasFull => return,
            else => |e| return e,
        };
    };
    switch (ink) {
        .color => |c| try self.addMask(gpa, at, tile, c),
        .gradient => try self.addColorMask(gpa, at, tile, 1),
    }
}

fn hashGradient(h: *std.hash.Wyhash, g: Gradient) void {
    h.update(&.{ @intCast(@backingInt(g.paint)), @intFromBool(g.repeating) });
    h.update(std.mem.asBytes(&g.geometry));
    for (g.stops) |st| h.update(std.mem.asBytes(&[_]f32{ st.color.r, st.color.g, st.color.b, st.color.a, st.offset }));
}

/// `coverage` colored by `g`, as premultiplied RGBA: what `quad.hlsl` does for boxes.
fn gradientPixels(gpa: std.mem.Allocator, g: Gradient, m: Transform, origin: [2]i32, size: [2]u32, coverage: []const u8) error{OutOfMemory}![]u8 {
    const out = try gpa.alloc(u8, coverage.len * 4);
    const inverse = m.invert() orelse Transform.identity;
    const a = g.geometry;
    for (0..size[1]) |y| for (0..size[0]) |x| {
        const i = y * size[0] + x;
        const px = out[i * 4 ..][0..4];
        if (coverage[i] == 0) {
            px.* = @splat(0);
            continue;
        }
        const q = inverse.apply(@as(f32, @floatFromInt(origin[0])) + @as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(origin[1])) + @as(f32, @floatFromInt(y)) + 0.5);
        const t: f32 = switch (g.paint) {
            .solid => 0,
            .linear => blk: {
                const d: [2]f32 = .{ a[2] - a[0], a[3] - a[1] };
                const along = d[0] * d[0] + d[1] * d[1];
                break :blk if (along > 0) ((q[0] - a[0]) * d[0] + (q[1] - a[1]) * d[1]) / along else 1;
            },
            .radial => blk: {
                const dx = (q[0] - a[0]) / @max(a[2], 1e-6);
                const dy = (q[1] - a[1]) / @max(a[3], 1e-6);
                break :blk @sqrt(dx * dx + dy * dy);
            },
        };
        const c = colorAt(g, t);
        const k = @as(f32, @floatFromInt(coverage[i]));
        for (px, c) |*to, v| to.* = @intFromFloat(@round(std.math.clamp(v, 0, 1) * k));
    };
    return out;
}

/// The premultiplied color of `g` at `t` of its line.
fn colorAt(g: Gradient, t_in: f32) [4]f32 {
    if (g.stops.len == 0) return @splat(0);
    var t = t_in;
    const first = g.stops[0].offset;
    const span = g.stops[g.stops.len - 1].offset - first;
    if (g.repeating and span > 0) t = first + @mod(t - first, span);
    var prev = g.stops[0];
    if (t <= prev.offset) return premultiplied(prev.color);
    for (g.stops[1..]) |st| {
        if (t < st.offset) {
            const f = (t - prev.offset) / (st.offset - prev.offset);
            const from: @Vector(4, f32) = premultiplied(prev.color);
            const to: @Vector(4, f32) = premultiplied(st.color);
            return from + (to - from) * @as(@Vector(4, f32), @splat(f));
        }
        prev = st;
    }
    return premultiplied(prev.color);
}

fn premultiplied(c: Color) [4]f32 {
    return .{ c.r * c.a, c.g * c.a, c.b * c.a, c.a };
}

fn maskKey(ops: []const MaskOp, m: Transform) u64 {
    var h = std.hash.Wyhash.init(0x9a7e);
    h.update(std.mem.asBytes(&[_]f32{ m.a, m.b, m.c, m.d, m.tx, m.ty }));
    for (ops) |op| {
        h.update(std.mem.asBytes(&op.path.hash()));
        h.update(&.{@intFromBool(op.cut)});
        switch (op.style) {
            .fill => |rule| h.update(&.{ 0, @backingInt(rule) }),
            .stroke => |st| {
                h.update(&.{ 1, @backingInt(st.cap), @backingInt(st.join) });
                h.update(std.mem.asBytes(&[_]f32{ st.width, st.miter_limit, st.dash_offset }));
                h.update(std.mem.sliceAsBytes(st.dash));
            },
        }
    }
    return h.final();
}

/// Paths bigger than this in device pixels are not drawn.
const max_path_size = 4096;

/// The device-pixel outline of one op.
fn outlineOf(gpa: std.mem.Allocator, op: MaskOp, m: Transform, tolerance: f32, lines: *Path.Polylines) error{OutOfMemory}!Path.FillRule {
    switch (op.style) {
        .fill => |rule| {
            try op.path.flatten(gpa, m, tolerance, lines);
            return rule;
        },
        .stroke => |st| {
            // Stroke in local units, so widths follow the transform, then map to device pixels.
            const k = @max(@sqrt(m.a * m.a + m.b * m.b + m.c * m.c + m.d * m.d), 1e-3);
            var center: Path.Polylines = .{};
            defer center.deinit(gpa);
            try op.path.flatten(gpa, .identity, tolerance / k, &center);
            const first = lines.points.items.len;
            try stroke.stroke(gpa, &center, st, tolerance / k, lines);
            for (lines.points.items[first..]) |*q| q.* = m.apply(q[0], q[1]);
            return .nonzero;
        },
    }
}

/// Coverage of the ops together: drawn layers add up as overlapping shapes do, cut layers
/// take away. The tile covers the drawn layers.
pub fn rasterizeMask(gpa: std.mem.Allocator, atlas: Atlas, key: Atlas.Key, ops: []const MaskOp, m: Transform) MaskError!?Atlas.Tile {
    return rasterizeMaskIn(gpa, atlas, key, ops, m, null);
}

/// The mask of `ops` at `m`, only within `window` (left, top, right, bottom) when given.
pub fn rasterizeMaskIn(gpa: std.mem.Allocator, atlas: Atlas, key: Atlas.Key, ops: []const MaskOp, m: Transform, window: ?[4]f32) MaskError!?Atlas.Tile {
    const mask = try maskOf(gpa, ops, m, window) orelse return null;
    defer gpa.free(mask.pixels);
    return atlas.insert(key, .{ .width = mask.size[0], .height = mask.size[1], .pixels = mask.pixels, .origin = mask.origin }) catch |err| switch (err) {
        error.AtlasFull => null,
        else => |e| e,
    };
}

const Mask = struct { pixels: []u8, size: [2]u32, origin: [2]i32 };

/// The coverage `rasterizeMaskIn` stores, for the caller to free; null when it covers nothing.
fn maskOf(gpa: std.mem.Allocator, ops: []const MaskOp, m: Transform, window: ?[4]f32) error{OutOfMemory}!?Mask {
    const tolerance = 0.25;
    const outlines = try gpa.alloc(Path.Polylines, ops.len);
    defer gpa.free(outlines);
    const rules = try gpa.alloc(Path.FillRule, ops.len);
    defer gpa.free(rules);
    for (outlines) |*o| o.* = .{};
    defer for (outlines) |*o| o.deinit(gpa);
    var bounds: ?[4]f32 = null;
    for (ops, outlines, rules) |op, *o, *r| {
        r.* = try outlineOf(gpa, op, m, tolerance, o);
        if (op.cut) continue;
        const b = o.bounds() orelse continue;
        bounds = if (bounds) |a| .{ @min(a[0], b[0]), @min(a[1], b[1]), @max(a[2], b[2]), @max(a[3], b[3]) } else b;
    }
    var b = bounds orelse return null;
    if (window) |win| b = .{ @max(b[0], win[0]), @max(b[1], win[1]), @min(b[2], win[2]), @min(b[3], win[3]) };
    const x0 = @floor(b[0]);
    const y0 = @floor(b[1]);
    const fw = @ceil(b[2]) - x0;
    const fh = @ceil(b[3]) - y0;
    if (!(fw >= 1 and fh >= 1 and fw <= max_path_size and fh <= max_path_size)) return null;
    // Where it starts is kept in whole pixels.
    if (!(@abs(x0) < 1 << 31 and @abs(y0) < 1 << 31)) return null;
    const w: u32 = @intFromFloat(fw);
    const h: u32 = @intFromFloat(fh);
    const mask = try gpa.alloc(u8, w * h);
    errdefer gpa.free(mask);
    @memset(mask, 0);
    for (ops, outlines, rules) |op, *o, r| {
        if (o.points.items.len == 0) continue;
        const more = try raster.coverage(gpa, o, r, .{ x0, y0 }, w, h);
        defer gpa.free(more);
        for (mask, more) |*d, c| {
            const a: u32 = d.*;
            d.* = if (op.cut) @intCast(a * (255 - @as(u32, c)) / 255) else @intCast(a + c - a * c / 255);
        }
    }
    return .{ .pixels = mask, .size = .{ w, h }, .origin = .{ @intFromFloat(x0), @intFromFloat(y0) } };
}

const clipping = @import("clipping.zig");
const crosses = clipping.crosses;
const ColorStop = Scene.ColorStop;
const KeepingAtlas = Scene.KeepingAtlas;

test "a star crosses itself, a triangle does not" {
    try std.testing.expect(crosses(&.{ .{ 5, 0 }, .{ 8, 10 }, .{ 0, 4 }, .{ 10, 4 }, .{ 2, 10 } }));
    try std.testing.expect(!crosses(&.{ .{ 5, 0 }, .{ 10, 10 }, .{ 0, 10 } }));
}

test "a large path is drawn in pieces, those that show, and again from the atlas" {
    const gpa = std.testing.allocator;
    var kept: KeepingAtlas = .{};
    defer kept.deinit();
    var sc: Scene = .{};
    defer sc.deinit(gpa);
    var path: Path = .{};
    defer path.deinit(gpa);
    try path.rect(gpa, .{ .x = 0, .y = 0, .w = 10000, .h = 700 });
    sc.clear();
    try sc.pushClip(gpa, .{ .x = 0, .y = 0, .w = 1000, .h = 1000 }, .{});
    try sc.fillPath(gpa, kept.atlas(), &path, .{ .ink = .{ .color = .white } });
    sc.popClip();
    // 1000 by 700 of it shows: four pieces by three, whole to the pixel.
    try std.testing.expectEqual(@as(usize, 12), sc.mono_sprites.items.len);
    try std.testing.expect(kept.largest <= path_piece);
    var area: f32 = 0;
    for (sc.mono_sprites.items) |m| area += m.bounds.w * m.bounds.h;
    try std.testing.expectEqual(@as(f32, 4 * 256 * 700), area);
    const made = kept.pixels.items.len;
    try sc.fillPath(gpa, kept.atlas(), &path, .{ .ink = .{ .color = .black } });
    try std.testing.expect(kept.pixels.items.len > made);
    const all = kept.pixels.items.len;
    try sc.fillPath(gpa, kept.atlas(), &path, .{ .ink = .{ .color = .white } });
    try std.testing.expectEqual(all, kept.pixels.items.len);
}

test "a path filled with a gradient has its colors where it puts them" {
    const gpa = std.testing.allocator;
    var kept: KeepingAtlas = .{};
    defer kept.deinit();
    var sc: Scene = .{};
    defer sc.deinit(gpa);
    var path: Path = .{};
    defer path.deinit(gpa);
    try path.rect(gpa, .{ .x = 0, .y = 0, .w = 100, .h = 1 });
    const stops = [_]ColorStop{ .{ .color = .hex("#ff0000"), .offset = 0 }, .{ .color = .hex("#0000ff00"), .offset = 1 } };
    try sc.fillPath(gpa, kept.atlas(), &path, .{ .ink = .{ .gradient = .{ .paint = .linear, .geometry = .{ 0, 0, 100, 0 }, .stops = &stops } } });
    try std.testing.expectEqual(@as(usize, 1), sc.poly_sprites.items.len);
    const px = kept.pixels.items[0];
    try std.testing.expectEqual(@as(usize, 400), px.len);
    // Premultiplied: red fading out, no blue from the clear end.
    try std.testing.expectApproxEqAbs(@as(f32, 254), @as(f32, @floatFromInt(px[0])), 1);
    try std.testing.expectApproxEqAbs(@as(f32, 126), @as(f32, @floatFromInt(px[50 * 4])), 2);
    try std.testing.expectApproxEqAbs(@as(f32, 126), @as(f32, @floatFromInt(px[50 * 4 + 3])), 2);
    try std.testing.expectEqual(@as(u8, 0), px[50 * 4 + 2]);
}
