//! Fuzzy matching, as command palettes and file finders do: a query matches a text whose
//! characters it has in order, ignoring case (of Latin, Greek and Cyrillic) and spaces; letters at word starts and letters
//! in a run score higher, gaps lower. The best alignment wins, and its positions are given for
//! highlighting.
//!
//!   var at: [fuzzy.max_query]u16 = undefined;
//!   if (fuzzy.match("tgth", "Toggle theme", &at)) |m| ... m.score, m.positions ...

const std = @import("std");

/// Query characters past this many are not matched.
pub const max_query = 32;
/// Text past this many bytes is not searched.
pub const max_text = 256;

pub const Match = struct {
    score: i32,
    /// The byte offset in the text of each query character matched, in order, where it starts.
    positions: []const u16,
};

const per_char = 16;
const start_bonus = 10;
const word_bonus = 8;
const camel_bonus = 6;
const run_bonus = 8;
const gap_cost = 6;
const none = std.math.minInt(i32) / 2;

/// Whether `query` matches `text`, and how well; `positions` gets where it does.
pub fn match(query: []const u8, text: []const u8, positions: *[max_query]u16) ?Match {
    var q: [max_query]u21 = undefined;
    var n: usize = 0;
    var chars: Chars = .{ .s = query };
    while (chars.next()) |c| {
        if (c.char == ' ') continue;
        if (n == max_query) break;
        q[n] = lower(c.char);
        n += 1;
    }
    if (n == 0) return .{ .score = 0, .positions = positions[0..0] };
    // The text by character, and where each starts.
    var letters: [max_text]u21 = undefined;
    var starts: [max_text]u16 = undefined;
    var len: usize = 0;
    chars = .{ .s = text[0..@min(text.len, max_text)] };
    while (chars.next()) |c| : (len += 1) {
        letters[len] = c.char;
        starts[len] = @intCast(c.at);
    }
    const t = letters[0..len];
    if (t.len < n) return null;

    // score[j]: the best score with the query so far ending at character j. from[i][j]: where
    // the character before ended for that score.
    var prev: [max_text]i32 = undefined;
    var cur: [max_text]i32 = undefined;
    var from: [max_query][max_text]u16 = undefined;
    for (0..n) |i| {
        // The best of prev[k] + k for k <= j - 2, for a gap's cost: gap_cost and its length,
        // j - k - 1.
        var best_gap: i32 = none;
        var best_k: u16 = 0;
        for (t, 0..) |c, j| {
            if (i > 0 and j >= 2 and prev[j - 2] != none and prev[j - 2] + @as(i32, @intCast(j - 2)) > best_gap) {
                best_gap = prev[j - 2] + @as(i32, @intCast(j - 2));
                best_k = @intCast(j - 2);
            }
            cur[j] = none;
            if (lower(c) != q[i] or j + (n - i) > t.len) continue;
            const here = per_char + bonus(t, j);
            if (i == 0) {
                // Starting later costs a little, up to a point.
                cur[j] = here - @as(i32, @intCast(@min(j, 3)));
                continue;
            }
            if (j == 0) continue;
            if (prev[j - 1] != none) {
                cur[j] = prev[j - 1] + here + run_bonus;
                from[i][j] = @intCast(j - 1);
            }
            if (best_gap != none) {
                const s = best_gap - @as(i32, @intCast(j)) + 1 - gap_cost + here;
                if (s > cur[j]) {
                    cur[j] = s;
                    from[i][j] = best_k;
                }
            }
        }
        @memcpy(prev[0..t.len], cur[0..t.len]);
    }
    var end: usize = 0;
    var score: i32 = none;
    for (prev[0..t.len], 0..) |s, j| if (s > score) {
        score = s;
        end = j;
    };
    if (score == none) return null;
    var i = n;
    var j: u16 = @intCast(end);
    while (i > 0) {
        i -= 1;
        positions[i] = starts[j];
        if (i > 0) j = from[i][j];
    }
    return .{ .score = score, .positions = positions[0..n] };
}

/// The characters of a text; each byte that is no part of one stands alone.
const Chars = struct {
    s: []const u8,
    i: usize = 0,

    fn next(self: *Chars) ?struct { char: u21, at: usize } {
        if (self.i >= self.s.len) return null;
        const at = self.i;
        const rest = self.s[at..];
        const n = std.unicode.utf8ByteSequenceLength(rest[0]) catch 1;
        if (n <= rest.len) if (std.unicode.utf8Decode(rest[0..n])) |c| {
            self.i += n;
            return .{ .char = c, .at = at };
        } else |_| {};
        self.i += 1;
        // Past Unicode's last, so it matches no character.
        return .{ .char = @as(u21, 0x110000) + rest[0], .at = at };
    }
};

/// The small letter of a capital, in the alphabets that have them side by side.
fn lower(c: u21) u21 {
    return switch (c) {
        'A'...'Z', 0xc0...0xd6, 0xd8...0xde, 0x391...0x3a1, 0x3a3...0x3ab, 0x410...0x42f => c + 32,
        0x400...0x40f => c + 80,
        // Pairs, the capital even: Latin Extended-A, Cyrillic and Vietnamese.
        0x100...0x12f, 0x132...0x137, 0x14a...0x177, 0x460...0x481, 0x48a...0x4bf, 0x4d0...0x52f, 0x1e00...0x1e95, 0x1ea0...0x1eff => c | 1,
        // Pairs, the capital odd.
        0x139...0x148, 0x179...0x17e => c + (c & 1),
        0x178 => 0xff,
        else => c,
    };
}

fn isUpper(c: u21) bool {
    return lower(c) != c;
}

fn bonus(t: []const u21, j: usize) i32 {
    if (j == 0) return start_bonus;
    const p = t[j - 1];
    if (p == ' ' or p == '_' or p == '-' or p == ':' or p == '/' or p == '.' or p == '(') return word_bonus;
    if (!isUpper(p) and isLetter(p) and isUpper(t[j])) return camel_bonus;
    return 0;
}

fn isLetter(c: u21) bool {
    return c >= 'a' and c <= 'z' or c >= 0xdf and c < 0x110000;
}

const testing = std.testing;

fn scoreOf(q: []const u8, t: []const u8) ?i32 {
    var at: [max_query]u16 = undefined;
    return if (match(q, t, &at)) |m| m.score else null;
}

test "a query matches the characters it has in order, ignoring case and spaces" {
    var at: [max_query]u16 = undefined;
    const m = match("tog th", "Toggle theme", &at).?;
    try testing.expectEqualSlices(u16, &.{ 0, 1, 2, 7, 8 }, m.positions);
    try testing.expectEqual(null, scoreOf("tt x", "Toggle theme"));
    try testing.expectEqual(null, scoreOf("emeht", "Toggle theme"));
    try testing.expectEqual(@as(?i32, 0), scoreOf("", "anything"));
}

test "word starts, runs and early matches score higher, and the best alignment wins" {
    // "tt" takes both word starts, not the t's inside a word.
    var at: [max_query]u16 = undefined;
    try testing.expectEqualSlices(u16, &.{ 0, 7 }, match("tt", "Toggle theme", &at).?.positions);
    try testing.expect(scoreOf("sv", "Split vertically").? > scoreOf("sv", "Close saved").?);
    try testing.expect(scoreOf("theme", "Toggle theme").? > scoreOf("theme", "The menu editor").?);
    try testing.expect(scoreOf("open", "Open file").? > scoreOf("open", "Reopen closed tab").?);
    try testing.expect(scoreOf("gs", "goToSymbol").? > scoreOf("gs", "gauss").?);
    // A run reached through a gap is still found: the best "file" is the word, not the f, i,
    // l and e spread before it.
    try testing.expectEqualSlices(u16, &.{ 10, 11, 12, 13 }, match("file", "frill the file", &at).?.positions);
}

test "characters match whole, in any case, and bytes that are none match only themselves" {
    var at: [max_query]u16 = undefined;
    // é and è share their first byte: neither matches the other's.
    try testing.expectEqual(null, scoreOf("é", "très"));
    try testing.expectEqualSlices(u16, &.{ 0, 2 }, match("ÉC", "école", &at).?.positions);
    try testing.expectEqualSlices(u16, &.{ 0, 15 }, match("оф", "Открыть файл", &at).?.positions);
    // One character scores as one, however many bytes it takes.
    try testing.expectEqual(scoreOf("a", "a"), scoreOf("ж", "ж"));
    // More characters than it matches: the rest are not cut inside one.
    const long: [40][2]u8 = @splat("é".*);
    try testing.expectEqual(@as(usize, max_query), match(@ptrCast(&long), @ptrCast(&long), &at).?.positions.len);
    try testing.expectEqual(null, scoreOf("\xc3", "é"));
    try testing.expectEqualSlices(u16, &.{1}, match("b", "\xffb", &at).?.positions);
}
