//! What clips the primitives: rectangles with corners, ellipses and polygons, one in another.

const std = @import("std");
const p = @import("primitives.zig");
const Transform = @import("Transform.zig").Transform;
const Scene = @import("Scene.zig");

const pixel_slack = Scene.pixel_slack;
const reserve = Scene.reserve;

/// The clip that what covers `local` needs: none when the current one leaves all of it whole.
pub fn clipFor(self: *const Scene, local: p.Bounds) u32 {
    const clip = self.currentClip();
    if (clip == 0) return 0;
    const t = self.transforms.items[self.currentTransform()];
    // A turned or stretched edge may shade the pixel after it.
    const even = t.b == 0 and t.c == 0 and @abs(t.a) == @abs(t.d);
    return clipAround(self, clip, t.mapBounds(if (even) local else local.outset(2 / @max(self.scale * t.scaleFactor(), 1e-6))));
}

pub fn clipAround(self: *const Scene, clip: u32, b: p.Bounds) u32 {
    if (clip == 0) return 0;
    const solid = self.clip_solids.items[clip];
    const s = self.scale;
    const inside = @floor(b.x * s + pixel_slack) >= solid.x and @floor(b.y * s + pixel_slack) >= solid.y and
        @ceil((b.x + b.w) * s - pixel_slack) <= solid.x + solid.w and @ceil((b.y + b.h) * s - pixel_slack) <= solid.y + solid.h;
    return if (inside) 0 else clip;
}

/// Clips everything added until the matching `popClip` to a rounded rectangle, as
/// `overflow: hidden`, intersected with the current clip.
pub fn pushClip(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds, radii: p.Corners) error{OutOfMemory}!void {
    try self.ensureRoots(gpa);
    const t = self.transforms.items[self.currentTransform()];
    const parent = self.currentClip();
    var rect = t.mapBounds(bounds).intersect(self.clip_rects.items[parent]);
    const inv = t.invert() orelse blk: {
        rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
        break :blk Transform.identity;
    };
    try reserve(gpa, 1, .{ &self.clips, &self.clip_rects, &self.clip_solids, &self.clip_stack });
    const fit = radii.fit(bounds.w, bounds.h);
    self.clips.appendAssumeCapacity(.{
        .inverse = .{ inv.a, inv.b, inv.c, inv.d },
        .inverse_t = .{ inv.tx, inv.ty },
        .parent = parent,
        .px = t.scaleFactor(),
        .bounds = bounds,
        .radii = fit,
    });
    self.clip_rects.appendAssumeCapacity(rect);
    self.clip_solids.appendAssumeCapacity(self.solidPixels(t, bounds, fit).intersect(self.clip_solids.items[parent]));
    self.clip_stack.appendAssumeCapacity(@intCast(self.clips.items.len - 1));
}

/// Clips what follows to an ellipse centered at `center` with radii `r`, until `popClip`.
pub fn pushClipEllipse(self: *Scene, gpa: std.mem.Allocator, center: [2]f32, r: [2]f32) error{OutOfMemory}!void {
    try self.ensureRoots(gpa);
    const t = self.transforms.items[self.currentTransform()];
    const parent = self.currentClip();
    const rx = @max(r[0], 0);
    const ry = @max(r[1], 0);
    const box: p.Bounds = .{ .x = center[0] - rx, .y = center[1] - ry, .w = 2 * rx, .h = 2 * ry };
    var rect = t.mapBounds(box).intersect(self.clip_rects.items[parent]);
    // One with no area shows nothing, however it is turned.
    if (box.isEmpty()) rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    // A circle of radius rx in a space stretched to make the ellipse one.
    const stretch = if (ry > 0) rx / ry else 1;
    const inv = if (t.invert()) |i|
        Transform.scale(1, stretch).mul(.translate(-center[0], -center[1])).mul(i)
    else blk: {
        rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
        break :blk Transform.identity;
    };
    try reserve(gpa, 1, .{ &self.clips, &self.clip_rects, &self.clip_solids, &self.clip_stack });
    self.clip_solids.appendAssumeCapacity(.{ .x = 0, .y = 0, .w = 0, .h = 0 });
    self.clips.appendAssumeCapacity(.{
        .inverse = .{ inv.a, inv.b, inv.c, inv.d },
        .inverse_t = .{ inv.tx, inv.ty },
        .parent = parent,
        .px = t.scaleFactor() / @sqrt(@max(stretch, 1e-3)),
        .bounds = .{ .x = -rx, .y = -rx, .w = 2 * rx, .h = 2 * rx },
        .radii = .all(rx),
    });
    self.clip_rects.appendAssumeCapacity(rect);
    self.clip_stack.appendAssumeCapacity(@intCast(self.clips.items.len - 1));
}

/// Clips what follows to the polygon through `points`, until `popClip`. Its points follow
/// its entry in `clips`, eight to an entry, which nothing else takes for a clip.
pub fn pushClipPolygon(self: *Scene, gpa: std.mem.Allocator, points: []const [2]f32) error{OutOfMemory}!void {
    try self.ensureRoots(gpa);
    const t = self.transforms.items[self.currentTransform()];
    const parent = self.currentClip();
    var lo: [2]f32 = .{ std.math.inf(f32), std.math.inf(f32) };
    var hi: [2]f32 = .{ -std.math.inf(f32), -std.math.inf(f32) };
    for (points) |q| for (0..2) |k| {
        lo[k] = @min(lo[k], q[k]);
        hi[k] = @max(hi[k], q[k]);
    };
    const box: p.Bounds = if (points.len < 3) .{ .x = 0, .y = 0, .w = 0, .h = 0 } else .{ .x = lo[0], .y = lo[1], .w = hi[0] - lo[0], .h = hi[1] - lo[1] };
    var rect = t.mapBounds(box).intersect(self.clip_rects.items[parent]);
    const inv = t.invert() orelse blk: {
        rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
        break :blk Transform.identity;
    };
    const n = if (points.len < 3) 0 else points.len;
    const entries = 1 + (n + 7) / 8;
    try reserve(gpa, entries, .{ &self.clips, &self.clip_rects, &self.clip_solids });
    try self.clip_stack.ensureUnusedCapacity(gpa, 1);
    self.clip_solids.appendNTimesAssumeCapacity(.{ .x = 0, .y = 0, .w = 0, .h = 0 }, entries);
    // A negative first radius marks a polygon; the second is its point count, and the third
    // whether it may cross itself.
    self.clips.appendAssumeCapacity(.{
        .inverse = .{ inv.a, inv.b, inv.c, inv.d },
        .inverse_t = .{ inv.tx, inv.ty },
        .parent = parent,
        .px = t.scaleFactor(),
        .bounds = box,
        .radii = .{ .top_left = -1, .top_right = @floatFromInt(n), .bottom_right = if (crosses(points)) 1 else 0, .bottom_left = 0 },
    });
    self.clip_rects.appendAssumeCapacity(rect);
    const head: u32 = @intCast(self.clips.items.len - 1);
    var i: usize = 0;
    while (i < n) : (i += 8) {
        var data: [16]f32 = @splat(0);
        for (points[i..@min(n, i + 8)], 0..) |q, k| data[2 * k ..][0..2].* = q;
        self.clips.appendAssumeCapacity(std.mem.bytesToValue(p.Clip, std.mem.asBytes(&data)));
        self.clip_rects.appendAssumeCapacity(rect);
    }
    self.clip_stack.appendAssumeCapacity(head);
}

/// Whether a polygon's sides may cross or touch each other; one of many points is not checked.
pub fn crosses(pts: []const [2]f32) bool {
    if (pts.len > 32) return true;
    const turn = struct {
        fn f(a: [2]f32, b: [2]f32, c: [2]f32) f32 {
            return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]);
        }
    }.f;
    for (0..pts.len) |i| for (@min(i + 2, pts.len)..pts.len) |j| {
        if (i == 0 and j == pts.len - 1) continue;
        const a = pts[i];
        const b = pts[i + 1];
        const c = pts[j];
        const d = pts[(j + 1) % pts.len];
        if (turn(a, b, c) * turn(a, b, d) <= 0 and turn(c, d, a) * turn(c, d, b) <= 0) return true;
    };
    return false;
}

pub fn popClip(self: *Scene) void {
    _ = self.clip_stack.pop();
}

test "what a clip leaves whole is drawn without it" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{ .scale = 1.25 };
    defer scene.deinit(gpa);
    try scene.pushClip(gpa, .{ .x = 0, .y = 0, .w = 80, .h = 80 }, .{});
    try scene.addQuad(gpa, .{ .x = 0, .y = 0, .w = 80, .h = 40 }, .{});
    try scene.addQuad(gpa, .{ .x = 0, .y = 60, .w = 80, .h = 40 }, .{});
    // On the arc's side of a rounded clip inside it, then clear of it.
    try scene.pushClip(gpa, .{ .x = 0, .y = 0, .w = 80, .h = 80 }, .all(16));
    try scene.addQuad(gpa, .{ .x = 0, .y = 0, .w = 40, .h = 40 }, .{});
    try scene.addQuad(gpa, .{ .x = 8, .y = 8, .w = 40, .h = 40 }, .{});
    for ([_]u32{ 0, 1, 2, 0 }, scene.quads.items) |want, q| try std.testing.expectEqual(want, q.clip);
}

test "clipped-away primitives are dropped" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{};
    defer scene.deinit(gpa);
    try scene.pushClip(gpa, .{ .x = 0, .y = 0, .w = 100, .h = 100 }, .all(8));
    try scene.pushTransform(gpa, .translate(500, 0));
    try scene.addQuad(gpa, .{ .x = 0, .y = 0, .w = 50, .h = 50 }, .{});
    scene.popTransform();
    try scene.addQuad(gpa, .{ .x = 0, .y = 0, .w = 50, .h = 50 }, .{});
    scene.popClip();
    try std.testing.expectEqual(@as(usize, 1), scene.quads.items.len);
    try std.testing.expectEqual(@as(u32, 1), scene.quads.items[0].clip);
}

test "polygon clips keep their points after them, and ellipses cull by their bounds" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{};
    defer scene.deinit(gpa);
    var pts: [10][2]f32 = undefined;
    for (&pts, 0..) |*q, i| {
        const a = @as(f32, @floatFromInt(i)) / 10 * std.math.tau;
        q.* = .{ 50 + 40 * @cos(a), 50 + 40 * @sin(a) };
    }
    try scene.pushClipPolygon(gpa, &pts);
    try scene.addQuad(gpa, .{ .x = 0, .y = 0, .w = 100, .h = 100 }, .{});
    scene.popClip();
    // The clip, then its ten points in two entries; a quad after it has no clip.
    try std.testing.expectEqual(@as(usize, 4), scene.clips.items.len);
    try std.testing.expectEqual(scene.clips.items.len, scene.clip_rects.items.len);
    try std.testing.expectEqual(@as(u32, 1), scene.quads.items[0].clip);
    try std.testing.expectEqual(@as(f32, 10), scene.clips.items[1].radii.top_right);
    const second = std.mem.bytesToValue([16]f32, std.mem.asBytes(&scene.clips.items[3]));
    try std.testing.expectEqual(pts[9], second[2..4].*);

    try scene.pushClipEllipse(gpa, .{ 50, 50 }, .{ 40, 10 });
    // It spans 40 to 60 down: the first two miss it, the last crosses it.
    try scene.addQuad(gpa, .{ .x = 0, .y = 0, .w = 100, .h = 30 }, .{});
    try scene.addQuad(gpa, .{ .x = 0, .y = 70, .w = 100, .h = 30 }, .{});
    try scene.addQuad(gpa, .{ .x = 0, .y = 35, .w = 100, .h = 10 }, .{});
    scene.popClip();
    try std.testing.expectEqual(@as(usize, 2), scene.quads.items.len);
    try std.testing.expectEqual(@as(u32, 4), scene.quads.items[1].clip);
}
