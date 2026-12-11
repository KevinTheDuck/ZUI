//! Exact-area coverage of polygons on a pixel grid, as a font rasterizer computes it: each edge
//! adds its signed area to an accumulation buffer, and a running sum along each row gives the
//! winding-weighted coverage.

const std = @import("std");
const Path = @import("Path.zig");

/// One byte of coverage per pixel for `lines`, each contour closed, in a `w`×`h` grid whose
/// top-left is at `origin`.
pub fn coverage(gpa: std.mem.Allocator, lines: *const Path.Polylines, rule: Path.FillRule, origin: [2]f32, w: u32, h: u32) ![]u8 {
    const stride = w + 2;
    const acc = try gpa.alloc(f32, stride * h);
    defer gpa.free(acc);
    @memset(acc, 0);
    const fw: f32 = @floatFromInt(w);
    for (lines.contours.items) |ct| {
        const pts = lines.contour(ct);
        for (pts, 0..) |a, i| {
            const b = pts[(i + 1) % pts.len];
            edge(acc, stride, h, .{ std.math.clamp(a[0] - origin[0], 0, fw), a[1] - origin[1] }, .{ std.math.clamp(b[0] - origin[0], 0, fw), b[1] - origin[1] });
        }
    }
    const mask = try gpa.alloc(u8, w * h);
    for (0..h) |y| {
        var sum: f32 = 0;
        for (0..w) |x| {
            sum += acc[y * stride + x];
            var v = @abs(sum);
            v = switch (rule) {
                .nonzero => @min(v, 1),
                .evenodd => blk: {
                    const m = v - 2 * @floor(v / 2);
                    break :blk if (m > 1) 2 - m else m;
                },
            };
            mask[y * w + x] = @intFromFloat(@round(v * 255));
        }
    }
    return mask;
}

fn edge(acc: []f32, stride: u32, h: u32, from: [2]f32, to: [2]f32) void {
    if (from[1] == to[1]) return;
    const down = from[1] < to[1];
    const dir: f32 = if (down) 1 else -1;
    const p0 = if (down) from else to;
    const p1 = if (down) to else from;
    const dxdy = (p1[0] - p0[0]) / (p1[1] - p0[1]);
    var x = p0[0];
    if (p0[1] < 0) x -= p0[1] * dxdy;
    const fw: f32 = @floatFromInt(stride - 2);
    const fh: f32 = @floatFromInt(h);
    const y_start: u32 = @intFromFloat(std.math.clamp(@floor(p0[1]), 0, fh));
    const y_end: u32 = @intFromFloat(std.math.clamp(@ceil(p1[1]), 0, fh));
    var y = y_start;
    while (y < y_end) : (y += 1) {
        const row = acc[y * stride ..][0..stride];
        const fy: f32 = @floatFromInt(y);
        const dy = @min(fy + 1, p1[1]) - @max(fy, p0[1]);
        const x_next = x + dxdy * dy;
        const d = dy * dir;
        const cx0 = std.math.clamp(x, 0, fw);
        const cx1 = std.math.clamp(x_next, 0, fw);
        const x0 = @min(cx0, cx1);
        const x1 = @max(cx0, cx1);
        const x0_floor = @floor(x0);
        const x0i: usize = @intFromFloat(x0_floor);
        const x1_ceil = @ceil(x1);
        const x1i: usize = @intFromFloat(x1_ceil);
        if (x1i <= x0i + 1) {
            const xm = 0.5 * (cx0 + cx1) - x0_floor;
            row[x0i] += d - d * xm;
            row[x0i + 1] += d * xm;
        } else {
            const s = 1 / (x1 - x0);
            const x0f = x0 - x0_floor;
            const a0 = 0.5 * s * (1 - x0f) * (1 - x0f);
            const x1f = x1 - x1_ceil + 1;
            const am = 0.5 * s * x1f * x1f;
            row[x0i] += d * a0;
            if (x1i == x0i + 2) {
                row[x0i + 1] += d * (1 - a0 - am);
            } else {
                const a1 = s * (1.5 - x0f);
                row[x0i + 1] += d * (a1 - a0);
                for (x0i + 2..x1i - 1) |xi| row[xi] += d * s;
                const a2 = a1 + @as(f32, @floatFromInt(x1i - x0i - 3)) * s;
                row[x1i - 1] += d * (1 - a2 - am);
            }
            row[x1i] += d * am;
        }
        x = x_next;
    }
}

test "a half-pixel-aligned square has exact edge coverage" {
    const gpa = std.testing.allocator;
    var lines: Path.Polylines = .{};
    defer lines.deinit(gpa);
    try lines.points.appendSlice(gpa, &.{ .{ 0.5, 0.5 }, .{ 2.5, 0.5 }, .{ 2.5, 2.5 }, .{ 0.5, 2.5 } });
    try lines.finish(gpa, 0, true);
    const mask = try coverage(gpa, &lines, .nonzero, .{ 0, 0 }, 3, 3);
    defer gpa.free(mask);
    try std.testing.expectEqualSlices(u8, &.{ 64, 128, 64, 128, 255, 128, 64, 128, 64 }, mask);
}

test "even-odd leaves the overlap of two squares empty" {
    const gpa = std.testing.allocator;
    var lines: Path.Polylines = .{};
    defer lines.deinit(gpa);
    try lines.points.appendSlice(gpa, &.{ .{ 0, 0 }, .{ 2, 0 }, .{ 2, 1 }, .{ 0, 1 }, .{ 1, 0 }, .{ 3, 0 }, .{ 3, 1 }, .{ 1, 1 } });
    try lines.finish(gpa, 0, true);
    try lines.finish(gpa, 4, true);
    lines.contours.items[0].len = 4;
    const mask = try coverage(gpa, &lines, .evenodd, .{ 0, 0 }, 3, 1);
    defer gpa.free(mask);
    try std.testing.expectEqualSlices(u8, &.{ 255, 0, 255 }, mask);
}

test "steep edges extending far outside y bounds clamp cleanly without panic" {
    const gpa = std.testing.allocator;
    var lines: Path.Polylines = .{};
    defer lines.deinit(gpa);
    try lines.points.appendSlice(gpa, &.{ .{ 0.0001, -1000.3 }, .{ 4.0, -1000.3 }, .{ 3.9999, 1000.7 }, .{ 0.0, 1000.7 } });
    try lines.finish(gpa, 0, true);
    const mask = try coverage(gpa, &lines, .nonzero, .{ 0, 0 }, 4, 4);
    defer gpa.free(mask);
    for (mask) |px| try std.testing.expect(px >= 254);
}
