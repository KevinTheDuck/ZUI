//! Where characters and words start and end in UTF-8 text, for carets and selection. A
//! character is what a reader sees as one: a base with its combining marks, variation
//! selectors and emoji modifiers, an emoji ZWJ sequence, a flag's pair of regional
//! indicators, or CR LF.

const std = @import("std");
const unicode_data = @import("unicode_data.zig");

pub const Codepoint = struct { cp: u21, next: u32 };

pub fn codepointAt(text: []const u8, pos: u32) Codepoint {
    const n: u32 = @min(std.unicode.utf8ByteSequenceLength(text[pos]) catch 1, @as(u32, @intCast(text.len - pos)));
    // A byte that starts no codepoint stands alone, whatever follows it.
    const cp = std.unicode.utf8Decode(text[pos..][0..n]) catch return .{ .cp = 0xFFFD, .next = pos + 1 };
    return .{ .cp = cp, .next = pos + n };
}

/// The start of the codepoint before `pos`.
pub fn prevCodepoint(text: []const u8, pos: u32) u32 {
    var p = pos - 1;
    while (p > 0 and text[p] & 0xC0 == 0x80) p -= 1;
    return p;
}

const zwj = 0x200D;

/// Whether a ZWJ before `cp` joins it to what came before: emoji only.
fn joins(cp: u21) bool {
    return unicode_data.in(&unicode_data.extended_pictographic, cp);
}

/// Whether a character may go on into the codepoint at `at`, which needs what is before it to
/// say.
fn mayContinue(text: []const u8, at: u32) bool {
    const cp = codepointAt(text, at).cp;
    if (extends(cp) or unicode_data.lineBreak(cp) == .ri) return true;
    const before = codepointAt(text, prevCodepoint(text, at)).cp;
    return cp == '\n' and before == '\r' or before == zwj and joins(cp);
}

fn extends(cp: u21) bool {
    // Controls class as marks for line breaking, but are characters of their own.
    if (cp < 0x20 or cp >= 0x7F and cp < 0xA0) return false;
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
    if (first.cp == '\n' or first.cp < 0x20) return end;
    var prev = first.cp;
    var pair = unicode_data.lineBreak(first.cp) == .ri;
    while (end < text.len) {
        const c = codepointAt(text, end);
        if (extends(c.cp) or (prev == zwj and joins(c.cp)) or (pair and unicode_data.lineBreak(c.cp) == .ri)) {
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
    // From the nearest place before it where a character surely starts.
    var at = prevCodepoint(text, pos);
    while (at > 0 and mayContinue(text, at)) at = prevCodepoint(text, at);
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
    const len: u32 = @intCast(text.len);
    var i = @min(index, len - 1);
    while (i > 0 and text[i] & 0xC0 == 0x80) i -= 1;
    i = prevChar(text, codepointAt(text, i).next);
    // At the end of a word, select that word rather than what follows.
    if (index >= len) {
        i = prevChar(text, len);
    } else if (i > 0 and classAt(text, i) != .word) {
        const prev = prevChar(text, i);
        if (classAt(text, prev) == .word) i = prev;
    }
    const class = classAt(text, i);
    var a = i;
    var b = nextChar(text, i);
    if (class == .punct) return .{ a, b };
    while (a > 0) {
        const prev = prevChar(text, a);
        if (classAt(text, prev) != class) break;
        a = prev;
    }
    while (b < len and classAt(text, b) == class) b = nextChar(text, b);
    return .{ a, b };
}

/// The end of the word at or after `pos`, past any spaces before it, as Ctrl+Right moves on
/// Linux and macOS. A run of punctuation counts as a word.
pub fn nextWordEnd(text: []const u8, pos: u32) u32 {
    var i = pos;
    while (i < text.len and classAt(text, i) == .space) i = nextChar(text, i);
    if (i >= text.len) return @intCast(text.len);
    const class = classAt(text, i);
    while (i < text.len and classAt(text, i) == class) i = nextChar(text, i);
    return i;
}

/// The start of the word at or before `pos`, past any spaces after it, as Ctrl+Left moves.
pub fn prevWordStart(text: []const u8, pos: u32) u32 {
    var i = pos;
    while (i > 0 and classAt(text, prevChar(text, i)) == .space) i = prevChar(text, i);
    if (i == 0) return 0;
    const class = classAt(text, prevChar(text, i));
    while (i > 0) {
        const prev = prevChar(text, i);
        if (classAt(text, prev) != class) break;
        i = prev;
    }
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

test "a ZWJ joins emoji only, and words take whole characters" {
    try testing.expectEqual(@as(u32, 4), nextChar("a\u{200D}\nb", 0));
    try testing.expectEqual(@as(u32, 4), nextChar("a\u{200D}b", 0));
    try testing.expectEqual(@as(u32, 1), nextChar("a\x01", 0));
    const s = "hi \u{1F44D}\u{1F3FD} \u{2764}\u{FE0F} yo";
    try testing.expectEqual([2]u32{ 3, 11 }, wordAt(s, 3));
    try testing.expectEqual([2]u32{ 3, 11 }, wordAt(s, 7));
    try testing.expectEqual(@as(u32, 11), nextWordEnd(s, 2));
    try testing.expectEqual(@as(u32, 12), prevWordStart(s, 19));
    try testing.expectEqual(@as(u32, 3), prevWordStart(s, 12));
}

test "going back over characters matches going forward, in any text" {
    const s = "a\r\nb e\u{301}\u{302} \u{1F1EF}\u{1F1F5}\u{1F1FA}\u{1F1F8}\u{1F1E9} \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}\u{200D}x \xff\x80 \xe2ab";
    var starts: [64]u32 = undefined;
    var n: usize = 0;
    var at: u32 = 0;
    while (at < s.len) : (at = nextChar(s, at)) {
        starts[n] = at;
        n += 1;
    }
    var back: u32 = s.len;
    while (back > 0) {
        n -= 1;
        back = prevChar(s, back);
        try testing.expectEqual(starts[n], back);
    }
    try testing.expectEqual(@as(usize, 0), n);
}
