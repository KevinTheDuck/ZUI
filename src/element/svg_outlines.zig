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
        h.update(std.mem.asBytes(&[_]f32{ t.x, t.y, t.size, @floatFromInt(t.weight), @floatFromInt(@backingInt(t.anchor)) }));
        h.update(t.content);
        h.update(t.family);
    };
    const hash = h.final();
    if (self.svg_text.getPtr(doc)) |e| {
        if (e.hash == hash) return e.doc;
        e.arena.deinit();
        _ = self.svg_text.remove(doc);
    }
    // Images made at run time come and go: past a few hundred, start over.
    if (self.svg_text.count() >= max_images) dropSvgText(self);

    var arena: std.heap.ArenaAllocator = .init(self.gpa);
    errdefer arena.deinit();
    const a = arena.allocator();
    const parts = try a.dupe(scene.Svg.Part, doc.parts);
    var set: text.Layout = .{};
    defer set.deinit(self.gpa);
    for (parts) |*part| {
        const t = part.text orelse continue;
        part.text = null;
        var d: std.ArrayList(u8) = .empty;
        textOutlines(env, t, &set, a, &d) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            // Text that cannot be set draws nothing, as a glyph that cannot is left out.
            else => d.clearRetainingCapacity(),
        };
        part.d = d.items;
    }
    const out = try a.create(scene.Svg);
    out.* = doc.*;
    out.parts = parts;
    try self.svg_text.put(self.gpa, doc, .{ .doc = out, .arena = arena, .hash = hash });
    return out;
}

/// The outlines of SVG text `t`'s glyphs, set on its baseline from its anchor.
pub fn textOutlines(env: *const Env, t: scene.Svg.Text, set: *text.Layout, a: std.mem.Allocator, d: *std.ArrayList(u8)) !void {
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
    const font = try env.fonts.fontStyled(fam, t.weight, .normal);
    try set.build(env.gpa, env.fonts, t.content, .{ .font = font, .size = t.size }, .{});
    if (set.lines.items.len == 0) return;
    const line = set.lines.items[0];
    const shift: f32 = switch (t.anchor) {
        .start => 0,
        .middle => line.width / 2,
        .end => line.width,
    };
    for (set.glyphs.items[line.glyph_start..line.glyph_end]) |g| {
        try env.fonts.outlinePath(a, g.font, g.id, t.size, .{ t.x - shift + g.x + g.offset[0], t.y + g.offset[1] }, d);
    }
}

pub fn dropSvgText(self: *Frame) void {
    var it = self.svg_text.valueIterator();
    while (it.next()) |e| e.arena.deinit();
    self.svg_text.clearRetainingCapacity();
}
