//! Where characters and words start and end in UTF-8 text, for carets and selection. A
//! character is what a reader sees as one: a base with its combining marks, variation
//! selectors and emoji modifiers, an emoji ZWJ sequence, a flag's pair of regional
//! indicators, or CR LF.

const std = @import("std");
const unicode_data = @import("unicode_data.zig");

pub const Codepoint = struct { cp: u21, next: u32 };

pub fn codepointAt(text: []const u8, pos: u32) Codepoint {
    const n: u32 = @min(std.unicode.utf8ByteSequenceLength(text[pos]) catch 1, @as(u32, @intCast(text.len - pos)));
    const cp = std.unicode.utf8Decode(text[pos..][0..n]) catch 0xFFFD;
    return .{ .cp = cp, .next = pos + n };
}

/// The start of the codepoint before `pos`.
pub fn prevCodepoint(text: []const u8, pos: u32) u32 {
    var p = pos - 1;
    while (p > 0 and text[p] & 0xC0 == 0x80) p -= 1;
    return p;
}

const zwj = 0x200D;

fn extends(cp: u21) bool {
    return switch (unicode_data.lineBreak(cp)) {
        .cm, .zwj, .em => true,
        else => false,
    };
}

/// The end of the character starting at `pos`.
pub fn nextChar(text: []const u8, pos: u32) u32 {
    if (pos >= text.len) return @intCast(text.len);
    const first = codepointAt(text, pos);
    var end = first.next;
    if (first.cp == '\r') return if (end < text.len and text[end] == '\n') end + 1 else end;
    if (first.cp == '\n') return end;
    var prev = first.cp;
    var pair = unicode_data.lineBreak(first.cp) == .ri;
    while (end < text.len) {
        const c = codepointAt(text, end);
        if (extends(c.cp) or prev == zwj or (pair and unicode_data.lineBreak(c.cp) == .ri)) {
            if (unicode_data.lineBreak(c.cp) == .ri) pair = false;
            prev = c.cp;
            end = c.next;
        } else break;
    }
    return end;
}

/// The start of the character that ends at `pos`.
pub fn prevChar(text: []const u8, pos: u32) u32 {
    if (pos == 0) return 0;
    // Characters never span a line break, so counting from the line's start is exact.
    var at: u32 = if (std.mem.lastIndexOfScalar(u8, text[0 .. pos - 1], '\n')) |nl| @intCast(nl + 1) else 0;
    while (true) {
        const next = nextChar(text, at);
        if (next >= pos) return at;
        at = next;
    }
}

pub const WordClass = enum { word, space, punct };

pub fn wordClass(cp: u21) WordClass {
    switch (cp) {
        ' ', '\t', '\n', '\r', 0x00A0, 0x1680, 0x2000...0x200A, 0x202F, 0x205F, 0x3000 => return .space,
        else => {},
    }
    if (cp < 0x80) {
        const ch: u8 = @intCast(cp);
        return if (std.ascii.isAlphanumeric(ch) or ch == '_') .word else .punct;
    }
    if (unicode_data.in(&unicode_data.emoji, cp) or unicode_data.in(&unicode_data.extended_pictographic, cp)) return .punct;
    return switch (unicode_data.lineBreak(cp)) {
        .op, .cl, .cp, .ex, .qu, .b2, .in, .is, .sy, .po, .pr, .hy, .ba, .bb => .punct,
        else => .word,
    };
}

fn classAt(text: []const u8, pos: u32) WordClass {
    return wordClass(codepointAt(text, pos).cp);
}

/// The word, run of spaces or punctuation mark around byte `index`, for double-click selection.
pub fn wordAt(text: []const u8, index: u32) [2]u32 {
    if (text.len == 0) return .{ 0, 0 };
    var i = @min(index, @as(u32, @intCast(text.len - 1)));
    while (i > 0 and text[i] & 0xC0 == 0x80) i -= 1;
    // At the end of a word, select that word rather than what follows.
    if (index >= text.len) {
        i = prevCodepoint(text, @intCast(text.len));
    } else if (i > 0 and classAt(text, i) != .word) {
        const prev = prevCodepoint(text, i);
        if (classAt(text, prev) == .word) i = prev;
    }
    const cur = codepointAt(text, i);
    const class = wordClass(cur.cp);
    if (class == .punct) return .{ i, cur.next };
    var a = i;
    while (a > 0) {
        const prev = prevCodepoint(text, a);
        if (classAt(text, prev) != class) break;
        a = prev;
    }
    var b = cur.next;
    while (b < text.len) {
        const next_cp = codepointAt(text, b);
        if (wordClass(next_cp.cp) != class) break;
        b = next_cp.next;
    }
    return .{ a, b };
}

/// The end of the word at or after `pos`, past any spaces before it, as Ctrl+Right moves on
/// Linux and macOS. A run of punctuation counts as a word.
pub fn nextWordEnd(text: []const u8, pos: u32) u32 {
    var i = pos;
    while (i < text.len and classAt(text, i) == .space) i = codepointAt(text, i).next;
    if (i >= text.len) return @intCast(text.len);
    const class = classAt(text, i);
    while (i < text.len and classAt(text, i) == class) i = codepointAt(text, i).next;
    return i;
}

/// The start of the word at or before `pos`, past any spaces after it, as Ctrl+Left moves.
pub fn prevWordStart(text: []const u8, pos: u32) u32 {
    var i = pos;
    while (i > 0 and classAt(text, prevCodepoint(text, i)) == .space) i = prevCodepoint(text, i);
    if (i == 0) return 0;
    const class = classAt(text, prevCodepoint(text, i));
    while (i > 0 and classAt(text, prevCodepoint(text, i)) == class) i = prevCodepoint(text, i);
    return i;
}

const testing = std.testing;

test "a character holds its marks, ZWJ sequences, modifiers and flag pairs" {
    // e + combining acute, then b.
    const accent = "e\u{301}b";
    try testing.expectEqual(@as(u32, 3), nextChar(accent, 0));
    try testing.expectEqual(@as(u32, 0), prevChar(accent, 3));
    // Family: man ZWJ woman ZWJ girl, one character.
    const family = "\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}x";
    try testing.expectEqual(@as(u32, family.len - 1), nextChar(family, 0));
    try testing.expectEqual(@as(u32, 0), prevChar(family, family.len - 1));
    // Thumbs up, medium skin tone.
    try testing.expectEqual(@as(u32, 8), nextChar("\u{1F44D}\u{1F3FD}", 0));
    // Two flags: each a pair of regional indicators.
    const flags = "\u{1F1EF}\u{1F1F5}\u{1F1FA}\u{1F1F8}";
    try testing.expectEqual(@as(u32, 8), nextChar(flags, 0));
    try testing.expectEqual(@as(u32, 8), prevChar(flags, 16));
    try testing.expectEqual(@as(u32, 2), nextChar("\r\nx", 0));
    try testing.expectEqual(@as(u32, 4), prevChar("ab\nc", 4) + 1);
}

test "words: Ctrl+Left and Ctrl+Right stop at word starts and ends" {
    const s = "hello,  big world";
    try testing.expectEqual(@as(u32, 5), nextWordEnd(s, 0));
    try testing.expectEqual(@as(u32, 6), nextWordEnd(s, 5));
    try testing.expectEqual(@as(u32, 11), nextWordEnd(s, 6));
    try testing.expectEqual(@as(u32, 12), prevWordStart(s, 17));
    try testing.expectEqual(@as(u32, 8), prevWordStart(s, 12));
    try testing.expectEqual(@as(u32, 5), prevWordStart(s, 8));
    try testing.expectEqual([2]u32{ 8, 11 }, wordAt(s, 9));
}
