//! Line break opportunities: the pair rules of UAX #14 that matter for Latin, Greek, Cyrillic,
//! CJK ideographs and code, with classes from character ranges instead of the full table.

const std = @import("std");

pub const Break = struct {
    /// Byte offset where the next line may start.
    index: u32,
    mandatory: bool,
};

const Class = enum { al, nu, sp, bk, zw, gl, hy, ba, b2, id, cl, op, sy };

fn classOf(cp: u21) Class {
    return switch (cp) {
        ' ', '\t' => .sp,
        '\n', '\r', 0x0B, 0x0C, 0x85, 0x2028, 0x2029 => .bk,
        0x200B => .zw,
        0x00A0, 0x2011, 0x202F, 0x2060, 0xFEFF => .gl,
        '-' => .hy,
        0x00AD, 0x2010, 0x2012, 0x2013, '|' => .ba,
        0x2014 => .b2,
        '0'...'9' => .nu,
        ')', ']', '}', ',', '.', ';', ':', '!', '?', 0x3001, 0x3002, 0xFF0C, 0xFF0E, 0xFF09 => .cl,
        '(', '[', '{', 0xFF08 => .op,
        '/' => .sy,
        0x2E80...0x2FFF, 0x3003...0x9FFF, 0xAC00...0xD7AF, 0xF900...0xFAFF, 0xFF01...0xFF07, 0xFF0A...0xFF0B, 0xFF0D, 0xFF0F...0xFFEF, 0x1F300...0x1FAFF, 0x20000...0x3FFFF => .id,
        else => .al,
    };
}

/// Appends the opportunities in `text`, in order. The end of the text is not included.
pub fn find(gpa: std.mem.Allocator, text: []const u8, out: *std.ArrayList(Break)) !void {
    var it = (std.unicode.Utf8View.init(text) catch return).iterator();
    var prev: ?Class = null;
    // The class before any spaces, for rules of the form `X SP* ×`.
    var before_spaces: Class = .al;
    var pos: u32 = 0;
    while (it.nextCodepoint()) |cp| {
        const len: u32 = std.unicode.utf8CodepointSequenceLength(cp) catch 1;
        const cur = classOf(cp);
        if (prev) |a| {
            if (allowed(a, before_spaces, cur)) |mandatory| try out.append(gpa, .{ .index = pos, .mandatory = mandatory });
            if (a != .sp) before_spaces = a;
        }
        // CR LF is one break.
        prev = if (cp == '\r' and pos + 1 < text.len and text[pos + 1] == '\n') .gl else cur;
        pos += len;
    }
    if (prev == .bk) try out.append(gpa, .{ .index = pos, .mandatory = true });
}

/// Null when no break may come between `a` and `b`, else whether it is mandatory.
fn allowed(a: Class, before_spaces: Class, b: Class) ?bool {
    if (a == .bk) return true;
    if (b == .sp or b == .bk or b == .zw) return null;
    if (a == .zw) return false;
    if (a == .gl or b == .gl) return null;
    if (b == .cl or b == .sy or b == .hy or b == .ba) return null;
    if (a == .op or (a == .sp and before_spaces == .op)) return null;
    if (a == .sp) return false;
    if ((a == .hy or a == .sy) and b == .nu) return null;
    if (a == .hy or a == .ba or a == .sy) return false;
    if (a == .b2 or b == .b2) return if (a == b) null else false;
    if (a == .id or b == .id) return false;
    return null;
}

fn indices(text: []const u8) ![]const u32 {
    const S = struct {
        var buf: [32]u32 = undefined;
    };
    var list: std.ArrayList(Break) = .empty;
    defer list.deinit(std.testing.allocator);
    try find(std.testing.allocator, text, &list);
    for (list.items, 0..) |br, i| S.buf[i] = br.index;
    return S.buf[0..list.items.len];
}

test "breaks after spaces, hyphens and slashes but not before punctuation" {
    try std.testing.expectEqualSlices(u32, &.{ 7, 14 }, try indices("Hello, world! Again"));
    try std.testing.expectEqualSlices(u32, &.{ 5, 10, 12 }, try indices("well-made a/b"));
    try std.testing.expectEqualSlices(u32, &.{}, try indices("(x) 1-2"[0..3]));
    try std.testing.expectEqualSlices(u32, &.{4}, try indices("1-2 x"));
}

test "newlines are mandatory and CJK breaks between ideographs" {
    var list: std.ArrayList(Break) = .empty;
    defer list.deinit(std.testing.allocator);
    try find(std.testing.allocator, "a\r\nb\n", &list);
    try std.testing.expectEqualSlices(Break, &.{ .{ .index = 3, .mandatory = true }, .{ .index = 5, .mandatory = true } }, list.items);
    try std.testing.expectEqualSlices(u32, &.{ 3, 6 }, try indices("中文字"));
}
