//! Upper and lower case for `text-transform`: the scripts that have case, letter by letter. A
//! letter keeps its length in UTF-8, so places in the text stay places in the original; the
//! few whose other case is longer or shorter stay as they are.

const std = @import("std");
const utf8 = @import("core").utf8;

pub fn upper(c: u21) u21 {
    return switch (c) {
        'a'...'z', 0xE0...0xF6, 0xF8...0xFE, 0x3B1...0x3C1, 0x3C3...0x3CB, 0x430...0x44F => c - 32,
        0xB5 => 0x39C,
        0xFF => 0x178,
        0x3AC => 0x386,
        0x3AD...0x3AF => c - 37,
        0x3C2 => 0x3A3,
        0x3CC => 0x38C,
        0x3CD, 0x3CE => c - 63,
        0x450...0x45F => c - 80,
        0x4CF => 0x4C0,
        0x561...0x586 => c - 48,
        else => switch (pairing(c)) {
            .none => c,
            .even_upper => c & ~@as(u21, 1),
            .odd_upper => if (c % 2 == 0) c - 1 else c,
        },
    };
}

pub fn lower(c: u21) u21 {
    return switch (c) {
        'A'...'Z', 0xC0...0xD6, 0xD8...0xDE, 0x391...0x3A1, 0x3A3...0x3AB, 0x410...0x42F => c + 32,
        0x178 => 0xFF,
        0x386 => 0x3AC,
        0x388...0x38A => c + 37,
        0x38C => 0x3CC,
        0x38E, 0x38F => c + 63,
        0x400...0x40F => c + 80,
        0x4C0 => 0x4CF,
        0x531...0x556 => c + 48,
        else => switch (pairing(c)) {
            .none => c,
            .even_upper => c | 1,
            .odd_upper => if (c % 2 == 1) c + 1 else c,
        },
    };
}

/// Blocks that hold each letter's two cases side by side.
fn pairing(c: u21) enum { none, even_upper, odd_upper } {
    return switch (c) {
        0x100...0x12F, 0x132...0x137, 0x14A...0x177, 0x460...0x481, 0x48A...0x4BF, 0x4D0...0x52F, 0x1E00...0x1E95, 0x1EA0...0x1EFF => .even_upper,
        0x139...0x148, 0x179...0x17E, 0x4C1...0x4CE => .odd_upper,
        else => .none,
    };
}

pub const Case = enum { upper, lower, capitalize };

/// Changes the case of text that comes in pieces, a word going on from one to the next.
pub const Caser = struct {
    case: Case,
    in_word: bool = false,

    /// `src` in the caser's case, from `arena`.
    pub fn apply(self: *Caser, arena: std.mem.Allocator, src: []const u8) error{OutOfMemory}![]const u8 {
        const out = try arena.dupe(u8, src);
        var i: usize = 0;
        while (i < src.len) {
            const c = utf8.whole(src, i) orelse {
                i += 1;
                continue;
            };
            const cp = c.cp;
            const n = c.len;
            const to = switch (self.case) {
                .upper => upper(cp),
                .lower => lower(cp),
                .capitalize => if (self.in_word) cp else upper(cp),
            };
            if (cp == 0xDF and self.case == .upper) {
                @memcpy(out[i..][0..2], "SS");
            } else if (to != cp) _ = std.unicode.utf8Encode(to, out[i..][0..n]) catch unreachable;
            // An apostrophe inside a word does not end it.
            self.in_word = letter(cp) or self.in_word and (cp == '\'' or cp == 0x2019);
            i += n;
        }
        return out;
    }
};

fn letter(c: u21) bool {
    if (c < 0x80) return std.ascii.isAlphanumeric(@intCast(c));
    // Past the Latin-1 signs, and not the general punctuation and symbols.
    return c >= 0xC0 and c != 0xD7 and c != 0xF7 and !(c >= 0x2000 and c < 0x2C00) and !(c >= 0x3000 and c < 0x3005) or c == 0xAA or c == 0xB5 or c == 0xBA;
}

test "letters change case in every script that has it, at the same length" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const eql = std.testing.expectEqualStrings;
    var up: Caser = .{ .case = .upper };
    try eql("STRASSE NAÏVE ŻÓŁĆ ΆΣΣ ПРИВЕТ Ё", try up.apply(a, "straße naïve żółć άσς привет ё"));
    var low: Caser = .{ .case = .lower };
    try eql("naïve żółć привет ё", try low.apply(a, "NAÏVE ŻÓŁĆ ПРИВЕТ Ё"));
    for (0x80..0x2000) |c| {
        const cp: u21 = @intCast(c);
        for ([_]u21{ upper(cp), lower(cp) }) |to| {
            try std.testing.expectEqual(try std.unicode.utf8CodepointSequenceLength(cp), try std.unicode.utf8CodepointSequenceLength(to));
        }
        try std.testing.expectEqual(upper(cp), upper(upper(cp)));
    }
}

test "a word is capitalized once, across pieces and apostrophes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var c: Caser = .{ .case = .capitalize };
    try std.testing.expectEqualStrings("Naïve Don't 'Élan' ", try c.apply(a, "naïve don't 'élan' "));
    try std.testing.expectEqualStrings("Half", try c.apply(a, "half"));
    try std.testing.expectEqualStrings("way There", try c.apply(a, "way there"));
}

test "damaged text keeps its bytes" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var c: Caser = .{ .case = .upper };
    try std.testing.expectEqualStrings("AB \xff\xfe CD \xe2\x82 EF \xf0\x9f", try c.apply(arena.allocator(), "ab \xff\xfe cd \xe2\x82 ef \xf0\x9f"));
}
