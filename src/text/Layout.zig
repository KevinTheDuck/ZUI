//! A paragraph shaped and broken into lines, as Chromium lays out an inline box: spans of several
//! styles, greedy wrapping at break opportunities across spans, hanging trailing spaces,
//! `text-overflow: ellipsis` and `line-clamp`. Positions are logical pixels relative to the
//! layout's top-left.

const std = @import("std");
const Color = @import("core").Color;
const utf8 = @import("core").utf8;
const scene_mod = @import("scene");
const Scene = scene_mod.Scene;
const Atlas = scene_mod.Atlas;
const Fonts = @import("Fonts.zig");
const breaks = @import("breaks.zig");
const gamma = @import("gamma.zig");
const emoji = @import("emoji.zig");
const boundaries = @import("boundaries.zig");
const bidi = @import("bidi.zig");
const unicode = @import("unicode_data.zig");

const Layout = @This();

/// The text as laid out, after white-space processing; glyph clusters index into it.
text: std.ArrayList(u8) = .empty,
glyphs: std.ArrayList(Glyph) = .empty,
lines: std.ArrayList(Line) = .empty,
/// The paragraph's own style first, then one run per span in order.
runs: std.ArrayList(Run) = .empty,
scale: f32 = 1,
/// The widest line, without trailing spaces unless `pre` keeps them.
width: f32 = 0,
/// Trailing spaces count in a line's width, as `pre` has them; elsewhere they hang past
/// its end, as CSS does.
keep_spaces: bool = false,
/// The paragraph's OpenType features, which its ellipsis shapes with too.
features: Fonts.Features = .{},
height: f32 = 0,
/// The tabs' glyphs, which are as wide as the next stop is far from where they fall on their line.
tabs: std.ArrayList(u32) = .empty,
walk: TabWalk = .{},
tab_size: f32 = 8,
/// Each byte's direction, even from left to right and odd from right to left; empty when all
/// of it runs from left to right.
levels: std.ArrayList(u8) = .empty,

pub const Direction = bidi.Direction;

/// Where lines go in the room they leave: `start` is where a line starts reading.
pub const Align = enum { start, left, center, right, end };

/// How far tabs up to a place on a line move it, kept to go on from as lines are broken.
const TabWalk = struct { start: u32 = std.math.maxInt(u32), end: u32 = 0, next: usize = 0, room: f32 = 0 };

pub const WhiteSpace = enum {
    /// Collapse spaces and newlines, wrap.
    normal,
    /// Collapse, no wrapping.
    nowrap,
    /// Keep spaces and newlines, no wrapping; tabs stop every `tab_size` spaces, here and in
    /// `pre_wrap`.
    pre,
    /// Keep spaces and newlines, wrap.
    pre_wrap,
    /// Collapse spaces, keep newlines, wrap.
    pre_line,

    /// Whether lines break where they run out of room.
    pub fn wraps(w: WhiteSpace) bool {
        return w == .normal or w == .pre_wrap or w == .pre_line;
    }
};

pub const LineHeight = union(enum) {
    /// From the font's ascent, descent and line gap.
    normal,
    /// Logical pixels.
    px: f32,
    /// A multiple of the font size, like a unitless CSS `line-height`; spans scale it by their own size.
    factor: f32,
};

pub const Style = struct {
    font: Fonts.FontId,
    /// Logical pixels per em.
    size: f32 = 14,
    line_height: LineHeight = .normal,
    letter_spacing: f32 = 0,
    tab_size: f32 = 8,
    white_space: WhiteSpace = .normal,
    /// OpenType features for all of the text.
    features: Fonts.Features = .{},
    /// Which way its paragraphs run: each as its first letter does, unless given.
    direction: Direction = .auto,
};

/// A piece of a paragraph; unset fields inherit the paragraph's style.
pub const Span = struct {
    text: []const u8,
    font: ?Fonts.FontId = null,
    size: ?f32 = null,
    line_height: ?LineHeight = null,
    letter_spacing: ?f32 = null,
    /// Null draws in the color given to `draw`.
    color: ?Color = null,
    /// Room before its first glyph and after its last, as an inline box's padding and border
    /// take in the line; a span broken over lines has them at its ends only.
    room: [2]f32 = .{ 0, 0 },
};

pub const Options = struct {
    /// The available width; null never wraps.
    width: ?f32 = null,
    /// Keep at most this many lines (`line-clamp`); 0 keeps all.
    max_lines: u32 = 0,
    /// End a clamped or overflowing last line with "…" in the paragraph's style.
    ellipsis: bool = false,
    /// Device pixels per logical pixel.
    scale: f32 = 1,
};

pub const Run = struct {
    text_start: u32,
    text_end: u32,
    /// Its own font; glyphs for characters the font lacks may come from a fallback font.
    font: Fonts.FontId,
    /// Device pixels per em.
    px: f32,
    letter_spacing: f32,
    color: ?Color,
    /// Logical pixels a selected line break highlights after the line.
    space: f32,
    /// Device pixels from the top of its line-height box to the baseline, and below it.
    above: f32,
    below: f32,
    /// `line-height: normal`, where fallback fonts' own metrics count too.
    normal: bool,
};

pub const Glyph = struct {
    id: u32,
    font: Fonts.FontId,
    /// Byte offset of its cluster in `text`.
    cluster: u32,
    run: u32,
    /// Its left edge from its line's, and the advance to its right one.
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
    /// Distances from the layout's top to the line's top and baseline.
    top: f32,
    baseline: f32,
    height: f32,
    /// Its paragraph runs from right to left.
    rtl: bool = false,
};

pub fn deinit(self: *Layout, gpa: std.mem.Allocator) void {
    self.text.deinit(gpa);
    self.glyphs.deinit(gpa);
    self.lines.deinit(gpa);
    self.runs.deinit(gpa);
    self.tabs.deinit(gpa);
    self.levels.deinit(gpa);
}

pub fn lineText(self: *const Layout, line: Line) []const u8 {
    return self.text.items[line.text_start..line.text_end];
}

/// Lays out `text` in one style again, reusing this layout's memory.
pub fn build(self: *Layout, gpa: std.mem.Allocator, fonts: *Fonts, text: []const u8, style: Style, opts: Options) !void {
    return self.buildSpans(gpa, fonts, &.{.{ .text = text }}, style, opts);
}

/// Lays out spans as one paragraph in `style`, reusing this layout's memory.
pub fn buildSpans(self: *Layout, gpa: std.mem.Allocator, fonts: *Fonts, spans: []const Span, style: Style, opts: Options) !void {
    self.text.clearRetainingCapacity();
    self.glyphs.clearRetainingCapacity();
    self.lines.clearRetainingCapacity();
    self.runs.clearRetainingCapacity();
    self.tabs.clearRetainingCapacity();
    self.levels.clearRetainingCapacity();
    self.walk = .{};
    self.scale = opts.scale;
    self.keep_spaces = style.white_space == .pre;
    self.features = style.features;
    self.tab_size = style.tab_size;

    try self.runs.ensureTotalCapacity(gpa, spans.len + 1);
    self.runs.appendAssumeCapacity(makeRun(fonts, style, .{ .text = "" }, 0, opts.scale));
    var ws: Normalizer = .{ .mode = style.white_space };
    for (spans) |sp| {
        const start: u32 = @intCast(self.text.items.len);
        try ws.append(gpa, sp.text, &self.text);
        var run = makeRun(fonts, style, sp, start, opts.scale);
        run.text_end = @intCast(self.text.items.len);
        self.runs.appendAssumeCapacity(run);
    }
    ws.finish(&self.text);
    const len: u32 = @intCast(self.text.items.len);
    for (self.runs.items) |*r| {
        r.text_start = @min(r.text_start, len);
        r.text_end = @min(r.text_end, len);
    }

    if (style.direction == .rtl or !bidi.plain(self.text.items)) {
        try self.levels.resize(gpa, len);
        try bidi.levels(gpa, self.text.items, style.direction, self.levels.items);
    }

    // Newlines take part in breaking but shape as spaces.
    const shaped_text = try gpa.dupe(u8, self.text.items);
    defer gpa.free(shaped_text);
    for (shaped_text) |*ch| {
        if (ch.* == '\n' or ch.* == '\r' or ch.* == '\t') ch.* = ' ';
    }

    // Consecutive runs in the same font shape together, as Blink does, keeping kerning across them.
    var shaped: std.ArrayList(Fonts.Shaped) = .empty;
    defer shaped.deinit(gpa);
    var pen: f32 = 0;
    var first: usize = 1;
    while (first < self.runs.items.len) {
        const a = self.runs.items[first];
        var last = first;
        while (last + 1 < self.runs.items.len) {
            const b = self.runs.items[last + 1];
            if (b.font != a.font or b.px != a.px) break;
            last += 1;
        }
        const seg_start = a.text_start;
        const seg_end = self.runs.items[last].text_end;
        defer first = last + 1;
        if (seg_start == seg_end) continue;

        var ri = first;
        var sub = seg_start;
        var found: Fonts.Found = .{};
        while (sub < seg_end) {
            const item = try itemize(fonts, a.font, shaped_text, self.levels.items, sub, seg_end, &found);
            shaped.clearRetainingCapacity();
            try fonts.shapePart(item.font, shaped_text, .{ sub, item.end }, self.levelAt(sub) & 1 == 1, style.features.slice(), &shaped);
            const item_font = fonts.get(item.font);
            const k = a.px / item_font.upem / opts.scale;
            // Bitmap fonts advance by the strike's whole-pixel advance, scaled, as Skia measures them.
            const strike = fonts.strikeFor(item.font, a.px);
            try self.glyphs.ensureUnusedCapacity(gpa, shaped.items.len);
            for (shaped.items, 0..) |g, i| {
                const cluster = g.cluster;
                while (ri < last and cluster >= self.runs.items[ri].text_end) ri += 1;
                // Chromium keeps advances unrounded and places glyphs at quarter pixels.
                var advance = if (strike) |st| @round(g.advance * st / item_font.upem) * a.px / st / opts.scale else g.advance * k;
                const last_of_cluster = i + 1 == shaped.items.len or shaped.items[i + 1].cluster != g.cluster;
                if (last_of_cluster and !item.joined) advance += self.runs.items[ri].letter_spacing;
                self.glyphs.appendAssumeCapacity(.{
                    .id = g.id,
                    .font = item.font,
                    .cluster = cluster,
                    .run = @intCast(ri),
                    .x = pen,
                    .advance = advance,
                    .offset = .{ g.offset[0] * k, g.offset[1] * k },
                });
                pen += advance;
            }
            sub = item.end;
        }
    }
    const total = pen + self.makeRoom(spans);
    if (std.mem.findScalar(u8, self.text.items, '\t') != null) for (self.glyphs.items, 0..) |g, i| {
        if (self.text.items[g.cluster] == '\t') try self.tabs.append(gpa, @intCast(i));
    };

    var opportunities: std.ArrayList(breaks.Break) = .empty;
    defer opportunities.deinit(gpa);
    try breaks.find(gpa, self.text.items, &opportunities);

    const wrap = opts.width != null and style.white_space.wraps();
    const limit = (opts.width orelse std.math.inf(f32)) + 1.0 / 128.0;
    var start: u32 = 0;
    var fit: ?u32 = null;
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
    if (opts.ellipsis and (clamped or last.width > limit)) try self.addEllipsis(gpa, fonts, last, limit, clamped);
    if (clamped) self.glyphs.shrinkRetainingCapacity(last.glyph_end);

    // Make pens line-relative.
    for (self.lines.items) |line| {
        if (line.glyph_start == line.glyph_end) continue;
        const x0 = self.glyphs.items[line.glyph_start].x;
        if (self.tabs.items.len == 0) {
            for (self.glyphs.items[line.glyph_start..line.glyph_end]) |*g| g.x -= x0;
            continue;
        }
        var room: f32 = 0;
        for (self.glyphs.items[line.glyph_start..line.glyph_end]) |*g| {
            g.x += room - x0;
            if (g.cluster >= len or self.text.items[g.cluster] != '\t') continue;
            const wide = self.tabWidth(g.*, g.x);
            room += wide - g.advance;
            g.advance = wide;
        }
    }
    for (self.glyphs.items) |*g| {
        if (g.cluster == std.math.maxInt(u32)) g.cluster = len;
    }

    if (self.levels.items.len > 0 or style.direction == .rtl) try self.arrange(gpa, style.direction);

    self.verticalMetrics(fonts);
    self.width = 0;
    for (self.lines.items) |line| self.width = @max(self.width, line.width);
}

/// Gives the spans the room they ask for, inside their first and last glyphs' advances, where
/// breaking lines and selecting count it; how much it added.
fn makeRoom(self: *Layout, spans: []const Span) f32 {
    for (spans) |sp| {
        if (sp.room[0] != 0 or sp.room[1] != 0) break;
    } else return 0;
    const glyphs = self.glyphs.items;
    var added: f32 = 0;
    for (glyphs, 0..) |*g, i| {
        g.x += added;
        const room = if (g.run > 0) spans[g.run - 1].room else continue;
        // The left is after the last glyph of one that runs from right to left.
        const ends = [2]bool{ i == 0 or glyphs[i - 1].run != g.run, i + 1 == glyphs.len or glyphs[i + 1].run != g.run };
        const rtl = self.levelAt(g.cluster) & 1;
        if (ends[rtl]) {
            g.offset[0] += room[0];
            g.advance += room[0];
            added += room[0];
        }
        if (ends[1 - rtl]) {
            g.advance += room[1];
            added += room[1];
        }
    }
    return added;
}

/// The direction of byte `index`.
fn levelAt(self: *const Layout, index: u32) u8 {
    return if (index < self.levels.items.len) self.levels.items[index] else 0;
}

/// Puts the glyphs of each line, which are in the order they are read in, where they show.
fn arrange(self: *Layout, gpa: std.mem.Allocator, direction: Direction) !void {
    const text = self.text.items;
    const Stretch = struct { start: u32, end: u32 };
    var stretches: std.ArrayList(Stretch) = .empty;
    defer stretches.deinit(gpa);
    var lv: std.ArrayList(u8) = .empty;
    defer lv.deinit(gpa);
    var order: std.ArrayList(u32) = .empty;
    defer order.deinit(gpa);
    var base = bidi.baseOf(text, direction);
    for (self.lines.items, 0..) |*line, n| {
        if (n > 0 and line.text_start > 0 and bidi.parts(utf8.last(text[0..line.text_start]).cp)) base = bidi.baseOf(text[line.text_start..], direction);
        line.rtl = base == 1;
        if (self.levels.items.len == 0) continue;
        // The spaces a line ends with go where the paragraph does.
        var e = line.text_end;
        while (e > line.text_start) {
            const last = utf8.last(text[line.text_start..e]);
            if (!bidi.trails(last.cp)) break;
            @memset(self.levels.items[e - last.len .. e], base);
            e -= last.len;
        }
        const glyphs = self.glyphs.items[line.glyph_start..line.glyph_end];
        stretches.clearRetainingCapacity();
        lv.clearRetainingCapacity();
        order.clearRetainingCapacity();
        var total: f32 = 0;
        for (glyphs, 0..) |g, i| {
            total += g.advance;
            const level = if (g.cluster < line.text_end) self.levels.items[g.cluster] else base;
            if (lv.items.len > 0 and lv.items[lv.items.len - 1] == level) {
                stretches.items[stretches.items.len - 1].end = @intCast(i + 1);
                continue;
            }
            try order.append(gpa, @intCast(stretches.items.len));
            try stretches.append(gpa, .{ .start = @intCast(i), .end = @intCast(i + 1) });
            try lv.append(gpa, level);
        }
        bidi.reorder(lv.items, order.items);
        // Spaces past the end hang out of the left of a line from right to left.
        var x = if (line.rtl) line.width - total else 0;
        for (order.items) |k| {
            const part = glyphs[stretches.items[k].start..stretches.items[k].end];
            if (lv.items[k] & 1 == 0) {
                for (part) |*g| {
                    g.x = x;
                    x += g.advance;
                }
            } else {
                var i = part.len;
                while (i > 0) {
                    i -= 1;
                    part[i].x = x;
                    x += part[i].advance;
                }
            }
        }
    }
}

/// The longest piece of text[start..end] in one direction and script drawn in one font: the color emoji font for emoji
/// sequences, `primary` where it has the characters, else a fallback font, kept for the following
/// characters while it has them, as Chromium reshapes a run of missing glyphs with the font found
/// for its first character.
fn itemize(fonts: *Fonts, primary: Fonts.FontId, text: []const u8, levels: []const u8, start: u32, end: u32, found: *Fonts.Found) !struct { font: Fonts.FontId, end: u32, joined: bool } {
    var i = start;
    var current: ?Fonts.FontId = null;
    var script: unicode.Script = .common;
    while (i < end) {
        if (levels.len > 0 and levels[i] != levels[start]) break;
        // An emoji sequence needs a character beyond ASCII: a keycap's U+20E3, at least.
        const plain = text[i] < 0x80 and (i + 1 >= end or text[i + 1] < 0x80);
        if (!plain) if (emoji.sequenceEnd(text[0..end], i)) |seq_end| {
            if (try fonts.emojiFont(primary, utf8.at(text[0..end], i).cp)) |f| {
                if (current) |cur| {
                    if (f != cur) break;
                }
                current = f;
                i = @intCast(seq_end);
                continue;
            }
        };
        const c = utf8.at(text[0..end], i);
        const cp = c.cp;
        // Each script shapes by its own rules.
        const own = scriptOf(cp);
        if (own != .common) {
            if (script != .common and script != own) break;
            script = own;
        }
        const f = if (current != null and joinsPrevious(cp))
            current.?
        else if (cp == ' ' or fonts.has(primary, cp))
            primary
        else if (current != null and current.? != primary and fonts.has(current.?, cp))
            current.?
        else
            try fonts.fallback(primary, cp, found) orelse primary;
        if (current) |cur| {
            if (f != cur) break;
        }
        current = f;
        i += c.len;
    }
    return .{ .font = current orelse primary, .end = i, .joined = joins(script) };
}

/// The script of a letter, `common` for what any script has. Those written together in Chinese,
/// Japanese and Korean count as one.
fn scriptOf(cp: u21) unicode.Script {
    if (cp < 0x80) return if (std.ascii.isAlphabetic(@intCast(cp))) .latin else .common;
    return switch (unicode.script(cp)) {
        .common, .inherited, .unknown => .common,
        .hiragana, .katakana, .bopomofo, .hangul => .han,
        else => |s| s,
    };
}

/// Whether the letters of `script` join, which letter spacing would pull apart.
fn joins(script: unicode.Script) bool {
    return switch (script) {
        .arabic, .syriac, .nko, .mongolian, .mandaic, .phags_pa, .hanifi_rohingya => true,
        else => false,
    };
}

/// Combining marks, joiners and variation selectors stay in the font of the character before.
fn joinsPrevious(cp: u21) bool {
    return switch (cp) {
        0x0300...0x036F, 0x1AB0...0x1AFF, 0x1DC0...0x1DFF, 0x20D0...0x20FF, 0xFE20...0xFE2F => true,
        0x200C, 0x200D, 0xFE00...0xFE0F, 0xE0100...0xE01EF => true,
        else => false,
    };
}

/// A font's ascent and descent in device pixels at `px` per em, rounded as Blink rounds them:
/// how far an inline box's background reaches from the baseline.
pub fn contentMetrics(f: *const Fonts.Font, px: f32) [2]f32 {
    const k = px / f.upem;
    return .{ @round(f.ascent * k), @round(f.descent * k) };
}

/// A line's height above and below its baseline, in device pixels at `px` per em, rounded
/// as Blink rounds font metrics: a `line_height` of null is the font's own.
pub fn lineMetrics(f: *const Fonts.Font, px: f32, line_height: ?f32) [2]f32 {
    return boxMetrics(f, px, line_height);
}

// Blink puts half the leading, floored, above.
fn boxMetrics(f: *const Fonts.Font, px: f32, line_height: ?f32) [2]f32 {
    const ascent, const descent = contentMetrics(f, px);
    const lh = line_height orelse ascent + descent + @round(f.line_gap * px / f.upem);
    const above = ascent + @floor((lh - (ascent + descent)) / 2);
    return .{ above, lh - above };
}

fn makeRun(fonts: *Fonts, style: Style, sp: Span, start: u32, scale: f32) Run {
    const font = sp.font orelse style.font;
    const size = sp.size orelse style.size;
    const f = fonts.get(font);
    const px = size * scale;
    const k = px / f.upem;
    const line_height: ?f32 = switch (sp.line_height orelse style.line_height) {
        .normal => null,
        .px => |h| @round(h * scale * 64) / 64,
        .factor => |m| @round(m * size * scale * 64) / 64,
    };
    const box = boxMetrics(f, px, line_height);
    return .{
        .text_start = start,
        .text_end = start,
        .font = font,
        .px = px,
        .letter_spacing = sp.letter_spacing orelse style.letter_spacing,
        .color = sp.color,
        .space = f.space * k / scale,
        .above = box[0],
        .below = box[1],
        .normal = line_height == null,
    };
}

/// White-space processing carried across span boundaries: a collapsed space stays in the span
/// where it starts.
const Normalizer = struct {
    mode: WhiteSpace,
    space: bool = true,

    fn append(self: *Normalizer, gpa: std.mem.Allocator, text: []const u8, out: *std.ArrayList(u8)) !void {
        switch (self.mode) {
            .normal, .nowrap, .pre_line => for (text) |ch| {
                if (ch == '\n' and self.mode == .pre_line) {
                    // Spaces around a kept newline go.
                    if (out.items.len > 0 and out.items[out.items.len - 1] == ' ') _ = out.pop();
                    try out.append(gpa, '\n');
                    self.space = true;
                } else if (isSpace(ch)) {
                    if (!self.space) try out.append(gpa, ' ');
                    self.space = true;
                } else {
                    try out.append(gpa, ch);
                    self.space = false;
                }
            },
            .pre, .pre_wrap => try out.appendSlice(gpa, text),
        }
    }

    fn finish(self: *Normalizer, out: *std.ArrayList(u8)) void {
        if ((self.mode == .normal or self.mode == .nowrap or self.mode == .pre_line) and out.items.len > 0 and out.items[out.items.len - 1] == ' ') _ = out.pop();
    }
};

/// The pen position where the cluster at byte `index` starts.
fn xAt(self: *const Layout, index: u32, total: f32) f32 {
    const i = self.glyphAt(index);
    return if (i < self.glyphs.items.len) self.glyphs.items[i].x else total;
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

/// The width of text[start..end] without trailing spaces, which hang past the line end,
/// unless kept.
fn span(self: *Layout, start: u32, end: u32, total: f32) f32 {
    var e = end;
    while (e > start and isSpace(self.text.items[e - 1]) and !(self.keep_spaces and (self.text.items[e - 1] == ' ' or self.text.items[e - 1] == '\t'))) e -= 1;
    return self.xAt(e, total) - self.xAt(start, total) + self.tabRoom(start, e, total);
}

/// How much further along byte `end` is on a line from byte `start` for the tabs between them.
fn tabRoom(self: *Layout, start: u32, end: u32, total: f32) f32 {
    const tabs = self.tabs.items;
    if (tabs.len == 0) return 0;
    const glyphs = self.glyphs.items;
    const w = &self.walk;
    if (w.start != start or end < w.end) {
        w.* = .{ .start = start };
        const from = self.glyphAt(start);
        while (w.next < tabs.len and tabs[w.next] < from) w.next += 1;
    }
    w.end = end;
    const x0 = self.xAt(start, total);
    while (w.next < tabs.len and tabs[w.next] < glyphs.len and glyphs[tabs[w.next]].cluster < end) : (w.next += 1) {
        const g = glyphs[tabs[w.next]];
        w.room += self.tabWidth(g, g.x - x0 + w.room) - g.advance;
    }
    return w.room;
}

/// How wide a tab at `x` on its line is, as Blink has it: to the next stop, or the one after
/// when that is less than half a space off.
fn tabWidth(self: *const Layout, g: Glyph, x: f32) f32 {
    const space = self.runs.items[g.run].space;
    const every = self.tab_size * space;
    if (!(every > 0)) return 0;
    const left = every - @mod(x, every);
    return if (left < space / 2) left + every else left;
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
        .top = 0,
        .baseline = 0,
        .height = 0,
    });
}

/// Ends `line` with "…": after its text when clamped and there is room, else after the longest
/// prefix that leaves room for it.
fn addEllipsis(self: *Layout, gpa: std.mem.Allocator, fonts: *Fonts, line: *Line, limit: f32, clamped: bool) !void {
    const root = self.runs.items[0];
    var found: Fonts.Found = .{};
    const ellipsis_font = if (fonts.has(root.font, 0x2026))
        root.font
    else
        try fonts.fallback(root.font, 0x2026, &found) orelse root.font;
    var shaped: std.ArrayList(Fonts.Shaped) = .empty;
    defer shaped.deinit(gpa);
    try fonts.shape(ellipsis_font, "\u{2026}", self.features.slice(), &shaped);
    if (shaped.items.len == 0) return;
    const k = root.px / fonts.get(ellipsis_font).upem;
    const g = shaped.items[0];
    const ew = g.advance * k / self.scale + root.letter_spacing;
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
    try self.glyphs.append(gpa, .{ .id = g.id, .font = ellipsis_font, .cluster = std.math.maxInt(u32), .run = 0, .x = x, .advance = ew, .offset = .{ 0, 0 } });
    line.glyph_end += 1;
    line.width = x + ew + self.tabRoom(line.text_start, end, total) - (if (line.glyph_start < self.glyphs.items.len) self.glyphs.items[line.glyph_start].x else 0);
}

/// A line box spans the paragraph's strut and every run with glyphs on the line, aligned at the
/// baseline.
fn verticalMetrics(self: *Layout, fonts: *Fonts) void {
    const s = self.scale;
    const root = self.runs.items[0];
    var top: f32 = 0;
    for (self.lines.items) |*line| {
        var above = root.above;
        var below = root.below;
        var seen_run: u32 = 0;
        var seen_font = root.font;
        for (self.glyphs.items[line.glyph_start..line.glyph_end]) |g| {
            if (g.run == seen_run and g.font == seen_font) continue;
            seen_run = g.run;
            seen_font = g.font;
            const run = self.runs.items[g.run];
            above = @max(above, run.above);
            below = @max(below, run.below);
            if (run.normal and g.font != run.font) {
                const box = boxMetrics(fonts.get(g.font), run.px, null);
                above = @max(above, box[0]);
                below = @max(below, box[1]);
            }
        }
        line.top = top / s;
        line.baseline = (top + above) / s;
        line.height = (above + below) / s;
        top += above + below;
    }
    self.height = top / s;
}

/// The byte offset in `text` closest to the point, for carets and selection.
pub fn indexAt(self: *const Layout, x: f32, y: f32) u32 {
    return self.indexAtAligned(x, y, 0, .left);
}

/// As `indexAt`, with lines drawn where `align` puts them in `width`, as `drawAligned` draws
/// them.
pub fn indexAtAligned(self: *const Layout, x: f32, y: f32, width: f32, @"align": Align) u32 {
    if (self.lines.items.len == 0) return 0;
    var row: usize = 0;
    while (row + 1 < self.lines.items.len and y >= self.lines.items[row + 1].top) row += 1;
    const line = self.lines.items[row];
    const lx = x - shift(line, width, @"align");
    if (self.levels.items.len == 0) {
        for (self.glyphs.items[line.glyph_start..line.glyph_end]) |g| {
            if (g.cluster >= line.text_end) break;
            if (lx < g.x + g.advance / 2) return g.cluster;
        }
        return line.text_end;
    }
    if (lx == -std.math.inf(f32)) return line.text_start;
    var best = line.text_end;
    var least = @abs(lx - self.edge(line, line.glyph_end));
    var stops = self.stopsOf(line);
    while (stops.next()) |k| {
        const d = @abs(lx - self.edge(line, k));
        if (d >= least) continue;
        least = d;
        best = self.glyphs.items[k].cluster;
    }
    return best;
}

/// The first glyph of each cluster of a line: where the caret can be.
const Stops = struct {
    glyphs: []const Glyph,
    k: u32,
    line: Line,

    fn next(self: *Stops) ?u32 {
        while (self.k < self.line.glyph_end) {
            const k = self.k;
            self.k += 1;
            const cluster = self.glyphs[k].cluster;
            if (cluster >= self.line.text_end) return null;
            if (k == self.line.glyph_start or self.glyphs[k - 1].cluster != cluster) return k;
        }
        return null;
    }
};

fn stopsOf(self: *const Layout, line: Line) Stops {
    return .{ .glyphs = self.glyphs.items, .k = line.glyph_start, .line = line };
}

/// How far `drawAligned` moves `line` across, for `align` in `width`.
pub fn shift(line: Line, width: f32, @"align": Align) f32 {
    const room = width - line.width;
    return switch (@"align") {
        .left => 0,
        .center => @max(0, room) * 0.5,
        .right => @max(0, room),
        // One that starts at the right goes past the left when it is too long.
        .start => if (line.rtl) room else 0,
        .end => if (line.rtl) 0 else @max(0, room),
    };
}

/// The caret position before byte `index`: x and the line's top.
pub fn caret(self: *const Layout, index: u32) [2]f32 {
    return self.caretAligned(index, 0, .left);
}

/// As `caret`, with lines where `indexAtAligned` has them.
pub fn caretAligned(self: *const Layout, index: u32, width: f32, @"align": Align) [2]f32 {
    if (self.lines.items.len == 0) return .{ 0, 0 };
    const line = self.lines.items[self.rowOf(index)];
    return .{ self.edge(line, self.glyphFrom(line, index)) + shift(line, width, @"align"), line.top };
}

fn rowOf(self: *const Layout, index: u32) usize {
    var row: usize = 0;
    while (row + 1 < self.lines.items.len and self.lines.items[row + 1].text_start <= index) row += 1;
    return row;
}

/// The first glyph of `line` at byte `index` or after it, or the line's end.
fn glyphFrom(self: *const Layout, line: Line, index: u32) u32 {
    const by = struct {
        fn f(i: u32, g: Glyph) bool {
            return g.cluster < i;
        }
    }.f;
    return line.glyph_start + @as(u32, @intCast(std.sort.partitionPoint(Glyph, self.glyphs.items[line.glyph_start..line.glyph_end], index, by)));
}

/// Where the caret before glyph `k` of `line` is, `glyph_end` for the line's end. Between two
/// directions there are two places, and it is at the one of the text around, so that each
/// place on a line is that of one caret.
fn edge(self: *const Layout, line: Line, k: u32) f32 {
    const glyphs = self.glyphs.items;
    const ends = k >= line.glyph_end or glyphs[k].cluster >= line.text_end;
    if (self.levels.items.len == 0) return if (k < line.glyph_end) glyphs[k].x else if (line.rtl) 0 else line.width;
    const base: u8 = @intFromBool(line.rtl);
    const after = if (ends) base else self.levels.items[glyphs[k].cluster];
    const before = if (k == line.glyph_start) base else self.levelAt(glyphs[k - 1].cluster);
    if (after <= before) {
        if (ends) return if (line.rtl) 0 else line.width;
        return if (after & 1 == 0) glyphs[k].x else glyphs[k].x + glyphs[k].advance;
    }
    if (k == line.glyph_start) return if (line.rtl) line.width else 0;
    return if (before & 1 == 0) glyphs[k - 1].x + glyphs[k - 1].advance else glyphs[k - 1].x;
}

/// Where the caret goes from byte `index` to the next place on its line to the right or the
/// left; null at the line's end, and where the text all runs from left to right.
pub fn beside(self: *const Layout, index: u32, right: bool) ?u32 {
    if (self.levels.items.len == 0 or self.lines.items.len == 0) return null;
    const line = self.lines.items[self.rowOf(index)];
    const from = self.edge(line, self.glyphFrom(line, index));
    var best: ?u32 = null;
    var least = std.math.inf(f32);
    var stops = self.stopsOf(line);
    while (true) {
        const k = stops.next() orelse line.glyph_end;
        const x = self.edge(line, k);
        const d = if (right) x - from else from - x;
        if (d > 0.01 and d < least) {
            least = d;
            best = if (k < line.glyph_end) self.glyphs.items[k].cluster else line.text_end;
        }
        if (k == line.glyph_end) return best;
    }
}

/// Whether byte `index` is on a line whose paragraph runs from right to left.
pub fn rtlAt(self: *const Layout, index: u32) bool {
    return self.lines.items.len > 0 and self.lines.items[self.rowOf(index)].rtl;
}

/// The highlight of text[start..end] as Chromium paints a selection: each line's part spans the
/// line box, hanging spaces included, plus a space's width for a selected line break.
/// `continues` says the selection goes on past this layout, selecting its last line break too.
/// Where directions mix, a line has a rectangle for each stretch that shows together.
pub fn selectionRects(self: *const Layout, start: u32, end: u32, continues: bool, out: *std.ArrayList(scene_mod.Bounds), gpa: std.mem.Allocator) !void {
    return self.selectionRectsAligned(start, end, continues, 0, .left, out, gpa);
}

/// As `selectionRects`, with lines where `indexAtAligned` has them.
pub fn selectionRectsAligned(self: *const Layout, start: u32, end: u32, continues: bool, width: f32, @"align": Align, out: *std.ArrayList(scene_mod.Bounds), gpa: std.mem.Allocator) !void {
    const len: u32 = @intCast(self.text.items.len);
    for (self.lines.items, 0..) |line, i| {
        if (start > line.text_end or end < line.text_start) continue;
        const last = i + 1 == self.lines.items.len;
        const hard = line.text_end < len and (self.text.items[line.text_end] == '\n' or self.text.items[line.text_end] == '\r');
        const newline = (hard and end > line.text_end) or (last and continues);
        const a = @max(start, line.text_start);
        const b = @min(end, line.text_end);
        const dx = shift(line, width, @"align");
        const space = if (newline) self.runs.items[self.runAt(line.text_end)].space else 0;
        if (self.levels.items.len == 0) {
            const x0 = self.xIn(line, a);
            const x1 = self.xIn(line, b) + space;
            if (x1 <= x0) continue;
            try out.append(gpa, .{ .x = x0 + dx, .y = line.top, .w = x1 - x0, .h = line.height });
            continue;
        }
        const from = out.items.len;
        for (self.glyphs.items[self.glyphFrom(line, a)..self.glyphFrom(line, b)]) |g| try addSpan(gpa, out, from, line, g.x + dx, g.advance);
        if (space > 0) {
            const x = self.edge(line, line.glyph_end) + dx;
            try addSpan(gpa, out, from, line, if (line.rtl) x - space else x, space);
        }
    }
}

/// Adds a stretch of `line` to those from `first` on, joining the ones it touches.
fn addSpan(gpa: std.mem.Allocator, out: *std.ArrayList(scene_mod.Bounds), first: usize, line: Line, x: f32, w: f32) !void {
    if (w <= 0) return;
    var x0 = x;
    var x1 = x + w;
    var i = first;
    while (i < out.items.len) {
        const r = out.items[i];
        if (r.x > x1 + 0.01 or r.x + r.w < x0 - 0.01) {
            i += 1;
            continue;
        }
        x0 = @min(x0, r.x);
        x1 = @max(x1, r.x + r.w);
        _ = out.swapRemove(i);
    }
    try out.append(gpa, .{ .x = x0, .y = line.top, .w = x1 - x0, .h = line.height });
}

/// The x of the cluster at `index` within `line`, or the end of its last glyph.
fn xIn(self: *const Layout, line: Line, index: u32) f32 {
    const glyphs = self.glyphs.items[line.glyph_start..line.glyph_end];
    for (glyphs) |g| {
        if (g.cluster >= index) return g.x;
    }
    return if (glyphs.len > 0) glyphs[glyphs.len - 1].x + glyphs[glyphs.len - 1].advance else 0;
}

/// The span run holding byte `index`, or the one before it, or the paragraph's.
fn runAt(self: *const Layout, index: u32) u32 {
    var found: u32 = 0;
    for (self.runs.items[1..], 1..) |r, i| {
        if (r.text_start >= r.text_end) continue;
        if (r.text_start > index) break;
        found = @intCast(i);
    }
    return found;
}

/// The word, run of spaces or punctuation mark around byte `index`, for double-click selection.
pub fn wordAt(self: *const Layout, index: u32) [2]u32 {
    return boundaries.wordAt(self.text.items, index);
}

/// Adds the glyphs to `scene` with the layout's top-left at `origin`, in each span's color or `color`.
pub fn draw(self: *const Layout, fonts: *Fonts, scene: *Scene, gpa: std.mem.Allocator, atlas: Atlas, origin: [2]f32, color: Color) !void {
    return self.drawAligned(fonts, scene, gpa, atlas, origin, color, 0, .left);
}

/// Colors for ranges of a text, asked for as its glyphs are drawn.
pub const Tints = struct {
    ctx: *const anyopaque,
    /// The color at a byte, null for the text's own, and the byte that holds up to.
    f: *const fn (ctx: *const anyopaque, index: u32) Tint,
    /// Added to a layout's bytes to ask with.
    base: u32 = 0,

    pub const Tint = struct { color: ?Color, until: u32 };
};

/// As `draw`, in the colors `tints` gives.
pub fn drawTinted(self: *const Layout, fonts: *Fonts, scene: *Scene, gpa: std.mem.Allocator, atlas: Atlas, origin: [2]f32, color: Color, width: f32, @"align": Align, tints: Tints) !void {
    return self.drawGlyphs(fonts, scene, gpa, atlas, origin, color, width, @"align", null, tints);
}

const Memo = struct {
    font: Fonts.FontId = undefined,
    id: u32 = 0,
    sub: u8 = 0,
    lum: u8 = 0,
    px: f32 = 0,
    set: bool = false,
    tile: ?Atlas.Tile = null,
};

/// As `draw`, with each line where `align` puts it in `width`, as `text-align` does.
pub fn drawAligned(self: *const Layout, fonts: *Fonts, scene: *Scene, gpa: std.mem.Allocator, atlas: Atlas, origin: [2]f32, color: Color, width: f32, @"align": Align) !void {
    return self.drawGlyphs(fonts, scene, gpa, atlas, origin, color, width, @"align", null, null);
}

/// A shadow of the text: its glyphs blurred by a Gaussian of `blur` / 2 and moved by
/// `offset`, all in `color`, as CSS `text-shadow` draws one.
pub const Shadow = struct { offset: [2]f32, blur: f32, color: Color };

/// Draws `shadow` of the text `drawAligned` would draw with the same arguments.
pub fn drawShadow(self: *const Layout, fonts: *Fonts, scene: *Scene, gpa: std.mem.Allocator, atlas: Atlas, origin: [2]f32, shadow: Shadow, width: f32, @"align": Align) !void {
    if (shadow.color.a <= 0) return;
    return self.drawGlyphs(fonts, scene, gpa, atlas, .{ origin[0] + shadow.offset[0], origin[1] + shadow.offset[1] }, shadow.color, width, @"align", shadow.blur, null);
}

fn drawGlyphs(self: *const Layout, fonts: *Fonts, scene: *Scene, gpa: std.mem.Allocator, atlas: Atlas, origin: [2]f32, color: Color, width: f32, @"align": Align, blur: ?f32, tints: ?Tints) !void {
    const s = self.scale;
    if (!(s > 0) or !std.math.isFinite(s)) return;
    // A blurred glyph reaches three sigmas past its own.
    const reach = if (blur) |b| 1.5 * b else 0;
    const sigma = if (blur) |b| b / 2 * s else 0;
    const device = scene.deviceOrigin();
    // The visible area in layout coordinates: lines and glyphs outside it are skipped before
    // their atlas lookups, which long clipped lines would spend most on.
    const vis = scene.visibleLocal() orelse return;
    var current: u32 = std.math.maxInt(u32);
    var run: Run = undefined;
    var fill = color;
    var lum: u8 = 0;
    var em: f32 = 0;
    // Recent lookups, as text repeats few glyphs many times; spaces stay null here too.
    var memo: [64]Memo = @splat(.{});
    // The bytes the tint asked for last holds for.
    var tinted: [2]u32 = .{ 0, 0 };
    for (self.lines.items) |line| {
        // A line's glyphs may reach past its box by about its height.
        const top = origin[1] + line.top;
        if (top + 2 * line.height + reach < vis.y or top - line.height - reach > vis.y + vis.h) continue;
        const dx = shift(line, width, @"align");
        for (self.glyphs.items[line.glyph_start..line.glyph_end]) |g| {
            if (tints) |t| {
                const at = t.base + g.cluster;
                if (at < tinted[0] or at >= tinted[1]) {
                    const got = t.f(t.ctx, at);
                    tinted = .{ at, @max(at + 1, got.until) };
                    fill = got.color orelse color;
                    lum = gamma.level(fill);
                    run = self.runs.items[g.run];
                    em = run.px / s;
                    current = g.run;
                }
            }
            if (g.run != current) {
                current = g.run;
                run = self.runs.items[g.run];
                fill = if (blur == null) run.color orelse color else color;
                lum = gamma.level(fill);
                em = run.px / s;
            }
            const lx = origin[0] + dx + g.x + g.offset[0];
            const ly = origin[1] + line.baseline + g.offset[1];
            // Glyphs overhang their advance by less than an em.
            if (lx + g.advance + em + reach < vis.x or lx - em - reach > vis.x + vis.w) continue;
            if (device) |d| {
                const x = d[0] + lx * s;
                const y = @round(d[1] + ly * s);
                if (!std.math.isFinite(x) or !std.math.isFinite(y)) continue;
                const q = @round(x * Fonts.subpixel_steps) / Fonts.subpixel_steps;
                const ix = @floor(q);
                const sub: u8 = @intFromFloat((q - ix) * Fonts.subpixel_steps);
                const slot = &memo[(g.id *% 7 +% sub *% 3 +% @backingInt(g.font)) & 63];
                const want: Memo = .{ .font = g.font, .id = g.id, .sub = sub, .px = run.px, .lum = lum, .set = true };
                if (!(slot.set and slot.font == want.font and slot.id == want.id and slot.sub == want.sub and slot.px == want.px and slot.lum == want.lum)) {
                    slot.* = want;
                    slot.tile = if (blur != null) try fonts.blurredGlyph(atlas, g.font, g.id, run.px, sub, sigma) else try fonts.glyph(atlas, g.font, g.id, run.px, sub, lum);
                }
                const tile = slot.tile orelse continue;
                if (tile.kind == .poly) try scene.addColorMask(gpa, .{ ix, y }, tile, fill.a) else try scene.addMask(gpa, .{ ix, y }, tile, fill);
            } else {
                const slot = &memo[(g.id *% 7 +% @backingInt(g.font)) & 63];
                const want: Memo = .{ .font = g.font, .id = g.id, .sub = 0, .px = run.px, .lum = lum, .set = true };
                if (!(slot.set and slot.font == want.font and slot.id == want.id and slot.sub == 0 and slot.px == want.px and slot.lum == want.lum)) {
                    slot.* = want;
                    slot.tile = if (blur != null) try fonts.blurredGlyph(atlas, g.font, g.id, run.px, 0, sigma) else try fonts.glyph(atlas, g.font, g.id, run.px, 0, lum);
                }
                const tile = slot.tile orelse continue;
                const bounds: scene_mod.Bounds = .{
                    .x = lx + @as(f32, @floatFromInt(tile.origin[0])) / s,
                    .y = ly + @as(f32, @floatFromInt(tile.origin[1])) / s,
                    .w = @as(f32, @floatFromInt(tile.size[0])) / s,
                    .h = @as(f32, @floatFromInt(tile.size[1])) / s,
                };
                if (tile.kind == .poly) try scene.addPolySprite(gpa, bounds, tile, .{ .opacity = fill.a }) else try scene.addMonoSprite(gpa, bounds, tile, fill);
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

test "pre-line keeps newlines and collapses the spaces around them" {
    var fonts, const font = try testFonts();
    defer fonts.deinit();
    var layout: Layout = .{};
    defer layout.deinit(testing.allocator);
    try layout.build(testing.allocator, &fonts, "one   two \n  three", .{ .font = font, .size = 16, .white_space = .pre_line }, .{ .width = 1000 });
    try testing.expectEqualStrings("one two\nthree", layout.text.items);
    try testing.expectEqual(@as(usize, 2), layout.lines.items.len);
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
    try testing.expectEqualStrings("\tb", layout.lineText(layout.lines.items[1]));

    try layout.build(testing.allocator, &fonts, "alpha beta gamma delta", .{ .font = font }, .{ .width = 60, .max_lines = 2, .ellipsis = true });
    try testing.expectEqual(@as(usize, 2), layout.lines.items.len);
    const last = layout.lines.items[1];
    try testing.expect(last.width <= 60);
    try testing.expectEqual(@as(u32, @intCast(layout.text.items.len)), layout.glyphs.items[last.glyph_end - 1].cluster);
}

test "pre keeps trailing spaces in the width; elsewhere they hang" {
    var fonts, const font = try testFonts();
    defer fonts.deinit();
    var layout: Layout = .{};
    defer layout.deinit(testing.allocator);
    try layout.build(testing.allocator, &fonts, "Go to", .{ .font = font, .size = 16 }, .{});
    const bare = layout.width;
    try layout.build(testing.allocator, &fonts, "Go to  ", .{ .font = font, .size = 16, .white_space = .nowrap }, .{});
    try testing.expectEqual(bare, layout.width);
    try layout.build(testing.allocator, &fonts, "Go to  ", .{ .font = font, .size = 16, .white_space = .pre }, .{});
    try testing.expect(layout.width > bare + 4);
}

test "Hebrew in English and English in Hebrew show in their own order" {
    var fonts, const font = try testFonts();
    defer fonts.deinit();
    fonts.use_system = false;
    var layout: Layout = .{};
    defer layout.deinit(testing.allocator);
    const gpa = testing.allocator;
    // Read: a b, three letters, c. Shown: the three from the last to the first.
    try layout.build(gpa, &fonts, "ab אבג c", .{ .font = font, .size = 20 }, .{});
    const g = layout.glyphs.items;
    try testing.expect(g[2].x < g[5].x and g[5].x < g[4].x and g[4].x < g[3].x and g[3].x < g[6].x);
    try testing.expectApproxEqAbs(layout.width, g[7].x + g[7].advance, 1e-3);
    try testing.expect(!layout.lines.items[0].rtl);
    // The caret stops at every place once, going right and coming back, and is found there.
    var at: u32 = 0;
    var x: f32 = -1;
    var n: usize = 0;
    while (true) {
        const now = layout.caret(at)[0];
        try testing.expect(now > x);
        try testing.expectEqual(at, layout.indexAt(now, 5));
        x = now;
        n += 1;
        const to = layout.beside(at, true) orelse break;
        try testing.expectEqual(at, layout.beside(to, false).?);
        at = to;
    }
    try testing.expectEqual(@as(usize, 9), n);
    try testing.expectEqual(@as(u32, @intCast(layout.text.items.len)), at);
    // From within English into Hebrew: a stretch of each.
    var rects: std.ArrayList(scene_mod.Bounds) = .empty;
    defer rects.deinit(gpa);
    try layout.selectionRects(1, 5, false, &rects, gpa);
    try testing.expectEqual(@as(usize, 2), rects.items.len);
    try testing.expectApproxEqAbs(g[3].x, rects.items[1].x, 1e-3);

    // A Hebrew paragraph starts at the right, its spaces hang at the left, and it goes there.
    try layout.build(gpa, &fonts, "אבג ab גג  דד", .{ .font = font, .size = 20 }, .{ .width = 90 });
    try testing.expect(layout.lines.items.len > 1);
    for (layout.lines.items) |line| {
        try testing.expect(line.rtl);
        const first = layout.glyphs.items[line.glyph_start];
        try testing.expectApproxEqAbs(line.width, first.x + first.advance, 1e-3);
        try testing.expectApproxEqAbs(200 - line.width, shift(line, 200, .start), 1e-3);
        try testing.expectEqual(@as(f32, 0), shift(line, 200, .end));
        try testing.expectApproxEqAbs(line.width, layout.caret(line.text_start)[0], 1e-3);
    }
    // Asked to run the other way, and with only an ellipsis' room.
    try layout.build(gpa, &fonts, "ab.", .{ .font = font, .size = 20, .direction = .rtl }, .{});
    try testing.expect(layout.glyphs.items[2].x < layout.glyphs.items[0].x);
    try layout.build(gpa, &fonts, "אבגדהוזחט", .{ .font = font, .size = 20 }, .{ .width = 60, .ellipsis = true });
    const all = layout.glyphs.items;
    try testing.expectEqual(@as(f32, 0), all[all.len - 1].x);
    try testing.expect(layout.width <= 60);
    // Each paragraph its own way.
    try layout.build(gpa, &fonts, "ab\nאב\n1", .{ .font = font, .white_space = .pre }, .{});
    try testing.expect(!layout.lines.items[0].rtl and layout.lines.items[1].rtl and !layout.lines.items[2].rtl);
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

test "spans inherit the paragraph style and collapse spaces across boundaries" {
    var fonts, const font = try testFonts();
    defer fonts.deinit();
    var layout: Layout = .{};
    defer layout.deinit(testing.allocator);
    try layout.buildSpans(testing.allocator, &fonts, &.{
        .{ .text = "  Hello " },
        .{ .text = " big ", .size = 28 },
        .{ .text = "world " },
    }, .{ .font = font, .size = 14 }, .{});
    try testing.expectEqualStrings("Hello big world", layout.text.items);
    try testing.expectEqual(@as(usize, 4), layout.runs.items.len);
    try testing.expectEqual(@as(f32, 14), layout.runs.items[1].px);
    try testing.expectEqual(@as(f32, 28), layout.runs.items[2].px);
    try testing.expectEqual(@as(u32, 6), layout.runs.items[2].text_start);
    try testing.expectEqual(@as(u32, 10), layout.runs.items[2].text_end);
    for (layout.glyphs.items) |g| {
        const r = layout.runs.items[g.run];
        try testing.expect(g.cluster >= r.text_start and g.cluster < r.text_end);
    }
}

test "a span's room pushes what follows, wraps with it, and stays at its ends" {
    var fonts, const font = try testFonts();
    defer fonts.deinit();
    var plain: Layout = .{};
    defer plain.deinit(testing.allocator);
    var roomy: Layout = .{};
    defer roomy.deinit(testing.allocator);
    const style: Style = .{ .font = font, .size = 16 };
    try plain.buildSpans(testing.allocator, &fonts, &.{ .{ .text = "a " }, .{ .text = "code here" }, .{ .text = " b" } }, style, .{});
    const spans = [_]Span{ .{ .text = "a " }, .{ .text = "code here", .room = .{ 7, 5 } }, .{ .text = " b" } };
    try roomy.buildSpans(testing.allocator, &fonts, &spans, style, .{});
    try testing.expectApproxEqAbs(plain.width + 12, roomy.width, 1e-3);
    // The span starts where it did, its text after the room.
    try testing.expectApproxEqAbs(plain.caret(2)[0], roomy.caret(2)[0], 1e-3);
    try testing.expectApproxEqAbs(plain.caret(3)[0] + 7, roomy.caret(3)[0], 1e-3);
    try testing.expectApproxEqAbs(plain.caret(12)[0] + 12, roomy.caret(12)[0], 1e-3);
    // What fits without it wraps with it, and the part on the second line starts it bare.
    const tight = plain.caret(6)[0] + 3;
    try plain.buildSpans(testing.allocator, &fonts, &.{ .{ .text = "a " }, .{ .text = "code here" }, .{ .text = " b" } }, style, .{ .width = tight });
    try testing.expectEqualStrings("a code ", plain.lineText(plain.lines.items[0]));
    try roomy.buildSpans(testing.allocator, &fonts, &spans, style, .{ .width = tight });
    try testing.expectEqualStrings("a ", roomy.lineText(roomy.lines.items[0]));
    try testing.expectEqualStrings("code ", roomy.lineText(roomy.lines.items[1]));
    try testing.expectEqual(@as(f32, 0), roomy.glyphs.items[roomy.lines.items[2].glyph_start].offset[0]);
}

test "spans in one font shape as one run" {
    var fonts, const font = try testFonts();
    defer fonts.deinit();
    var whole: Layout = .{};
    defer whole.deinit(testing.allocator);
    var split: Layout = .{};
    defer split.deinit(testing.allocator);
    const style: Style = .{ .font = font, .size = 16 };
    try whole.build(testing.allocator, &fonts, "AVATAR To", style, .{});
    try split.buildSpans(testing.allocator, &fonts, &.{
        .{ .text = "AV" },
        .{ .text = "ATAR T", .color = .hex("#ff0000") },
        .{ .text = "o" },
    }, style, .{});
    try testing.expectEqual(whole.glyphs.items.len, split.glyphs.items.len);
    for (whole.glyphs.items, split.glyphs.items) |a, b| try testing.expectEqual(a.x, b.x);
    try testing.expectEqual(@as(u32, 2), split.glyphs.items[2].run);
}

test "a larger span grows only its own line and wrapping crosses spans" {
    var fonts, const font = try testFonts();
    defer fonts.deinit();
    const bold = try fonts.font(fonts.family("Outfit").?, 700);
    var layout: Layout = .{};
    defer layout.deinit(testing.allocator);
    const style: Style = .{ .font = font, .size = 14, .line_height = .{ .factor = 1.5 } };
    try layout.buildSpans(testing.allocator, &fonts, &.{
        .{ .text = "Large " },
        .{ .text = "TITLE", .size = 32 },
        .{ .text = " then bold words that wrap onto two more lines", .font = bold },
    }, style, .{ .width = 160 });
    try testing.expect(layout.lines.items.len >= 3);
    const a = layout.lines.items[0];
    const b = layout.lines.items[1];
    try testing.expect(a.height > b.height);
    try testing.expectEqual(a.height, b.top);
    try testing.expectApproxEqAbs(@as(f32, 21), b.height, 1.0 / 64.0);
    try testing.expectEqual(@as(u32, 3), layout.glyphs.items[b.glyph_start].run);
    try testing.expectEqual(a.top + a.height + b.height, layout.lines.items[2].top);
}

test "characters a font lacks come from the fallback families" {
    var fonts, const font = try testFonts();
    defer fonts.deinit();
    fonts.use_system = false;
    const mono = try fonts.addFamily("JetBrains Mono", @import("bundled_fonts").jetbrains_mono);
    try fonts.setFallbacks(fonts.get(font).family, &.{.{ .family = mono }});
    var layout: Layout = .{};
    defer layout.deinit(testing.allocator);
    try layout.build(testing.allocator, &fonts, "a\u{2500}\u{2500}b", .{ .font = font }, .{});
    const g = layout.glyphs.items;
    try testing.expectEqual(@as(usize, 4), g.len);
    try testing.expectEqual(font, g[0].font);
    try testing.expect(g[1].font != font and g[1].id != 0);
    try testing.expectEqual(g[1].font, g[2].font);
    try testing.expectEqual(font, g[3].font);
    try testing.expectEqual(@as(u32, 7), g[3].cluster);
}

test "the system supplies characters no family has" {
    var fonts, const font = try testFonts();
    defer fonts.deinit();
    var layout: Layout = .{};
    defer layout.deinit(testing.allocator);
    try layout.build(testing.allocator, &fonts, "Zig \u{4E2D}\u{6587}", .{ .font = font, .size = 16 }, .{});
    const cjk = layout.glyphs.items[layout.glyphs.items.len - 1];
    if (cjk.font == font) return error.SkipZigTest;
    try testing.expect(cjk.id != 0);
    try testing.expectEqual(cjk.font, layout.glyphs.items[layout.glyphs.items.len - 2].font);
    try testing.expect(layout.lines.items[0].height >= 16);
}

test "the bundled Noto fonts cover what the system cannot" {
    var fonts, const font = try testFonts();
    defer fonts.deinit();
    fonts.use_system = false;
    const bundled = @import("bundled_fonts");
    const noto = try fonts.addFamily("Noto Sans", bundled.noto_sans);
    const symbols = try fonts.addFamily("Noto Sans Symbols 2", bundled.noto_sans_symbols2);
    try fonts.addLastResort(noto);
    try fonts.addLastResort(symbols);
    var layout: Layout = .{};
    defer layout.deinit(testing.allocator);
    try layout.build(testing.allocator, &fonts, "a\u{03BB}\u{2654}", .{ .font = font }, .{});
    const g = layout.glyphs.items;
    try testing.expectEqual(@as(usize, 3), g.len);
    try testing.expectEqual(noto, fonts.get(g[1].font).family);
    try testing.expectEqual(symbols, fonts.get(g[2].font).family);
    try testing.expect(g[1].id != 0 and g[2].id != 0);
}

test "emoji go to the color emoji font and draw in color" {
    var fonts, const font = try testFonts();
    defer fonts.deinit();
    var layout: Layout = .{};
    defer layout.deinit(testing.allocator);
    try layout.build(testing.allocator, &fonts, "ok \u{1F44D}\u{1F3FD} \u{2764}", .{ .font = font, .size = 20 }, .{});
    const g = layout.glyphs.items;
    const thumb = g[3];
    if (thumb.font == font) return error.SkipZigTest;
    try testing.expect(fonts.get(thumb.font).color);
    // The skin tone joins the thumb in one glyph. The plain heart is not an emoji sequence, so
    // the system's fallback picks its font: under fontconfig, as in Chromium on Linux, the color
    // font when no family has it; Windows and macOS pick a symbol font.
    try testing.expectEqual(@as(usize, 6), g.len);
    try testing.expectEqual(@as(u32, 11), g[4].cluster);
    try testing.expectEqual(font, g[4].font);
    if (@import("builtin").os.tag == .linux) try testing.expect(fonts.get(g[5].font).color);

    // A keycap is an emoji though it starts in ASCII; the digits beside it are not.
    try layout.build(testing.allocator, &fonts, "12\u{FE0F}\u{20E3}3", .{ .font = font, .size = 20 }, .{});
    const k = layout.glyphs.items;
    try testing.expectEqual(font, k[0].font);
    try testing.expect(fonts.get(k[1].font).color);
    try testing.expectEqual(font, k[k.len - 1].font);
}

test "empty layout indexAt and caret do not panic" {
    const layout: Layout = .{};
    try testing.expectEqual(@as(u32, 0), layout.indexAt(10, 10));
    try testing.expectEqual([2]f32{ 0, 0 }, layout.caret(0));
}

test "ellipsis falls back when primary font lacks U+2026" {
    var fonts = try Fonts.init(testing.allocator);
    defer fonts.deinit();
    fonts.use_system = false;
    const bundled = @import("bundled_fonts");
    const colr = try fonts.addFamily("COLRv1", bundled.colrv1_test);
    const outfit = try fonts.addFamily("Outfit", bundled.outfit);
    try fonts.setFallbacks(colr, &.{.{ .family = outfit }});
    const colr_font = try fonts.font(colr, 400);
    const outfit_font = try fonts.font(outfit, 400);
    try testing.expect(!fonts.has(colr_font, 0x2026));
    var layout: Layout = .{};
    defer layout.deinit(testing.allocator);
    try layout.build(testing.allocator, &fonts, "0123456789", .{ .font = colr_font, .size = 20 }, .{ .width = 40, .max_lines = 1, .ellipsis = true });
    const last = layout.glyphs.items[layout.glyphs.items.len - 1];
    try testing.expectEqual(outfit_font, last.font);
    try testing.expect(last.id != 0);
}

test "wordAt splits Unicode punctuation and non-ASCII spaces cleanly" {
    var layout: Layout = .{};
    defer layout.deinit(testing.allocator);
    try layout.text.appendSlice(testing.allocator, "\u{201C}hello\u{201D} alpha\u{2014}beta \u{300C}\u{65E5}\u{672C}\u{8A9E}\u{300D} a\u{00A0}\u{00A0}b");
    const s = layout.text.items;
    const hello = layout.wordAt(4);
    try testing.expectEqualStrings("hello", s[hello[0]..hello[1]]);
    const lquote = layout.wordAt(0);
    try testing.expectEqualStrings("\u{201C}", s[lquote[0]..lquote[1]]);
    const alpha_pos: u32 = @intCast(std.mem.indexOf(u8, s, "alpha").?);
    const alpha = layout.wordAt(alpha_pos + 5);
    try testing.expectEqualStrings("alpha", s[alpha[0]..alpha[1]]);
    const cjk_pos: u32 = @intCast(std.mem.indexOf(u8, s, "\u{65E5}").?);
    const cjk = layout.wordAt(cjk_pos);
    try testing.expectEqualStrings("\u{65E5}\u{672C}\u{8A9E}", s[cjk[0]..cjk[1]]);
    const nbsp_pos: u32 = @intCast(std.mem.indexOf(u8, s, "\u{00A0}\u{00A0}").?);
    const before_nbsp = layout.wordAt(nbsp_pos);
    try testing.expectEqualStrings("a", s[before_nbsp[0]..before_nbsp[1]]);
    const nbsp = layout.wordAt(nbsp_pos + 2);
    try testing.expectEqualStrings("\u{00A0}\u{00A0}", s[nbsp[0]..nbsp[1]]);
}

test "a long line clipped to a window looks up only the glyphs that can show" {
    var fonts, const font = try testFonts();
    defer fonts.deinit();
    var layout: Layout = .{};
    defer layout.deinit(testing.allocator);
    const text = comptime blk: {
        var t: []const u8 = "";
        for (0..20) |_| t = t ++ "0123456789";
        break :blk t;
    };
    try layout.build(testing.allocator, &fonts, text, .{ .font = font, .size = 16 }, .{});
    const Counting = struct {
        gets: u32 = 0,
        fn atlas(self: *@This()) Atlas {
            return .{ .ptr = self, .vtable = &.{ .get = get, .insert = insert } };
        }
        fn get(ptr: *anyopaque, key: Atlas.Key) ?Atlas.Tile {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.gets += 1;
            return .{ .kind = key.kind, .texture = 0, .uv = .{ 0, 0, 0, 0 }, .size = .{ 8, 12 }, .origin = .{ 0, -12 } };
        }
        fn insert(_: *anyopaque, key: Atlas.Key, _: Atlas.Bitmap) Atlas.Error!Atlas.Tile {
            return .{ .kind = key.kind, .texture = 0, .uv = .{ 0, 0, 0, 0 }, .size = .{ 8, 12 }, .origin = .{ 0, -12 } };
        }
    };
    var counting: Counting = .{};
    var scene: Scene = .{};
    defer scene.deinit(testing.allocator);
    try scene.pushClip(testing.allocator, .{ .x = 100, .y = 0, .w = 40, .h = 30 }, .{});
    try layout.draw(&fonts, &scene, testing.allocator, counting.atlas(), .{ 0, 0 }, .hex("#000000"));
    scene.popClip();
    // Every glyph that reaches into the window is still drawn.
    var reaching: u32 = 0;
    for (layout.glyphs.items) |g| {
        if (g.x + g.advance > 100 and g.x < 140) reaching += 1;
    }
    try testing.expect(scene.mono_sprites.items.len >= reaching);
    try testing.expect(counting.gets < 20);
    try testing.expect(layout.glyphs.items.len == 200);
}

test "a tab goes to the next stop, eight spaces apart, on whichever line it is" {
    const gpa = testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const font = try fonts.font(try fonts.addFamily("Outfit", @import("bundled_fonts").outfit), 400);
    var l: Layout = .{};
    defer l.deinit(gpa);
    const style: Style = .{ .font = font, .size = 16, .white_space = .pre };
    try l.build(gpa, &fonts, " ", style, .{});
    const stop = 8 * l.width;
    try l.build(gpa, &fonts, "a\tb\n\t\tc\td", style, .{});
    try testing.expectEqualStrings("a\tb\n\t\tc\td", l.text.items);
    try testing.expectApproxEqAbs(stop, l.caret(2)[0], 0.01);
    try testing.expectApproxEqAbs(stop, l.caret(5)[0], 0.01);
    try testing.expectApproxEqAbs(2 * stop, l.caret(6)[0], 0.01);
    try testing.expectApproxEqAbs(3 * stop, l.caret(8)[0], 0.01);
    // Its own width, highlighted and pointed at by halves.
    try testing.expectEqual(@as(u32, 4), l.indexAt(stop * 0.4, l.lines.items[1].top + 1));
    try testing.expectEqual(@as(u32, 5), l.indexAt(stop * 0.6, l.lines.items[1].top + 1));

    var narrow = style;
    narrow.tab_size = 2;
    try l.build(gpa, &fonts, "\tb", narrow, .{});
    try testing.expectApproxEqAbs(stop / 4, l.caret(1)[0], 0.01);

    // Wrapped, a line's stops count from its own start.
    const wraps: Style = .{ .font = font, .size = 16, .white_space = .pre_wrap };
    try l.build(gpa, &fonts, "some words go here and on\ty", wraps, .{ .width = stop * 4 });
    const last = l.lines.items[l.lines.items.len - 1];
    const y = l.caret(@intCast(l.text.items.len - 1));
    try testing.expect(l.lines.items.len > 1);
    try testing.expectEqual(last.top, y[1]);
    try testing.expectApproxEqAbs(@as(f32, 0), @mod(y[0] + 0.01, stop), 0.02);
    for (l.lines.items) |line| try testing.expect(line.width <= stop * 4 + 0.01);
}
