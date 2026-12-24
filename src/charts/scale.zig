//! Numbers along an axis: round steps between two values, and how a value is written.

const std = @import("std");

/// From `lo` to `hi` in steps of `step`, both on a step.
pub const Ticks = struct {
    lo: f64,
    hi: f64,
    step: f64,

    /// Round numbers around `lo` to `hi`, about `n` of them.
    pub fn around(lo: f64, hi: f64, n: f32) Ticks {
        var a = if (std.math.isFinite(lo)) lo else 0;
        var b = if (std.math.isFinite(hi)) hi else 1;
        if (b < a) std.mem.swap(f64, &a, &b);
        // One value has no range of its own: it goes in the middle of one.
        if (b - a <= @abs(b) * 1e-12) {
            const pad = if (b == 0) 1 else @abs(b) / 2;
            a -= pad;
            b += pad;
        }
        const step = round((b - a) / @max(1, n));
        return .{ .lo = @floor(a / step + 1e-9) * step, .hi = @ceil(b / step - 1e-9) * step, .step = step };
    }

    /// The next of 1, 2, 5, 10, 20 and so on from `v`.
    fn round(v: f64) f64 {
        const ten = std.math.pow(f64, 10, @floor(@log10(v)));
        const m = v / ten;
        return ten * @as(f64, if (m <= 1.0001) 1 else if (m <= 2.0001) 2 else if (m <= 5.0001) 5 else 10);
    }

    pub fn count(t: Ticks) usize {
        return @intFromFloat(std.math.clamp(@floor((t.hi - t.lo) / t.step + 1e-6), 0, 1000) + 1);
    }

    pub fn at(t: Ticks, i: usize) f64 {
        const v = t.lo + t.step * @as(f64, @floatFromInt(i));
        // Not -0, nor what is left of adding tenths.
        return if (@abs(v) < t.step * 1e-6) 0 else v;
    }

    /// How far from `lo` to `hi` a value is, 0 to 1 within them.
    pub fn share(t: Ticks, v: f64) f32 {
        return @floatCast((v - t.lo) / (t.hi - t.lo));
    }

    /// The decimals that tell the steps apart.
    pub fn decimals(t: Ticks) u8 {
        return @intFromFloat(std.math.clamp(-@floor(@log10(t.step) + 1e-9), 0, 9));
    }
};

/// Writes `v` with `places` decimals and its thousands apart: 12,345.6.
pub fn write(w: *std.Io.Writer, v: f64, places: u8) std.Io.Writer.Error!void {
    if (!std.math.isFinite(v)) return w.writeAll("–");
    if (@abs(v) >= 1e15) return w.print("{e:.2}", .{v});
    var buf: [48]u8 = undefined;
    const s = std.fmt.bufPrint(&buf, "{d:.[1]}", .{ @abs(v), places }) catch return;
    if (v < 0 and std.mem.findNone(u8, s, "0.") != null) try w.writeAll("−");
    const dot = std.mem.findScalar(u8, s, '.') orelse s.len;
    for (s, 0..) |ch, i| {
        if (i > 0 and i < dot and (dot - i) % 3 == 0) try w.writeByte(',');
        try w.writeByte(ch);
    }
}

/// As `write`, with only the decimals `v` has, three at most.
pub fn writeShort(w: *std.Io.Writer, v: f64) std.Io.Writer.Error!void {
    var places: u8 = 0;
    var m: f64 = 1;
    while (places < 3 and @abs(@round(v * m) / m - v) > @abs(v) * 1e-9) : (places += 1) m *= 10;
    return write(w, v, places);
}

/// A tick's number: whole under 10,000, and 10K, 2.5M past it, the same way along the axis.
pub fn writeTick(w: *std.Io.Writer, t: Ticks, v: f64) std.Io.Writer.Error!void {
    const most = @max(@abs(t.lo), @abs(t.hi));
    const units = [_]struct { f64, []const u8 }{ .{ 1e12, "T" }, .{ 1e9, "B" }, .{ 1e6, "M" }, .{ 1e3, "K" } };
    if (most >= 10_000 and v != 0) for (units) |u| if (most >= u[0]) {
        const scaled: Ticks = .{ .lo = 0, .hi = 1, .step = t.step / u[0] };
        try write(w, v / u[0], scaled.decimals());
        return w.writeAll(u[1]);
    };
    return write(w, v, if (v == 0) 0 else t.decimals());
}

const testing = std.testing;

fn expectTicks(want: []const u8, t: Ticks) !void {
    var buf: [256]u8 = undefined;
    var w: std.Io.Writer = .fixed(&buf);
    for (0..t.count()) |i| {
        if (i > 0) try w.writeByte(' ');
        try writeTick(&w, t, t.at(i));
    }
    try testing.expectEqualStrings(want, w.buffered());
}

test "ticks fall on round numbers around the values" {
    try expectTicks("0 2 4 6 8 10", .around(0, 9.3, 5));
    try expectTicks("0 0.2 0.4 0.6 0.8 1.0", .around(0, 0.93, 5));
    try expectTicks("−20 −10 0 10 20 30", .around(-12, 28, 5));
    try expectTicks("0 10K 20K 30K 40K", .around(0, 38_000, 4));
    try expectTicks("0 500 1,000 1,500 2,000", .around(0, 1900, 4));
    try expectTicks("0 0.5M 1.0M 1.5M 2.0M", .around(0, 1_900_000, 4));
    try expectTicks("4 6 8 10 12", .around(8, 8, 4));
    try expectTicks("−1.0 −0.5 0 0.5 1.0", .around(0, 0, 4));
    // Nothing to show still has an axis.
    try testing.expect(Ticks.around(std.math.inf(f64), -std.math.inf(f64), 4).count() > 1);
}

test "a value has the decimals it needs" {
    var buf: [64]u8 = undefined;
    for ([_]struct { f64, []const u8 }{ .{ 1234567, "1,234,567" }, .{ 0.5, "0.5" }, .{ -1234.25, "−1,234.25" }, .{ 1.0 / 3.0, "0.333" }, .{ 0, "0" }, .{ 0.1 + 0.2, "0.3" }, .{ std.math.nan(f64), "–" } }) |c| {
        var w: std.Io.Writer = .fixed(&buf);
        try writeShort(&w, c[0]);
        try testing.expectEqualStrings(c[1], w.buffered());
    }
}
