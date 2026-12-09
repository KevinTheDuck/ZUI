//! A paragraph of one style shaped and broken into lines, as Chromium lays out an inline box:
//! greedy wrapping at break opportunities, hanging trailing spaces, `text-overflow: ellipsis`
//! and `line-clamp`. Positions are logical pixels relative to the layout's top-left.

const std = @import("std");
const Color = @import("core").Color;
const scene_mod = @import("scene");
const Scene = scene_mod.Scene;
const Atlas = scene_mod.Atlas;
const Fonts = @import("Fonts.zig");
const breaks = @import("breaks.zig");
const gamma = @import("gamma.zig");

const Layout = @This();

/// The text as laid out, after white-space processing; glyph clusters index into it.
text: std.ArrayList(u8) = .empty,
glyphs: std.ArrayList(Glyph) = .empty,
lines: std.ArrayList(Line) = .empty,
font: Fonts.FontId = @fromBackingInt(@intCast(0)),
/// Device pixels per em.
px: f32 = 0,
scale: f32 = 1,
line_height: f32 = 0,
/// The widest line, without trailing spaces.
width: f32 = 0,
height: f32 = 0,

pub const WhiteSpace = enum {
    /// Collapse spaces and newlines, wrap.
    normal,
    /// Collapse, no wrapping.
    nowrap,
    /// Keep spaces and newlines, no wrapping; tabs stop every 8 columns.
    pre,
    /// Keep spaces and newlines, wrap.
    pre_wrap,
};

pub const Style = struct {
    font: Fonts.FontId,
    /// Logical pixels per em.
    size: f32 = 14,
    /// Logical pixels; null for `normal`, from the font's ascent, descent and line gap.
    line_height: ?f32 = null,
    letter_spacing: f32 = 0,
    white_space: WhiteSpace = .normal,
};

pub const Options = struct {
    /// The available width; null never wraps.
    width: ?f32 = null,
    /// Keep at most this many lines (`line-clamp`); 0 keeps all.
    max_lines: u32 = 0,
    /// End a clamped or overflowing last line with "…".
    ellipsis: bool = false,
    /// Device pixels per logical pixel.
    scale: f32 = 1,
};

pub const Glyph = struct {
    id: u32,
    /// Byte offset of its cluster in `text`.
    cluster: u32,
    /// Pen position relative to its line's start, and the advance after it.
    x: f32,
    advance: f32,
    offset: [2]f32,
};

pub const Line = struct {
    glyph_start: u32,
    glyph_end: u32,
    text_start: u32,
    text_end: u32,
    width: f32,
    /// Distance from the layout's top to the baseline.
    baseline: f32,
};

pub fn deinit(self: *Layout, gpa: std.mem.Allocator) void {
    self.text.deinit(gpa);
    self.glyphs.deinit(gpa);
    self.lines.deinit(gpa);
}

pub fn lineText(self: *const Layout, line: Line) []const u8 {
    return self.text.items[line.text_start..line.text_end];
}

/// Lays out `text` again, reusing this layout's memory.
pub fn build(self: *Layout, gpa: std.mem.Allocator, fonts: *Fonts, text: []const u8, style: Style, opts: Options) !void {
    self.text.clearRetainingCapacity();
    self.glyphs.clearRetainingCapacity();
    self.lines.clearRetainingCapacity();
    try normalize(gpa, text, style.white_space, &self.text);

    const f = fonts.get(style.font);
    self.font = style.font;
    self.scale = opts.scale;
    self.px = style.size * opts.scale;
    const k = self.px / f.upem;

    // Newlines take part in breaking but shape as spaces.
    const shaped_text = try gpa.dupe(u8, self.text.items);
    defer gpa.free(shaped_text);
    for (shaped_text) |*ch| {
        if (ch.* == '\n' or ch.* == '\r') ch.* = ' ';
    }
    var shaped: std.ArrayList(Fonts.Shaped) = .empty;
    defer shaped.deinit(gpa);
    try fonts.shape(style.font, shaped_text, &shaped);

    // Absolute pen positions; made relative to each line below.
    try self.glyphs.ensureTotalCapacity(gpa, shaped.items.len + 1);
    var pen: f32 = 0;
    for (shaped.items, 0..) |g, i| {
        // Chromium keeps advances unrounded and places glyphs at quarter pixels.
        var advance = g.advance * k / opts.scale;
        const last_of_cluster = i + 1 == shaped.items.len or shaped.items[i + 1].cluster != g.cluster;
        if (last_of_cluster) advance += style.letter_spacing;
        self.glyphs.appendAssumeCapacity(.{
            .id = g.id,
            .cluster = g.cluster,
            .x = pen,
            .advance = advance,
            .offset = .{ g.offset[0] * k / opts.scale, g.offset[1] * k / opts.scale },
        });
        pen += advance;
    }
    const total = pen;

    var opportunities: std.ArrayList(breaks.Break) = .empty;
    defer opportunities.deinit(gpa);
    try breaks.find(gpa, self.text.items, &opportunities);

    const wrap = opts.width != null and (style.white_space == .normal or style.white_space == .pre_wrap);
    const limit = (opts.width orelse std.math.inf(f32)) + 1.0 / 128.0;
    var start: u32 = 0;
    var fit: ?u32 = null;
    const len: u32 = @intCast(self.text.items.len);
    for (opportunities.items) |br| {
        while (wrap and fit != null and self.span(start, br.index, total) > limit) {
            try self.addLine(gpa, start, fit.?, total);
            start = fit.?;
            fit = null;
        }
        if (br.mandatory) {
            try self.addLine(gpa, start, br.index, total);
            start = br.index;
            fit = null;
        } else fit = br.index;
    }
    while (wrap and fit != null and self.span(start, len, total) > limit) {
        try self.addLine(gpa, start, fit.?, total);
        start = fit.?;
        fit = null;
    }
    if (start < len or self.lines.items.len == 0) try self.addLine(gpa, start, len, total);

    const clamped = opts.max_lines != 0 and self.lines.items.len > opts.max_lines;
    if (clamped) self.lines.shrinkRetainingCapacity(opts.max_lines);
    const last = &self.lines.items[self.lines.items.len - 1];
    if (opts.ellipsis and (clamped or last.width > limit)) try self.addEllipsis(gpa, fonts, style, last, limit, clamped);
    if (clamped) self.glyphs.shrinkRetainingCapacity(last.glyph_end);

    // Make pens line-relative.
    for (self.lines.items) |line| {
        if (line.glyph_start == line.glyph_end) continue;
        const x0 = self.glyphs.items[line.glyph_start].x;
        for (self.glyphs.items[line.glyph_start..line.glyph_end]) |*g| g.x -= x0;
    }
    for (self.glyphs.items) |*g| {
        if (g.cluster == std.math.maxInt(u32)) g.cluster = len;
    }

    self.verticalMetrics(f, style);
    self.width = 0;
    for (self.lines.items) |line| self.width = @max(self.width, line.width);
}

/// The pen position where the cluster at byte `index` starts.
fn xAt(self: *const Layout, index: u32, total: f32) f32 {
    const glyphs = self.glyphs.items;
    var lo: usize = 0;
    var hi: usize = glyphs.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (glyphs[mid].cluster < index) lo = mid + 1 else hi = mid;
    }
    return if (lo < glyphs.len) glyphs[lo].x else total;
}

fn glyphAt(self: *const Layout, index: u32) u32 {
    const glyphs = self.glyphs.items;
    var lo: usize = 0;
    var hi: usize = glyphs.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        if (glyphs[mid].cluster < index) lo = mid + 1 else hi = mid;
    }
    return @intCast(lo);
}

/// The width of text[start..end] without trailing spaces, which hang past the line end.
fn span(self: *const Layout, start: u32, end: u32, total: f32) f32 {
    var e = end;
    while (e > start and isSpace(self.text.items[e - 1])) e -= 1;
    return self.xAt(e, total) - self.xAt(start, total);
}

fn isSpace(ch: u8) bool {
    return ch == ' ' or ch == '\t' or ch == '\n' or ch == '\r';
}

fn addLine(self: *Layout, gpa: std.mem.Allocator, start: u32, end: u32, total: f32) !void {
    var e = end;
    while (e > start and (self.text.items[e - 1] == '\n' or self.text.items[e - 1] == '\r')) e -= 1;
    try self.lines.append(gpa, .{
        .glyph_start = self.glyphAt(start),
        .glyph_end = self.glyphAt(e),
        .text_start = start,
        .text_end = e,
        .width = self.span(start, end, total),
        .baseline = 0,
    });
}

/// Ends `line` with "…": after its text when clamped and there is room, else after the longest
/// prefix that leaves room for it.
fn addEllipsis(self: *Layout, gpa: std.mem.Allocator, fonts: *Fonts, style: Style, line: *Line, limit: f32, clamped: bool) !void {
    var shaped: std.ArrayList(Fonts.Shaped) = .empty;
    defer shaped.deinit(gpa);
    try fonts.shape(style.font, "\u{2026}", &shaped);
    if (shaped.items.len == 0) return;
    const k = self.px / fonts.get(style.font).upem;
    const g = shaped.items[0];
    const ew = g.advance * k / self.scale + style.letter_spacing;
    const glyphs = self.glyphs.items;
    const total = if (glyphs.len > 0) glyphs[glyphs.len - 1].x + glyphs[glyphs.len - 1].advance else 0;
    var end = line.text_end;
    if (!(clamped and line.width + ew <= limit)) {
        // Back off cluster by cluster.
        var i = line.glyph_end;
        while (i > line.glyph_start) {
            i -= 1;
            end = self.glyphs.items[i].cluster;
            if (self.span(line.text_start, end, total) + ew <= limit) break;
        }
        if (i == line.glyph_start) end = line.text_start;
    }
    while (end > line.text_start and isSpace(self.text.items[end - 1])) end -= 1;
    const x = self.xAt(end, total);
    line.glyph_end = self.glyphAt(end);
    line.text_end = end;
    self.glyphs.shrinkRetainingCapacity(line.glyph_end);
    try self.glyphs.append(gpa, .{ .id = g.id, .cluster = std.math.maxInt(u32), .x = x, .advance = ew, .offset = .{ 0, 0 } });
    line.glyph_end += 1;
    line.width = x + ew - (if (line.glyph_start < self.glyphs.items.len) self.glyphs.items[line.glyph_start].x else 0);
}

// Blink rounds ascent and descent to device pixels and puts half the leading, floored, above.
fn verticalMetrics(self: *Layout, f: *const Fonts.Font, style: Style) void {
    const k = self.px / f.upem;
    const ascent = @round(f.ascent * k);
    const descent = @round(f.descent * k);
    const lh = if (style.line_height) |h| @round(h * self.scale * 64) / 64 else ascent + descent + @round(f.line_gap * k);
    const half = @floor((lh - (ascent + descent)) / 2);
    for (self.lines.items, 0..) |*line, i| {
        line.baseline = (@as(f32, @floatFromInt(i)) * lh + ascent + half) / self.scale;
    }
    self.line_height = lh / self.scale;
    self.height = self.line_height * @as(f32, @floatFromInt(self.lines.items.len));
}

fn normalize(gpa: std.mem.Allocator, text: []const u8, ws: WhiteSpace, out: *std.ArrayList(u8)) !void {
    switch (ws) {
        .normal, .nowrap => {
            var space = true;
            for (text) |ch| {
                if (isSpace(ch)) {
                    if (!space) try out.append(gpa, ' ');
                    space = true;
                } else {
                    try out.append(gpa, ch);
                    space = false;
                }
            }
            if (out.items.len > 0 and out.items[out.items.len - 1] == ' ') _ = out.pop();
        },
        .pre, .pre_wrap => {
            var column: usize = 0;
            for (text) |ch| {
                if (ch == '\t') {
                    const n = 8 - column % 8;
                    try out.appendNTimes(gpa, ' ', n);
                    column += n;
                    continue;
                }
                try out.append(gpa, ch);
                if (ch == '\n') column = 0 else if (ch & 0xC0 != 0x80) column += 1;
            }
        },
    }
}

/// The byte offset in `text` closest to the point, for carets and selection.
pub fn indexAt(self: *const Layout, x: f32, y: f32) u32 {
    const n = self.lines.items.len;
    const row: usize = @intFromFloat(std.math.clamp(@floor(y / self.line_height), 0, @as(f32, @floatFromInt(n - 1))));
    const line = self.lines.items[row];
    for (self.glyphs.items[line.glyph_start..line.glyph_end]) |g| {
        if (g.cluster >= line.text_end) break;
        if (x < g.x + g.advance / 2) return g.cluster;
    }
    return line.text_end;
}

/// The caret position before byte `index`: x and the line's top.
pub fn caret(self: *const Layout, index: u32) [2]f32 {
    var row: usize = 0;
    while (row + 1 < self.lines.items.len and self.lines.items[row + 1].text_start <= index) row += 1;
    const line = self.lines.items[row];
    const top = @as(f32, @floatFromInt(row)) * self.line_height;
    for (self.glyphs.items[line.glyph_start..line.glyph_end]) |g| {
        if (g.cluster >= index) return .{ g.x, top };
    }
    return .{ line.width, top };
}

/// Adds the glyphs to `scene` with the layout's top-left at `origin`.
pub fn draw(self: *const Layout, fonts: *Fonts, scene: *Scene, gpa: std.mem.Allocator, atlas: Atlas, origin: [2]f32, color: Color) !void {
    const s = self.scale;
    const device = scene.deviceOrigin();
    const lum = gamma.level(color);
    for (self.lines.items) |line| {
        for (self.glyphs.items[line.glyph_start..line.glyph_end]) |g| {
            const lx = origin[0] + g.x + g.offset[0];
            const ly = origin[1] + line.baseline + g.offset[1];
            if (device) |d| {
                const x = d[0] + lx * s;
                const y = @round(d[1] + ly * s);
                const q = @round(x * Fonts.subpixel_steps) / Fonts.subpixel_steps;
                const ix = @floor(q);
                const sub: u8 = @intFromFloat((q - ix) * Fonts.subpixel_steps);
                const tile = try fonts.glyph(atlas, self.font, g.id, self.px, sub, lum) orelse continue;
                try scene.addMask(gpa, .{ ix, y }, tile, color);
            } else {
                const tile = try fonts.glyph(atlas, self.font, g.id, self.px, 0, lum) orelse continue;
                const bounds: scene_mod.Bounds = .{
                    .x = lx + @as(f32, @floatFromInt(tile.origin[0])) / s,
                    .y = ly + @as(f32, @floatFromInt(tile.origin[1])) / s,
                    .w = @as(f32, @floatFromInt(tile.size[0])) / s,
                    .h = @as(f32, @floatFromInt(tile.size[1])) / s,
                };
                try scene.addMonoSprite(gpa, bounds, tile, color);
            }
        }
    }
}

const testing = std.testing;

fn testFonts() !struct { Fonts, Fonts.FontId } {
    var fonts = try Fonts.init(testing.allocator);
    errdefer fonts.deinit();
    const fam = try fonts.addFamily("Outfit", @import("bundled_fonts").outfit);
    const font = try fonts.font(fam, 400);
    return .{ fonts, font };
}

test "wraps greedily and hangs trailing spaces" {
    var fonts, const font = try testFonts();
    defer fonts.deinit();
    var layout: Layout = .{};
    defer layout.deinit(testing.allocator);
    try layout.build(testing.allocator, &fonts, "one two three four", .{ .font = font, .size = 16 }, .{});
    const one_line = layout.width;
    try layout.build(testing.allocator, &fonts, "one two three four", .{ .font = font, .size = 16 }, .{ .width = one_line * 0.6 });
    try testing.expectEqual(@as(usize, 2), layout.lines.items.len);
    try testing.expectEqualStrings("one two ", layout.lineText(layout.lines.items[0]));
    try testing.expectEqualStrings("three four", layout.lineText(layout.lines.items[1]));
    try testing.expect(layout.lines.items[0].width <= one_line * 0.6);
    try testing.expectEqual(@as(f32, 0), layout.glyphs.items[layout.lines.items[1].glyph_start].x);
}

test "pre keeps newlines and clamp ends with an ellipsis" {
    var fonts, const font = try testFonts();
    defer fonts.deinit();
    var layout: Layout = .{};
    defer layout.deinit(testing.allocator);
    try layout.build(testing.allocator, &fonts, "a\n\tb\n", .{ .font = font, .white_space = .pre }, .{});
    try testing.expectEqual(@as(usize, 2), layout.lines.items.len);
    try testing.expectEqualStrings("        b", layout.lineText(layout.lines.items[1]));

    try layout.build(testing.allocator, &fonts, "alpha beta gamma delta", .{ .font = font }, .{ .width = 60, .max_lines = 2, .ellipsis = true });
    try testing.expectEqual(@as(usize, 2), layout.lines.items.len);
    const last = layout.lines.items[1];
    try testing.expect(last.width <= 60);
    try testing.expectEqual(@as(u32, @intCast(layout.text.items.len)), layout.glyphs.items[last.glyph_end - 1].cluster);
}

test "hit testing finds the nearest cluster" {
    var fonts, const font = try testFonts();
    defer fonts.deinit();
    var layout: Layout = .{};
    defer layout.deinit(testing.allocator);
    try layout.build(testing.allocator, &fonts, "abc", .{ .font = font, .size = 20 }, .{});
    const b = layout.caret(1);
    try testing.expectEqual(@as(u32, 1), layout.indexAt(b[0] + 0.1, 5));
    try testing.expectEqual(@as(u32, 3), layout.indexAt(1000, 5));
    try testing.expectEqual(@as(u32, 0), layout.indexAt(-5, 5));
}
