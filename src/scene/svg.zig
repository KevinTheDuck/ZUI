//! SVG path data (`d`) into a `Path`: every command, absolute and relative, with smooth curves
//! reflected and arcs as cubic segments of at most a quarter turn. And SVG documents into a
//! `Document` (`svg_document.zig`): their shapes as path data, each with its own fill and stroke.

const std = @import("std");
const Color = @import("core").Color;
const Path = @import("Path.zig");
const stroke = @import("stroke.zig");

pub const Error = error{ OutOfMemory, InvalidPath };

const document = @import("svg_document.zig");
pub const Document = document.Document;
pub const DocumentError = document.Error;
pub const parseDocument = document.parse;
pub const parseTransform = document.parseTransform;
pub const transformPath = document.transformPath;

pub fn parse(gpa: std.mem.Allocator, d: []const u8, out: *Path) Error!void {
    var s: Scanner = .{ .s = d };
    var cmd: u8 = 0;
    var cur: [2]f32 = .{ 0, 0 };
    var start: [2]f32 = .{ 0, 0 };
    // The last control point, for S and T.
    var ctrl: [2]f32 = .{ 0, 0 };
    var prev: u8 = 0;
    while (true) {
        s.skip();
        if (s.i >= s.s.len) break;
        const ch = s.s[s.i];
        if (std.ascii.isAlphabetic(ch)) {
            cmd = ch;
            s.i += 1;
        } else if (cmd == 0) {
            return error.InvalidPath;
        }
        const rel = std.ascii.isLower(cmd);
        const o: [2]f32 = if (rel) cur else .{ 0, 0 };
        const up = std.ascii.toUpper(cmd);
        switch (up) {
            'M' => {
                cur = .{ o[0] + try s.num(), o[1] + try s.num() };
                start = cur;
                try out.moveTo(gpa, cur[0], cur[1]);
                // Pairs after a moveto are linetos.
                cmd = if (rel) 'l' else 'L';
            },
            'L' => {
                cur = .{ o[0] + try s.num(), o[1] + try s.num() };
                try out.lineTo(gpa, cur[0], cur[1]);
            },
            'H' => {
                cur[0] = o[0] + try s.num();
                try out.lineTo(gpa, cur[0], cur[1]);
            },
            'V' => {
                cur[1] = o[1] + try s.num();
                try out.lineTo(gpa, cur[0], cur[1]);
            },
            'C', 'S' => {
                const c1: [2]f32 = if (up == 'C')
                    .{ o[0] + try s.num(), o[1] + try s.num() }
                else if (prev == 'C' or prev == 'S')
                    .{ 2 * cur[0] - ctrl[0], 2 * cur[1] - ctrl[1] }
                else
                    cur;
                const c2: [2]f32 = .{ o[0] + try s.num(), o[1] + try s.num() };
                const p: [2]f32 = .{ o[0] + try s.num(), o[1] + try s.num() };
                try out.cubicTo(gpa, c1[0], c1[1], c2[0], c2[1], p[0], p[1]);
                ctrl = c2;
                cur = p;
            },
            'Q', 'T' => {
                const c: [2]f32 = if (up == 'Q')
                    .{ o[0] + try s.num(), o[1] + try s.num() }
                else if (prev == 'Q' or prev == 'T')
                    .{ 2 * cur[0] - ctrl[0], 2 * cur[1] - ctrl[1] }
                else
                    cur;
                const p: [2]f32 = .{ o[0] + try s.num(), o[1] + try s.num() };
                try out.quadTo(gpa, c[0], c[1], p[0], p[1]);
                ctrl = c;
                cur = p;
            },
            'A' => {
                const rx = try s.num();
                const ry = try s.num();
                const rot = try s.num();
                const large = try s.flag();
                const sweep = try s.flag();
                const p: [2]f32 = .{ o[0] + try s.num(), o[1] + try s.num() };
                try arc(gpa, out, cur, p, rx, ry, rot, large, sweep);
                cur = p;
            },
            'Z' => {
                try out.close(gpa);
                cur = start;
                // It takes no numbers to repeat for.
                cmd = 0;
            },
            else => return error.InvalidPath,
        }
        prev = up;
    }
}

const Scanner = struct {
    s: []const u8,
    i: usize = 0,

    fn skip(sc: *Scanner) void {
        while (sc.i < sc.s.len and (std.ascii.isWhitespace(sc.s[sc.i]) or sc.s[sc.i] == ',')) sc.i += 1;
    }

    fn num(sc: *Scanner) Error!f32 {
        sc.skip();
        const start = sc.i;
        if (sc.i < sc.s.len and (sc.s[sc.i] == '-' or sc.s[sc.i] == '+')) sc.i += 1;
        var dot = false;
        while (sc.i < sc.s.len) : (sc.i += 1) {
            const c = sc.s[sc.i];
            if (c == '.') {
                // A second dot starts the next number: "1.5.5" is 1.5 and .5.
                if (dot) break;
                dot = true;
            } else if (c == 'e' or c == 'E') {
                // An exponent only with digits after it: "1e2", "1e-2". It ends the number.
                var j = sc.i + 1;
                if (j < sc.s.len and (sc.s[j] == '-' or sc.s[j] == '+')) j += 1;
                if (j >= sc.s.len or !std.ascii.isDigit(sc.s[j])) break;
                while (j < sc.s.len and std.ascii.isDigit(sc.s[j])) j += 1;
                sc.i = j;
                break;
            } else if (!std.ascii.isDigit(c)) break;
        }
        const v = std.fmt.parseFloat(f32, sc.s[start..sc.i]) catch return error.InvalidPath;
        if (!std.math.isFinite(v)) return error.InvalidPath;
        return v;
    }

    /// Arc flags are one digit and need no separator: "a1 1 0 011 1".
    fn flag(sc: *Scanner) Error!bool {
        sc.skip();
        if (sc.i >= sc.s.len or (sc.s[sc.i] != '0' and sc.s[sc.i] != '1')) return error.InvalidPath;
        defer sc.i += 1;
        return sc.s[sc.i] == '1';
    }
};

/// An elliptical arc from `p0` to `p1` (SVG's endpoint form), as cubics.
fn arc(gpa: std.mem.Allocator, out: *Path, p0: [2]f32, p1: [2]f32, rx_in: f32, ry_in: f32, deg: f32, large: bool, sweep: bool) Error!void {
    if (p0[0] == p1[0] and p0[1] == p1[1]) return;
    var rx = @abs(rx_in);
    var ry = @abs(ry_in);
    if (rx == 0 or ry == 0) return out.lineTo(gpa, p1[0], p1[1]);
    const phi = std.math.degreesToRadians(deg);
    const cos = @cos(phi);
    const sin = @sin(phi);
    // SVG 2 appendix B.2.4: the center from the endpoints.
    const dx = (p0[0] - p1[0]) / 2;
    const dy = (p0[1] - p1[1]) / 2;
    const x1 = cos * dx + sin * dy;
    const y1 = -sin * dx + cos * dy;
    const lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry);
    if (lambda > 1) {
        rx *= @sqrt(lambda);
        ry *= @sqrt(lambda);
    }
    const num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1;
    const den = rx * rx * y1 * y1 + ry * ry * x1 * x1;
    var k = @sqrt(@max(num / den, 0));
    if (large == sweep) k = -k;
    const cx1 = k * rx * y1 / ry;
    const cy1 = -k * ry * x1 / rx;
    const cx = cos * cx1 - sin * cy1 + (p0[0] + p1[0]) / 2;
    const cy = sin * cx1 + cos * cy1 + (p0[1] + p1[1]) / 2;
    const theta = angle(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry);
    var delta = angle((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry);
    if (!sweep and delta > 0) delta -= 2 * std.math.pi;
    if (sweep and delta < 0) delta += 2 * std.math.pi;

    const n: usize = @intFromFloat(@max(1, @ceil(@abs(delta) / (@as(f32, std.math.pi) / 2) - 1e-4)));
    const step = delta / @as(f32, @floatFromInt(n));
    const t = 4.0 / 3.0 * @tan(step / 4);
    var a = theta;
    for (0..n) |_| {
        const b = a + step;
        const e0: [2]f32 = .{ @cos(a), @sin(a) };
        const e1: [2]f32 = .{ @cos(b), @sin(b) };
        const q1: [2]f32 = .{ e0[0] - t * e0[1], e0[1] + t * e0[0] };
        const q2: [2]f32 = .{ e1[0] + t * e1[1], e1[1] - t * e1[0] };
        const c1 = map(q1, rx, ry, cos, sin, cx, cy);
        const c2 = map(q2, rx, ry, cos, sin, cx, cy);
        const end = map(e1, rx, ry, cos, sin, cx, cy);
        try out.cubicTo(gpa, c1[0], c1[1], c2[0], c2[1], end[0], end[1]);
        a = b;
    }
}

fn map(u: [2]f32, rx: f32, ry: f32, cos: f32, sin: f32, cx: f32, cy: f32) [2]f32 {
    const x = u[0] * rx;
    const y = u[1] * ry;
    return .{ cos * x - sin * y + cx, sin * x + cos * y + cy };
}

fn angle(ux: f32, uy: f32, vx: f32, vy: f32) f32 {
    return std.math.atan2(ux * vy - uy * vx, ux * vx + uy * vy);
}

const testing = std.testing;

test "numbers with exponents end there, and a lone e is no exponent" {
    var p: Path = .{};
    defer p.deinit(testing.allocator);
    try testing.expectError(error.InvalidPath, parse(testing.allocator, "M1e+", &p));
    var q: Path = .{};
    defer q.deinit(testing.allocator);
    try parse(testing.allocator, "M1e2.5", &q);
    try testing.expectEqual([2]f32{ 100, 0.5 }, q.points.items[0]);
}

test "a number after Z is no path, and does not repeat it" {
    var p: Path = .{};
    defer p.deinit(testing.allocator);
    try testing.expectError(error.InvalidPath, parse(testing.allocator, "M0 0Z1", &p));
}

test "commands, relative forms and number packing" {
    var p: Path = .{};
    defer p.deinit(testing.allocator);
    try parse(testing.allocator, "M3 4h18v16H3zM9 4v16M16 9.5 13.5 12l2.5 2.5M1.5.5.5 1", &p);
    try testing.expectEqualSlices(Path.Verb, &.{ .move, .line, .line, .line, .close, .move, .line, .move, .line, .line, .move, .line }, p.verbs.items);
    try testing.expectEqual([2]f32{ 21, 20 }, p.points.items[2]);
    try testing.expectEqual([2]f32{ 16, 14.5 }, p.points.items[8]);
    try testing.expectEqual([2]f32{ 1.5, 0.5 }, p.points.items[9]);
    try testing.expectEqual([2]f32{ 0.5, 1 }, p.points.items[10]);
}

test "a half-circle arc ends where it should and bulges the right way" {
    var p: Path = .{};
    defer p.deinit(testing.allocator);
    // From (0,0) to (10,0), radius 5, sweeping clockwise on screen: through (5,-5).
    try parse(testing.allocator, "M0 0a5 5 0 0 1 10 0", &p);
    try testing.expectEqual(@as(usize, 3), p.verbs.items.len);
    const end = p.points.items[p.points.items.len - 1];
    try testing.expectApproxEqAbs(@as(f32, 10), end[0], 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 0), end[1], 1e-4);
    // The joint between the two quarter arcs is the top of the circle.
    try testing.expectApproxEqAbs(@as(f32, 5), p.points.items[3][0], 1e-4);
    try testing.expectApproxEqAbs(@as(f32, -5), p.points.items[3][1], 1e-4);
}
