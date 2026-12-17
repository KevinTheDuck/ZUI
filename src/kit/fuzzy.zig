//! Fuzzy matching, as command palettes and file finders do: a query matches a text whose
//! characters it has in order, ignoring case and spaces; letters at word starts and letters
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
    /// The byte offset in the text of each query character matched, in order.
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
    var q: [max_query]u8 = undefined;
    var n: usize = 0;
    for (query) |c| {
        if (c == ' ') continue;
        if (n == max_query) break;
        q[n] = std.ascii.toLower(c);
        n += 1;
    }
    if (n == 0) return .{ .score = 0, .positions = positions[0..0] };
    const t = text[0..@min(text.len, max_text)];
    if (t.len < n) return null;

    // score[j]: the best score with the query so far ending at text byte j. from[i][j]: where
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
            if (std.ascii.toLower(c) != q[i] or j + (n - i) > t.len) continue;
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
        positions[i] = j;
        if (i > 0) j = from[i][j];
    }
    return .{ .score = score, .positions = positions[0..n] };
}

fn bonus(t: []const u8, j: usize) i32 {
    if (j == 0) return start_bonus;
    const p = t[j - 1];
    if (p == ' ' or p == '_' or p == '-' or p == ':' or p == '/' or p == '.' or p == '(') return word_bonus;
    if (std.ascii.isLower(p) and std.ascii.isUpper(t[j])) return camel_bonus;
    return 0;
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
