//! Text that may not be valid UTF-8: a file in another encoding, a name cut at a byte count.
//! Each byte that is no part of a character reads as U+FFFD, as HarfBuzz reads it, so places
//! in the text agree between every module that walks it.

const std = @import("std");

pub const replacement = 0xFFFD;

pub const Char = struct { cp: u21, len: u32 };

/// The character at byte `i` of `s`.
pub fn at(s: []const u8, i: usize) Char {
    const b = s[i];
    if (b < 0x80) return .{ .cp = b, .len = 1 };
    return whole(s, i) orelse .{ .cp = replacement, .len = 1 };
}

/// The character at byte `i`, or null when the bytes there are none.
pub fn whole(s: []const u8, i: usize) ?Char {
    const n = std.unicode.utf8ByteSequenceLength(s[i]) catch return null;
    if (n > s.len - i) return null;
    return .{ .cp = std.unicode.utf8Decode(s[i..][0..n]) catch return null, .len = n };
}

/// The last character of `s`, which is not empty.
pub fn last(s: []const u8) Char {
    var i = s.len - 1;
    while (i > 0 and s.len - i < 4 and s[i] & 0xC0 == 0x80) i -= 1;
    if (whole(s, i)) |c| if (i + c.len == s.len) return c;
    return at(s, s.len - 1);
}

/// `i`, or the start of the character it falls inside.
pub fn floor(s: []const u8, i: usize) usize {
    if (i >= s.len) return s.len;
    var k = i;
    while (k > 0 and i - k < 3 and s[k] & 0xC0 == 0x80) k -= 1;
    if (k < i) if (whole(s, k)) |c| if (k + c.len > i) return k;
    return i;
}

/// `s` with U+FFFD for what is not UTF-8, or null when all of it is.
pub fn repaired(gpa: std.mem.Allocator, s: []const u8) error{OutOfMemory}!?[]u8 {
    if (std.unicode.utf8ValidateSlice(s)) return null;
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) {
        const c = at(s, i);
        n += if (c.cp == replacement) 3 else c.len;
        i += c.len;
    }
    const out = try gpa.alloc(u8, n);
    n = 0;
    i = 0;
    while (i < s.len) {
        const c = at(s, i);
        const piece = if (c.cp == replacement) "\u{FFFD}" else s[i..][0..c.len];
        @memcpy(out[n..][0..piece.len], piece);
        n += piece.len;
        i += c.len;
    }
    return out;
}

test "damaged text reads as replacement characters, whole text as itself" {
    const t = std.testing;
    const cases = [_][2][]const u8{
        .{ "日本語"[0..8], "日本\u{FFFD}\u{FFFD}" },
        .{ "caf\xe9 au lait", "caf\u{FFFD} au lait" },
        .{ "\xf0\x9f", "\u{FFFD}\u{FFFD}" },
        .{ "a\x80b\xc0\xafc", "a\u{FFFD}b\u{FFFD}\u{FFFD}c" },
        .{ "\xed\xa0\x80", "\u{FFFD}\u{FFFD}\u{FFFD}" },
    };
    for (cases) |c| {
        const got = (try repaired(t.allocator, c[0])).?;
        defer t.allocator.free(got);
        try t.expectEqualStrings(c[1], got);
    }
    try t.expectEqual(@as(?[]u8, null), try repaired(t.allocator, "é 日本 👋 \u{FFFD}"));
}

test "characters by their last byte, and places inside them" {
    const t = std.testing;
    try t.expectEqual(@as(u21, '語'), last("日本語").cp);
    try t.expectEqual(@as(u21, replacement), last("日本語"[0..8]).cp);
    try t.expectEqual(@as(u21, replacement), last("a\x80").cp);
    try t.expectEqual(@as(u21, 'a'), last("a").cp);
    try t.expectEqual(@as(usize, 3), floor("日本", 5));
    try t.expectEqual(@as(usize, 3), floor("日本", 3));
    try t.expectEqual(@as(usize, 2), floor("a\x80\x80", 2));
    try t.expectEqual(@as(usize, 6), floor("日本", 99));
}
