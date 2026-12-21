//! SVG images with text, drawn with the text made into glyph outlines, made once per image.

const std = @import("std");
const scene = @import("scene");
const text = @import("text");
const style = @import("style");
const Frame = @import("Frame.zig");

const Env = Frame.Env;

/// Images with outlined text kept before all are made again: a page has few, and each holds
/// its glyph outlines.
const max_images = 256;

pub const SvgText = struct {
    doc: *const scene.Svg,
    arena: std.heap.ArenaAllocator,
    /// Of the image's text parts, so an image made again where one was is not taken for it.
    hash: u64,
};

/// `c`, or a copy whose SVG backgrounds have their text as outlines, which the scene draws.
pub fn svgTextIn(self: *Frame, c: *const style.Computed, env: *const Env) error{OutOfMemory}!*const style.Computed {
    const has = for (c.background) |f| {
        if (f == .svg and f.svg.hasText()) break true;
    } else false;
    if (!has) return c;
    const out = try env.arena.create(style.Computed);
    out.* = c.*;
    const bg = try env.arena.dupe(style.Computed.Fill, c.background);
    for (bg) |*f| if (f.* == .svg and f.svg.hasText()) {
        f.* = .{ .svg = try svgWithText(self, f.svg, env) };
    };
    out.background = bg;
    return out;
}

/// `doc` with each text part's glyphs as its path data, made once.
pub fn svgWithText(self: *Frame, doc: *const scene.Svg, env: *const Env) error{OutOfMemory}!*const scene.Svg {
    var h = std.hash.Wyhash.init(0);
    for (doc.parts) |part| if (part.text) |t| {
        const m = t.transform;
        h.update(std.mem.asBytes(&[_]f32{ t.x orelse std.math.nan(f32), t.y orelse std.math.nan(f32), t.dx, t.dy, t.size, @floatFromInt(t.weight), m.a, m.b, m.c, m.d, m.tx, m.ty }));
        h.update(&.{ @backingInt(t.anchor), @backingInt(t.baseline), @intFromBool(t.italic), @intFromBool(t.first) });
        h.update(t.content);
        h.update(t.family);
    };
    const hash = h.final();
    if (self.svg_text.getPtr(doc)) |e| {
        if (e.hash == hash) return e.doc;
        e.arena.deinit();
        _ = self.svg_text.remove(doc);
    }

    var arena: std.heap.ArenaAllocator = .init(self.gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const parts = try a.dupe(scene.Svg.Part, doc.parts);
    var set: text.Layout = .{};
    defer set.deinit(self.gpa);
    // Runs set one after another; a chunk, from a run that says where it starts to the next,
    // is aligned as a whole by its first run's anchor.
    var pen: [2]f32 = .{ 0, 0 };
    var i: usize = 0;
    while (i < parts.len) {
        const first = parts[i].text orelse {
            i += 1;
            continue;
        };
        var j = i + 1;
        while (j < parts.len) : (j += 1) {
            const t = parts[j].text orelse break;
            if (t.first or t.x != null) break;
        }
        if (first.first) pen = .{ 0, 0 };
        const widths = try a.alloc(f32, j - i);
        var total: f32 = 0;
        for (parts[i..j], widths) |part, *w| {
            w.* = runWidth(env, part.text.?, &set) catch 0;
            total += part.text.?.dx + w.*;
        }
        const shift: f32 = switch (first.anchor) {
            .start => 0,
            .middle => total / 2,
            .end => total,
        };
        for (parts[i..j], widths) |*part, w| {
            const t = part.text.?;
            part.text = null;
            pen = .{ (t.x orelse pen[0]) + t.dx, (t.y orelse pen[1]) + t.dy };
            var d: std.ArrayList(u8) = .empty;
            textOutlines(env, t, .{ pen[0] - shift, pen[1] }, &set, a, &d) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                // Text that cannot be set draws nothing, as a glyph that cannot is left out.
                else => d.clearRetainingCapacity(),
            };
            const m = t.transform;
            const moved = m.a != 1 or m.b != 0 or m.c != 0 or m.d != 1 or m.tx != 0 or m.ty != 0;
            part.d = if (moved and d.items.len > 0) try scene.svg.transformPath(a, d.items, m) else d.items;
            pen[0] += w;
        }
        i = j;
    }
    const out = try a.create(scene.Svg);
    out.* = doc.*;
    out.parts = parts;
    try self.svg_text.put(self.gpa, doc, .{ .doc = out, .arena = arena, .hash = hash });
    return out;
}

/// Sets `t` in `set`.
fn setRun(env: *const Env, t: scene.Svg.Text, set: *text.Layout) !void {
    var names: [8][]const u8 = undefined;
    var n: usize = 0;
    var it = std.mem.splitScalar(u8, t.family, ',');
    while (it.next()) |raw| {
        const name = std.mem.trim(u8, raw, " \t'\"");
        if (name.len > 0 and n < names.len) {
            names[n] = name;
            n += 1;
        }
    }
    const fam = try env.fonts.resolveFamily(names[0..n], t.weight, env.default_family);
    const font = try env.fonts.fontStyled(fam, t.weight, if (t.italic) .italic else .normal);
    try set.build(env.gpa, env.fonts, t.content, .{ .font = font, .size = t.size, .white_space = .pre }, .{});
}

fn runWidth(env: *const Env, t: scene.Svg.Text, set: *text.Layout) !f32 {
    try setRun(env, t, set);
    return if (set.lines.items.len > 0) set.lines.items[0].width else 0;
}

/// The outlines of SVG text `t`'s glyphs, starting at `at` on the line its baseline gives.
pub fn textOutlines(env: *const Env, t: scene.Svg.Text, at: [2]f32, set: *text.Layout, a: std.mem.Allocator, d: *std.ArrayList(u8)) !void {
    try setRun(env, t, set);
    if (set.lines.items.len == 0) return;
    const line = set.lines.items[0];
    const ascent = line.baseline - line.top;
    const descent = line.height - line.baseline;
    const y = at[1] + switch (t.baseline) {
        .alphabetic => 0,
        .central => (ascent - descent) / 2,
        .middle => t.size * 0.25,
        .hanging => ascent * 0.8,
        .top => ascent,
        .bottom => -descent,
    };
    for (set.glyphs.items[line.glyph_start..line.glyph_end]) |g| {
        try env.fonts.outlinePath(a, g.font, g.id, t.size, .{ at[0] + g.x + g.offset[0], y + g.offset[1] }, d);
    }
}

/// Images made at run time come and go: past a few hundred, start over. Before a paint, which
/// may draw several of them at once.
pub fn trimSvgText(self: *Frame) void {
    if (self.svg_text.count() >= max_images) dropSvgText(self);
}

pub fn dropSvgText(self: *Frame) void {
    var it = self.svg_text.valueIterator();
    while (it.next()) |e| e.arena.deinit();
    self.svg_text.clearRetainingCapacity();
}
