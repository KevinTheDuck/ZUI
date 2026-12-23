//! Emoji presentation sequences, as Chromium's emoji segmenter finds them: characters drawn as
//! emoji by default or with VS16, flags, keycaps, skin tone and tag sequences, and ZWJ sequences
//! joining them. These go to the color emoji font before the text's own fonts.

const std = @import("std");
const utf8 = @import("core").utf8;
const data = @import("unicode_data.zig");

const vs15 = 0xFE0E;
const vs16 = 0xFE0F;
const zwj = 0x200D;
const keycap = 0x20E3;
const tag_end = 0xE007F;

fn isRegional(cp: u21) bool {
    return cp >= 0x1F1E6 and cp <= 0x1F1FF;
}

fn isModifier(cp: u21) bool {
    return cp >= 0x1F3FB and cp <= 0x1F3FF;
}

fn isTag(cp: u21) bool {
    return cp >= 0xE0020 and cp <= 0xE007E;
}

const Reader = struct {
    text: []const u8,
    i: usize,

    fn peek(r: Reader) ?u21 {
        if (r.i >= r.text.len) return null;
        return utf8.at(r.text, r.i).cp;
    }

    fn next(r: *Reader) void {
        r.i += utf8.at(r.text, r.i).len;
    }

    fn take(r: *Reader, cp: u21) bool {
        if (r.peek() != cp) return false;
        r.next();
        return true;
    }
};

/// The end of the emoji sequence starting at byte `start`, or null when the text there is not
/// drawn as an emoji.
pub fn sequenceEnd(text: []const u8, start: usize) ?usize {
    var r: Reader = .{ .text = text, .i = start };
    if (!element(&r, true)) return null;
    while (r.peek() == zwj) {
        var after = r;
        after.next();
        if (!element(&after, false)) break;
        r = after;
    }
    return r.i;
}

/// One emoji: as the first of a sequence it must be drawn as an emoji; after a ZWJ any
/// pictographic character joins.
fn element(r: *Reader, first: bool) bool {
    const cp = r.peek() orelse return false;
    if (isRegional(cp)) {
        r.next();
        if (r.peek()) |b| {
            if (isRegional(b)) r.next();
        }
        return true;
    }
    if (cp == '#' or cp == '*' or (cp >= '0' and cp <= '9')) {
        var k = r.*;
        k.next();
        _ = k.take(vs16);
        if (!k.take(keycap)) return false;
        r.* = k;
        return true;
    }
    if (!data.in(&data.emoji, cp) and !data.in(&data.extended_pictographic, cp)) return false;
    r.next();
    if (r.peek() == vs15) return false;
    const selected = r.take(vs16);
    const modified = data.in(&data.emoji_modifier_base, cp) and r.peek() != null and isModifier(r.peek().?);
    if (modified) r.next();
    if (first and !selected and !modified and !data.in(&data.emoji_presentation, cp)) return false;
    var tagged = false;
    while (r.peek()) |t| {
        if (!isTag(t)) break;
        r.next();
        tagged = true;
    }
    if (tagged) _ = r.take(tag_end);
    return true;
}

test "finds emoji sequences and leaves text presentation alone" {
    const t = std.testing;
    try t.expectEqual(@as(?usize, 4), sequenceEnd("\u{1F600}a", 0));
    try t.expectEqual(@as(?usize, null), sequenceEnd("\u{2764}", 0));
    try t.expectEqual(@as(?usize, 6), sequenceEnd("\u{2764}\u{FE0F}", 0));
    try t.expectEqual(@as(?usize, null), sequenceEnd("\u{1F600}\u{FE0E}", 0));
    try t.expectEqual(@as(?usize, 8), sequenceEnd("\u{1F1EF}\u{1F1F5}", 0));
    try t.expectEqual(@as(?usize, 7), sequenceEnd("1\u{FE0F}\u{20E3}", 0));
    try t.expectEqual(@as(?usize, null), sequenceEnd("12", 0));
    try t.expectEqual(@as(?usize, 8), sequenceEnd("\u{1F44D}\u{1F3FD}", 0));
    // Family: man, ZWJ, woman, ZWJ, girl.
    try t.expectEqual(@as(?usize, 18), sequenceEnd("\u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467}", 0));
    try t.expectEqual(@as(?usize, null), sequenceEnd("a", 0));
}

test "text cut inside a character holds no emoji" {
    for (1..4) |n| try std.testing.expectEqual(@as(?usize, null), sequenceEnd("\u{1F44B}"[0..n], 0));
    try std.testing.expectEqual(@as(?usize, 4), sequenceEnd("\u{1F44B}\u{200D}\u{1F44B}"[0..9], 0));
}
