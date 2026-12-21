//! Turns polylines into the polygons a stroke covers, as SVG and canvas stroke them. Every
//! polygon winds the same way, so filling them together with nonzero gives the stroke: where
//! pieces meet along an edge, their coverage adds up exactly.

const std = @import("std");
const Polylines = @import("Path.zig").Polylines;

pub const Cap = enum(u8) { butt, round, square };
pub const Join = enum(u8) { miter, round, bevel };

pub const Style = struct {
    width: f32 = 1,
    cap: Cap = .butt,
    join: Join = .miter,
    miter_limit: f32 = 4,
    /// Alternating on and off lengths, repeated. Empty for a solid line.
    dash: []const f32 = &.{},
    dash_offset: f32 = 0,
};

const V = [2]f32;

/// Appends the stroke of `lines` to `out`, flattening round parts within `tolerance`.
pub fn stroke(gpa: std.mem.Allocator, lines: *const Polylines, style: Style, tolerance: f32, out: *Polylines) error{OutOfMemory}!void {
    if (!(style.width > 0)) return;
    var s: Stroker = .{ .gpa = gpa, .out = out, .h = style.width / 2, .style = style, .tolerance = tolerance };
    defer s.run.deinit(gpa);
    var clean: std.ArrayList(V) = .empty;
    defer clean.deinit(gpa);
    for (lines.contours.items) |ct| {
        clean.clearRetainingCapacity();
        for (lines.contour(ct)) |q| {
            if (clean.items.len == 0 or !near(clean.items[clean.items.len - 1], q)) try clean.append(gpa, q);
        }
        var closed = ct.closed;
        if (closed and clean.items.len > 1 and near(clean.items[0], clean.items[clean.items.len - 1])) _ = clean.pop();
        if (clean.items.len < 3) closed = closed and clean.items.len == 2;
        if (dashPattern(style.dash)) |pattern| try s.dashed(clean.items, closed, pattern) else try s.line(clean.items, closed);
    }
}

fn near(a: V, b: V) bool {
    return @abs(a[0] - b[0]) < 1e-5 and @abs(a[1] - b[1]) < 1e-5;
}

/// How often a dash pattern repeats along one contour at most.
const max_patterns = 100_000;

const Pattern = struct { lengths: []const f32, doubled: bool, total: f32 };

// SVG ignores a dash array that is all zero or has a negative entry; an odd one repeats twice.
fn dashPattern(dash: []const f32) ?Pattern {
    if (dash.len == 0) return null;
    var total: f32 = 0;
    for (dash) |d| {
        if (d < 0) return null;
        total += d;
    }
    if (!(total > 0) or !std.math.isFinite(total)) return null;
    const doubled = dash.len % 2 == 1;
    return .{ .lengths = dash, .doubled = doubled, .total = if (doubled) total * 2 else total };
}

const Stroker = struct {
    gpa: std.mem.Allocator,
    out: *Polylines,
    h: f32,
    style: Style,
    tolerance: f32,
    run: std.ArrayList(V) = .empty,

    fn line(self: *Stroker, pts: []const V, closed: bool) error{OutOfMemory}!void {
        if (pts.len == 0) return;
        if (pts.len == 1) return self.point(pts[0], .{ 1, 0 });
        const n = pts.len;
        const segs = if (closed) n else n - 1;
        for (0..segs) |i| {
            const a = pts[i];
            const b = pts[(i + 1) % n];
            const nm = scale(normal(dir(a, b)), self.h);
            try self.polygon(&.{ add(a, nm), add(b, nm), sub(b, nm), sub(a, nm) });
        }
        if (closed) {
            for (0..n) |i| try self.join(pts[i], dir(pts[(i + n - 1) % n], pts[i]), dir(pts[i], pts[(i + 1) % n]));
        } else {
            for (1..n - 1) |i| try self.join(pts[i], dir(pts[i - 1], pts[i]), dir(pts[i], pts[i + 1]));
            try self.cap(pts[0], dir(pts[1], pts[0]));
            try self.cap(pts[n - 1], dir(pts[n - 2], pts[n - 1]));
        }
    }

    /// A zero-length subpath: only round and square caps draw it.
    fn point(self: *Stroker, v: V, d: V) error{OutOfMemory}!void {
        switch (self.style.cap) {
            .butt => {},
            .round => try self.arc(v, .{ self.h, 0 }, .{ 0, self.h }, 2 * std.math.pi, false),
            .square => {
                const a = scale(d, self.h);
                const b = scale(normal(d), self.h);
                try self.polygon(&.{ add(add(v, a), b), sub(add(v, a), b), sub(sub(v, a), b), add(sub(v, a), b) });
            },
        }
    }

    /// The cap at `v` for a line leaving it along `d`.
    fn cap(self: *Stroker, v: V, d: V) error{OutOfMemory}!void {
        const nm = scale(normal(d), self.h);
        switch (self.style.cap) {
            .butt => {},
            .round => try self.arc(v, nm, scale(d, self.h), std.math.pi, true),
            .square => {
                const e = scale(d, self.h);
                try self.polygon(&.{ add(v, nm), add(add(v, nm), e), add(sub(v, nm), e), sub(v, nm) });
            },
        }
    }

    /// The wedge on the outer side of the turn at `v` from direction `d0` to `d1`.
    fn join(self: *Stroker, v: V, d0: V, d1: V) error{OutOfMemory}!void {
        const cr = cross(d0, d1);
        const dt = dot(d0, d1);
        if (@abs(cr) < 1e-6 and dt > 0) return;
        const side: f32 = if (cr > 0) -1 else 1;
        const o0 = scale(normal(d0), side);
        const o1 = scale(normal(d1), side);
        const p0 = add(v, scale(o0, self.h));
        const p1 = add(v, scale(o1, self.h));
        switch (self.style.join) {
            .bevel => try self.polygon(&.{ v, p0, p1 }),
            .miter => {
                const m = add(o0, o1);
                const ml = @sqrt(dot(m, m));
                const cos_half = if (ml > 1e-6) dot(scale(m, 1 / ml), o0) else 0;
                if (cos_half > 1e-6 and 1 / cos_half <= self.style.miter_limit) {
                    try self.polygon(&.{ v, p0, add(v, scale(m, self.h / (ml * cos_half))), p1 });
                } else try self.polygon(&.{ v, p0, p1 });
            },
            // The outer arc turns from o0 towards d0 until it reaches o1.
            .round => try self.arc(v, scale(o0, self.h), scale(d0, self.h), std.math.acos(std.math.clamp(dt, -1, 1)), true),
        }
    }

    /// Points v + a·cos t + b·sin t for t in [0, angle], with `v` first when `wedge`.
    fn arc(self: *Stroker, v: V, a: V, b: V, angle: f32, wedge: bool) error{OutOfMemory}!void {
        const step = 2 * std.math.acos(@max(-1, 1 - self.tolerance / self.h));
        const n: usize = @intFromFloat(std.math.clamp(@ceil(angle / @max(step, 1e-3)), 1, 256));
        const pts = &self.out.points;
        const start = pts.items.len;
        if (wedge) try pts.append(self.gpa, v);
        for (0..n + 1) |k| {
            if (!wedge and k == n) break;
            const t = angle * @as(f32, @floatFromInt(k)) / @as(f32, @floatFromInt(n));
            try pts.append(self.gpa, add(v, add(scale(a, @cos(t)), scale(b, @sin(t)))));
        }
        try self.close(start);
    }

    fn polygon(self: *Stroker, pts: []const V) error{OutOfMemory}!void {
        const start = self.out.points.items.len;
        try self.out.points.appendSlice(self.gpa, pts);
        try self.close(start);
    }

    // Keeps every polygon wound positively, dropping degenerate ones.
    fn close(self: *Stroker, start: usize) error{OutOfMemory}!void {
        const pts = self.out.points.items[start..];
        var area: f32 = 0;
        for (pts, 0..) |a, i| area += cross(a, pts[(i + 1) % pts.len]);
        if (@abs(area) < 1e-9) {
            self.out.points.shrinkRetainingCapacity(start);
            return;
        }
        if (area < 0) std.mem.reverse(V, pts);
        try self.out.finish(self.gpa, start, true);
    }

    fn dashed(self: *Stroker, pts: []const V, closed: bool, pattern: Pattern) error{OutOfMemory}!void {
        if (pts.len == 0) return;
        const n = pts.len;
        const segs = if (closed) n else n - 1;
        var along: f32 = 0;
        for (0..segs) |i| along += length(sub(pts[(i + 1) % n], pts[i]));
        // Dashes too fine to see, or to step along by, make a solid line.
        if (!(along / pattern.total <= max_patterns)) return self.line(pts, closed);
        const count = if (pattern.doubled) pattern.lengths.len * 2 else pattern.lengths.len;
        var index: usize = 0;
        var left = if (std.math.isFinite(self.style.dash_offset)) @mod(self.style.dash_offset, pattern.total) else 0;
        while (left >= dashAt(pattern, index)) {
            left -= dashAt(pattern, index);
            index = (index + 1) % count;
        }
        left = dashAt(pattern, index) - left;
        var on = index % 2 == 0;
        self.run.clearRetainingCapacity();
        if (on) try self.run.append(self.gpa, pts[0]);
        for (0..segs) |i| {
            var a = pts[i];
            const b = pts[(i + 1) % n];
            var rest = length(sub(b, a));
            const d = dir(a, b);
            while (left <= rest) {
                const q = add(a, scale(d, left));
                rest -= left;
                a = q;
                if (on) {
                    try self.run.append(self.gpa, q);
                    try self.flushRun(d);
                } else try self.run.append(self.gpa, q);
                on = !on;
                index = (index + 1) % count;
                left = dashAt(pattern, index);
            }
            left -= rest;
            if (on) try self.run.append(self.gpa, b);
        }
        if (on and self.run.items.len > 0) try self.flushRun(dir(pts[(segs + n - 1) % n], pts[segs % n]));
    }

    fn flushRun(self: *Stroker, d: V) error{OutOfMemory}!void {
        var k: usize = 0;
        for (self.run.items) |q| {
            if (k == 0 or !near(self.run.items[k - 1], q)) {
                self.run.items[k] = q;
                k += 1;
            }
        }
        const run = self.run.items[0..k];
        defer self.run.clearRetainingCapacity();
        if (run.len == 1) try self.point(run[0], d) else try self.line(run, false);
    }
};

fn dashAt(p: Pattern, i: usize) f32 {
    return p.lengths[i % p.lengths.len];
}

fn add(a: V, b: V) V {
    return .{ a[0] + b[0], a[1] + b[1] };
}

fn sub(a: V, b: V) V {
    return .{ a[0] - b[0], a[1] - b[1] };
}

fn scale(a: V, k: f32) V {
    return .{ a[0] * k, a[1] * k };
}

fn dot(a: V, b: V) f32 {
    return a[0] * b[0] + a[1] * b[1];
}

fn cross(a: V, b: V) f32 {
    return a[0] * b[1] - a[1] * b[0];
}

fn length(a: V) f32 {
    return @sqrt(dot(a, a));
}

fn dir(a: V, b: V) V {
    const d = sub(b, a);
    const l = length(d);
    return if (l > 0) scale(d, 1 / l) else .{ 1, 0 };
}

fn normal(d: V) V {
    return .{ -d[1], d[0] };
}

fn polygonArea(lines: *const Polylines) f32 {
    var total: f32 = 0;
    for (lines.contours.items) |ct| {
        const pts = lines.contour(ct);
        for (pts, 0..) |a, i| total += cross(a, pts[(i + 1) % pts.len]) / 2;
    }
    return total;
}

fn strokeOf(gpa: std.mem.Allocator, pts: []const V, closed: bool, style: Style, out: *Polylines) error{OutOfMemory}!void {
    var lines: Polylines = .{};
    defer lines.deinit(gpa);
    try lines.points.appendSlice(gpa, pts);
    try lines.finish(gpa, 0, closed);
    try stroke(gpa, &lines, style, 0.01, out);
}

test "a butt-capped segment is one rectangle" {
    const gpa = std.testing.allocator;
    var out: Polylines = .{};
    defer out.deinit(gpa);
    try strokeOf(gpa, &.{ .{ 0, 0 }, .{ 10, 0 } }, false, .{ .width = 2 }, &out);
    try std.testing.expectEqual(@as(usize, 1), out.contours.items.len);
    try std.testing.expectApproxEqAbs(@as(f32, 20), polygonArea(&out), 1e-4);
}

test "a miter join adds the corner square" {
    const gpa = std.testing.allocator;
    var out: Polylines = .{};
    defer out.deinit(gpa);
    try strokeOf(gpa, &.{ .{ 0, 0 }, .{ 10, 0 }, .{ 10, 10 } }, false, .{ .width = 2 }, &out);
    // Two 10x2 rectangles and a 1x1 miter wedge made of two triangles.
    try std.testing.expectApproxEqAbs(@as(f32, 41), polygonArea(&out), 1e-3);
}

test "dashes split a line into runs with caps" {
    const gpa = std.testing.allocator;
    var out: Polylines = .{};
    defer out.deinit(gpa);
    try strokeOf(gpa, &.{ .{ 0, 0 }, .{ 10, 0 } }, false, .{ .width = 2, .dash = &.{ 2, 2 }, .cap = .square }, &out);
    // Runs at 0-2, 4-6, 8-10, each a 2x2 rectangle plus two 1x2 square caps.
    try std.testing.expectEqual(@as(usize, 9), out.contours.items.len);
    try std.testing.expectApproxEqAbs(@as(f32, 24), polygonArea(&out), 1e-3);
}

test "a dash pattern too fine to step along draws a solid line" {
    const gpa = std.testing.allocator;
    var line: Polylines = .{};
    defer line.deinit(gpa);
    try line.points.appendSlice(gpa, &.{ .{ 0, 0 }, .{ 1000, 0 } });
    try line.finish(gpa, 0, false);
    var solid: Polylines = .{};
    defer solid.deinit(gpa);
    try stroke(gpa, &line, .{ .width = 2 }, 0.25, &solid);
    for ([_]Style{
        .{ .width = 2, .dash = &.{ 1e-8, 1e-8 } },
        .{ .width = 2, .dash = &.{std.math.inf(f32)} },
    }) |st| {
        var out: Polylines = .{};
        defer out.deinit(gpa);
        try stroke(gpa, &line, st, 0.25, &out);
        try std.testing.expectEqualSlices(V, solid.points.items, out.points.items);
    }
}
