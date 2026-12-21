//! A vector path of lines and Bézier curves, as in SVG path data.

const std = @import("std");
const Transform = @import("Transform.zig").Transform;

const Path = @This();

verbs: std.ArrayList(Verb) = .empty,
points: std.ArrayList([2]f32) = .empty,

pub const Verb = enum(u8) { move, line, quad, cubic, close };

pub const FillRule = enum(u8) { nonzero, evenodd };

pub fn deinit(self: *Path, gpa: std.mem.Allocator) void {
    self.verbs.deinit(gpa);
    self.points.deinit(gpa);
}

pub fn moveTo(self: *Path, gpa: std.mem.Allocator, x: f32, y: f32) error{OutOfMemory}!void {
    try self.push(gpa, .move, &.{.{ x, y }});
}

pub fn lineTo(self: *Path, gpa: std.mem.Allocator, x: f32, y: f32) error{OutOfMemory}!void {
    try self.push(gpa, .line, &.{.{ x, y }});
}

pub fn quadTo(self: *Path, gpa: std.mem.Allocator, cx: f32, cy: f32, x: f32, y: f32) error{OutOfMemory}!void {
    try self.push(gpa, .quad, &.{ .{ cx, cy }, .{ x, y } });
}

pub fn cubicTo(self: *Path, gpa: std.mem.Allocator, c1x: f32, c1y: f32, c2x: f32, c2y: f32, x: f32, y: f32) error{OutOfMemory}!void {
    try self.push(gpa, .cubic, &.{ .{ c1x, c1y }, .{ c2x, c2y }, .{ x, y } });
}

pub fn close(self: *Path, gpa: std.mem.Allocator) error{OutOfMemory}!void {
    try self.push(gpa, .close, &.{});
}

/// A circle as four cubic arcs.
pub fn circle(self: *Path, gpa: std.mem.Allocator, cx: f32, cy: f32, r: f32) error{OutOfMemory}!void {
    const k = 0.5522847498 * r;
    try self.moveTo(gpa, cx + r, cy);
    try self.cubicTo(gpa, cx + r, cy + k, cx + k, cy + r, cx, cy + r);
    try self.cubicTo(gpa, cx - k, cy + r, cx - r, cy + k, cx - r, cy);
    try self.cubicTo(gpa, cx - r, cy - k, cx - k, cy - r, cx, cy - r);
    try self.cubicTo(gpa, cx + k, cy - r, cx + r, cy - k, cx + r, cy);
    try self.close(gpa);
}

fn push(self: *Path, gpa: std.mem.Allocator, verb: Verb, pts: []const [2]f32) error{OutOfMemory}!void {
    // Both or neither: a verb without its points would read past the end.
    try self.verbs.ensureUnusedCapacity(gpa, 1);
    try self.points.appendSlice(gpa, pts);
    self.verbs.appendAssumeCapacity(verb);
}

pub fn hash(self: *const Path) u64 {
    var h = std.hash.Wyhash.init(0);
    h.update(std.mem.sliceAsBytes(self.verbs.items));
    h.update(std.mem.sliceAsBytes(self.points.items));
    return h.final();
}

/// Flattened contours: each is `points[start..][0..len]`.
pub const Polylines = struct {
    points: std.ArrayList([2]f32) = .empty,
    contours: std.ArrayList(Contour) = .empty,

    pub const Contour = struct { start: u32, len: u32, closed: bool };

    pub fn deinit(self: *Polylines, gpa: std.mem.Allocator) void {
        self.points.deinit(gpa);
        self.contours.deinit(gpa);
    }

    pub fn contour(self: *const Polylines, ct: Contour) [][2]f32 {
        return self.points.items[ct.start..][0..ct.len];
    }

    /// Ends the contour started at `start`, dropping it when empty.
    pub fn finish(self: *Polylines, gpa: std.mem.Allocator, start: usize, closed: bool) error{OutOfMemory}!void {
        const n = self.points.items.len - start;
        if (n == 0) return;
        try self.contours.append(gpa, .{ .start = @intCast(start), .len = @intCast(n), .closed = closed });
    }

    pub fn bounds(self: *const Polylines) ?[4]f32 {
        if (self.points.items.len == 0) return null;
        var b: [4]f32 = .{ std.math.inf(f32), std.math.inf(f32), -std.math.inf(f32), -std.math.inf(f32) };
        for (self.points.items) |q| b = .{ @min(b[0], q[0]), @min(b[1], q[1]), @max(b[2], q[0]), @max(b[3], q[1]) };
        return b;
    }
};

/// Flattens into polylines under `m`, within `tolerance` target units of the curves.
pub fn flatten(self: *const Path, gpa: std.mem.Allocator, m: Transform, tolerance: f32, out: *Polylines) error{OutOfMemory}!void {
    const pts = &out.points;
    var i: usize = 0;
    var start: usize = pts.items.len;
    var open = false;
    var restart: [2]f32 = .{ 0, 0 };
    for (self.verbs.items) |verb| {
        // Drawing on after a close starts from the closed contour's first point, as in SVG.
        if (verb != .move and verb != .close and !open) {
            start = pts.items.len;
            try pts.append(gpa, restart);
            open = true;
        }
        switch (verb) {
            .move => {
                if (open) try out.finish(gpa, start, false);
                start = pts.items.len;
                try pts.append(gpa, map(m, self.points.items[i]));
                open = true;
                i += 1;
            },
            .line => {
                try pts.append(gpa, map(m, self.points.items[i]));
                i += 1;
            },
            .quad => {
                const p0 = pts.items[pts.items.len - 1];
                const p1 = map(m, self.points.items[i]);
                const p2 = map(m, self.points.items[i + 1]);
                const dd = len(.{ p0[0] - 2 * p1[0] + p2[0], p0[1] - 2 * p1[1] + p2[1] });
                const n = segments(dd / (8 * tolerance));
                for (1..n + 1) |k| {
                    const t = @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(n));
                    const u = 1 - t;
                    try pts.append(gpa, .{ u * u * p0[0] + 2 * u * t * p1[0] + t * t * p2[0], u * u * p0[1] + 2 * u * t * p1[1] + t * t * p2[1] });
                }
                i += 2;
            },
            .cubic => {
                const p0 = pts.items[pts.items.len - 1];
                const p1 = map(m, self.points.items[i]);
                const p2 = map(m, self.points.items[i + 1]);
                const p3 = map(m, self.points.items[i + 2]);
                const dd = @max(
                    len(.{ p0[0] - 2 * p1[0] + p2[0], p0[1] - 2 * p1[1] + p2[1] }),
                    len(.{ p1[0] - 2 * p2[0] + p3[0], p1[1] - 2 * p2[1] + p3[1] }),
                );
                const n = segments(3 * dd / (4 * tolerance));
                for (1..n + 1) |k| {
                    const t = @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(n));
                    const u = 1 - t;
                    const a = u * u * u;
                    const b = 3 * u * u * t;
                    const c = 3 * u * t * t;
                    const d = t * t * t;
                    try pts.append(gpa, .{ a * p0[0] + b * p1[0] + c * p2[0] + d * p3[0], a * p0[1] + b * p1[1] + c * p2[1] + d * p3[1] });
                }
                i += 3;
            },
            .close => if (open) {
                restart = pts.items[start];
                try out.finish(gpa, start, true);
                open = false;
            },
        }
    }
    if (open) try out.finish(gpa, start, false);
}

fn segments(x: f32) usize {
    return @intFromFloat(std.math.clamp(@ceil(@sqrt(@max(x, 0))), 1, 256));
}

fn map(m: Transform, p: [2]f32) [2]f32 {
    return m.apply(p[0], p[1]);
}

fn len(v: [2]f32) f32 {
    return @sqrt(v[0] * v[0] + v[1] * v[1]);
}

test "a circle flattens within tolerance" {
    const gpa = std.testing.allocator;
    var path: Path = .{};
    defer path.deinit(gpa);
    try path.circle(gpa, 0, 0, 100);
    var lines: Polylines = .{};
    defer lines.deinit(gpa);
    try path.flatten(gpa, .identity, 0.25, &lines);
    try std.testing.expectEqual(@as(usize, 1), lines.contours.items.len);
    try std.testing.expect(lines.contours.items[0].closed);
    for (lines.points.items) |q| try std.testing.expectApproxEqAbs(@as(f32, 100), len(q), 0.3);
}
