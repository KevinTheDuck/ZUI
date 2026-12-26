//! Characters no font of the app has, which the browser draws from the user's own fonts: Chinese,
//! Japanese, Korean and emoji with nothing downloaded. A glyph is a character as the user sees it,
//! or a whole word of a script whose letters join, since the browser gives no parts of one.

const std = @import("std");
const boundaries = @import("../../boundaries.zig");
const unicode = @import("../../unicode_data.zig");
const Layout = @import("../../Layout.zig");

const Drawn = @This();

/// How the page draws, in `fonts.js`.
const page = struct {
    /// Writes the text's advance and its font's ascent and descent, at `em` pixels.
    extern "zui" fn glyph_measure(text: [*]const u8, len: usize, how: u32, em: f32, to: *[3]f32) void;
    /// Draws the text `shift` pixels to the right; writes its width and height, and where its top
    /// left is from the pen. False when it shows nothing.
    extern "zui" fn glyph_draw(text: [*]const u8, len: usize, how: u32, px: f32, shift: f32, to: *[4]i32) bool;
    /// What was drawn last: how much of each pixel is covered, or colors times their alpha.
    extern "zui" fn glyph_pixels(to: [*]u8, how: u32) void;
};

/// The text of each glyph, by its id.
glyphs: std.StringArrayHashMapUnmanaged(void) = .empty,

pub const How = packed struct(u32) { weight: u16, italic: bool = false, color: bool = false, _: u14 = 0 };

/// Font units in an em.
pub const upem = 1000;

pub fn deinit(self: *Drawn, gpa: std.mem.Allocator) void {
    for (self.glyphs.keys()) |k| gpa.free(k);
    self.glyphs.deinit(gpa);
}

/// Advance, ascent and descent in font units; null where there is no page to draw.
pub fn measure(text: []const u8, how: How) ?[3]f32 {
    var to: [3]f32 = @splat(0);
    page.glyph_measure(text.ptr, text.len, @bitCast(how), upem, &to);
    return if (to[1] > 0) to else null;
}

/// Whether `cp` is a character fonts have.
pub fn has(cp: u21) bool {
    return cp >= 0xa0 and switch (unicode.script(cp)) {
        .unknown => false,
        else => true,
    };
}

pub fn idOf(self: *Drawn, gpa: std.mem.Allocator, text: []const u8) error{OutOfMemory}!u32 {
    const got = try self.glyphs.getOrPut(gpa, text);
    if (!got.found_existing) {
        errdefer _ = self.glyphs.pop();
        got.key_ptr.* = try gpa.dupe(u8, text);
    }
    return @intCast(got.index);
}

/// Where the glyph that starts at `start` ends, `end` at most.
pub fn glyphEnd(text: []const u8, start: u32, end: u32) u32 {
    var at = @min(end, boundaries.nextChar(text, start));
    if (!Layout.joins(unicode.script(boundaries.codepointAt(text, start).cp))) return at;
    while (at < end) : (at = @min(end, boundaries.nextChar(text, at))) {
        const s = unicode.script(boundaries.codepointAt(text, at).cp);
        if (!Layout.joins(s) and s != .inherited) break;
    }
    return at;
}

pub const Picture = struct { width: u32, height: u32, pixels: []u8, origin: [2]i32 };

/// The glyph's coverage, or its colors, owned by the caller; null when it shows nothing.
pub fn draw(self: *const Drawn, gpa: std.mem.Allocator, id: u32, how: How, px: f32, shift: f32) error{OutOfMemory}!?Picture {
    const text = self.glyphs.keys()[id];
    var to: [4]i32 = undefined;
    if (!page.glyph_draw(text.ptr, text.len, @bitCast(how), px, shift, &to)) return null;
    const w: u32 = @intCast(to[0]);
    const h: u32 = @intCast(to[1]);
    const pixels = try gpa.alloc(u8, @as(usize, w) * h * @as(usize, if (how.color) 4 else 1));
    page.glyph_pixels(pixels.ptr, @bitCast(how));
    return .{ .width = w, .height = h, .pixels = pixels, .origin = .{ to[2], to[3] } };
}

test "a glyph is a character, or a word whose letters join" {
    const s = "\u{65e5}\u{672c} \u{645}\u{631}\u{62d}\u{628}\u{627}, \u{1f44d}\u{1f3fd}";
    try std.testing.expectEqual(3, glyphEnd(s, 0, @intCast(s.len)));
    try std.testing.expectEqual(17, glyphEnd(s, 7, @intCast(s.len)));
    try std.testing.expectEqual(s.len, glyphEnd(s, 19, @intCast(s.len)));
    try std.testing.expect(has(0x65e5) and !has(0xe000) and !has('a'));
}

test "the same text has the same id" {
    const gpa = std.testing.allocator;
    var d: Drawn = .{};
    defer d.deinit(gpa);
    const a = try d.idOf(gpa, "\u{65e5}");
    try std.testing.expect(try d.idOf(gpa, "\u{672c}") != a);
    try std.testing.expectEqual(a, try d.idOf(gpa, "\u{65e5}"));
}
