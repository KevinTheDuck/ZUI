//! Which way text runs: the Unicode bidirectional algorithm (UAX #9), which gives each character
//! a level, even from left to right and odd from right to left, so that Hebrew or Arabic with
//! Latin and numbers in it reads in the right order.

const std = @import("std");
const utf8 = @import("core").utf8;
const data = @import("unicode_data.zig");

const Class = data.BidiClass;

/// Which way a paragraph runs: `auto` as its first letter does.
pub const Direction = enum { auto, ltr, rtl };

const max_depth = 125;

/// Whether `text` has nothing that runs from right to left or changes direction, as most text.
pub fn plain(text: []const u8) bool {
    var i: usize = 0;
    while (i < text.len) {
        // The first such character is U+0590, whose first byte is 0xD6.
        if (text[i] < 0xD6) {
            i += 1;
            continue;
        }
        const c = utf8.at(text, i);
        i += c.len;
        switch (c.cp) {
            0x590...0x8FF, 0x200F, 0x202A...0x202E, 0x2066...0x2069, 0xFB1D...0xFDFF, 0xFE70...0xFEFE, 0x10800...0x10FFF, 0x1E800...0x1EFFF => return false,
            else => {},
        }
    }
    return true;
}

/// Whether a character at the end of a line goes where the paragraph ends, whatever is
/// before it (rule L1).
pub fn trails(cp: u21) bool {
    return switch (data.bidi_class(cp)) {
        .white_space, .segment_separator, .paragraph_separator => true,
        else => |c| isolates(c) or c == .pop_directional_isolate or removed(c),
    };
}

/// The level of the paragraph `text` starts with: 0 or 1.
pub fn baseOf(text: []const u8, direction: Direction) u8 {
    if (direction != .auto) return @intFromBool(direction == .rtl);
    var depth: usize = 0;
    var i: usize = 0;
    while (i < text.len) {
        const c = utf8.at(text, i);
        i += c.len;
        switch (data.bidi_class(c.cp)) {
            .paragraph_separator => break,
            .left_to_right_isolate, .right_to_left_isolate, .first_strong_isolate => depth += 1,
            .pop_directional_isolate => depth -|= 1,
            .left_to_right => if (depth == 0) return 0,
            .right_to_left, .arabic_letter => if (depth == 0) return 1,
            else => {},
        }
    }
    return 0;
}

/// Whether a paragraph ends at `cp`.
pub fn parts(cp: u21) bool {
    return data.bidi_class(cp) == .paragraph_separator;
}

/// Writes the level of each byte of `text` to `out`, which is as long. Its paragraphs, apart
/// at line breaks, each run as `direction` says. The spaces a line ends with after wrapping
/// are for the caller to set (`trails`).
pub fn levels(gpa: std.mem.Allocator, text: []const u8, direction: Direction, out: []u8) error{OutOfMemory}!void {
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var units: std.ArrayList(Unit) = .empty;
    try units.ensureTotalCapacity(arena, text.len);
    var i: usize = 0;
    while (i < text.len) {
        const c = utf8.at(text, i);
        const class = data.bidi_class(c.cp);
        units.appendAssumeCapacity(.{ .at = @intCast(i), .cp = c.cp, .was = class, .class = class });
        i += c.len;
    }
    var from: usize = 0;
    for (units.items, 0..) |u, k| {
        const last = k + 1 == units.items.len;
        if (!last and (u.was != .paragraph_separator or (u.cp == '\r' and units.items[k + 1].cp == '\n'))) continue;
        try paragraph(arena, units.items[from .. k + 1], baseOf(text[units.items[from].at..], direction));
        from = k + 1;
    }
    for (units.items, 0..) |u, k| {
        const end = if (k + 1 < units.items.len) units.items[k + 1].at else text.len;
        @memset(out[u.at..end], u.level);
    }
}

const Unit = struct {
    at: u32,
    cp: u21,
    /// Its own class, and as the rules change it.
    was: Class,
    class: Class,
    level: u8 = 0,
    /// The matching end of an isolate, or its start.
    match: u32 = none,
};
const none = std.math.maxInt(u32);

fn isolates(c: Class) bool {
    return c == .left_to_right_isolate or c == .right_to_left_isolate or c == .first_strong_isolate;
}

/// What rule X9 takes out: it is in no run.
fn removed(c: Class) bool {
    return switch (c) {
        .left_to_right_embedding, .right_to_left_embedding, .left_to_right_override, .right_to_left_override, .pop_directional_format, .boundary_neutral => true,
        else => false,
    };
}

/// The level of the first letter, outside of isolates, up to the end of the isolate it starts in
/// (rules P2 and P3).
fn firstStrong(units: []const Unit) ?u8 {
    var i: usize = 0;
    while (i < units.len) : (i += 1) switch (units[i].was) {
        .left_to_right => return 0,
        .right_to_left, .arabic_letter => return 1,
        .left_to_right_isolate, .right_to_left_isolate, .first_strong_isolate => {
            var depth: usize = 1;
            while (depth > 0 and i + 1 < units.len) {
                i += 1;
                if (isolates(units[i].was)) depth += 1;
                if (units[i].was == .pop_directional_isolate) depth -= 1;
            }
        },
        .pop_directional_isolate => return null,
        else => {},
    };
    return null;
}

fn paragraph(arena: std.mem.Allocator, units: []Unit, base: u8) error{OutOfMemory}!void {
    explicit(units, base);
    try sequences(arena, units, base);
    // What was taken out goes with what is before it.
    var before = base;
    for (units) |*u| {
        if (removed(u.was)) u.level = before else before = u.level;
    }
    // Tabs, breaks and the spaces before them go as the paragraph does (rule L1).
    var i = units.len;
    var ends = false;
    while (i > 0) {
        i -= 1;
        const u = &units[i];
        if (u.was == .segment_separator or u.was == .paragraph_separator) ends = true;
        if (!trails(u.cp)) ends = false;
        if (ends) u.level = base;
    }
}

/// Levels from embeddings, overrides and isolates (rules X1 to X8).
fn explicit(units: []Unit, base: u8) void {
    const Status = struct { level: u8, over: ?Class, isolate: bool, start: u32 = none };
    var stack: [max_depth + 2]Status = undefined;
    stack[0] = .{ .level = base, .over = null, .isolate = false };
    var top: usize = 0;
    var lost_isolates: usize = 0;
    var lost_embeddings: usize = 0;
    var open: usize = 0;
    for (units, 0..) |*u, i| {
        const s = stack[top];
        switch (u.was) {
            .left_to_right_embedding, .right_to_left_embedding, .left_to_right_override, .right_to_left_override => {
                const odd = u.was == .right_to_left_embedding or u.was == .right_to_left_override;
                const deeper = if (odd) (s.level + 1) | 1 else (s.level + 2) & ~@as(u8, 1);
                u.level = s.level;
                if (deeper <= max_depth and lost_isolates == 0 and lost_embeddings == 0) {
                    top += 1;
                    stack[top] = .{ .level = deeper, .isolate = false, .over = switch (u.was) {
                        .left_to_right_override => .left_to_right,
                        .right_to_left_override => .right_to_left,
                        else => null,
                    } };
                } else if (lost_isolates == 0) lost_embeddings += 1;
            },
            .left_to_right_isolate, .right_to_left_isolate, .first_strong_isolate => {
                u.level = s.level;
                if (s.over) |o| u.class = o;
                const odd = switch (u.was) {
                    .left_to_right_isolate => false,
                    .right_to_left_isolate => true,
                    else => firstStrong(units[i + 1 ..]) == 1,
                };
                const deeper = if (odd) (s.level + 1) | 1 else (s.level + 2) & ~@as(u8, 1);
                if (deeper <= max_depth and lost_isolates == 0 and lost_embeddings == 0) {
                    open += 1;
                    top += 1;
                    stack[top] = .{ .level = deeper, .isolate = true, .over = null, .start = @intCast(i) };
                } else lost_isolates += 1;
            },
            .pop_directional_isolate => {
                if (lost_isolates > 0) lost_isolates -= 1 else if (open > 0) {
                    lost_embeddings = 0;
                    while (!stack[top].isolate) top -= 1;
                    const start = stack[top].start;
                    units[start].match = @intCast(i);
                    u.match = start;
                    top -= 1;
                    open -= 1;
                }
                u.level = stack[top].level;
                if (stack[top].over) |o| u.class = o;
            },
            .pop_directional_format => {
                u.level = s.level;
                if (lost_isolates > 0) {} else if (lost_embeddings > 0) lost_embeddings -= 1 else if (!s.isolate and top > 0) top -= 1;
            },
            .paragraph_separator => u.level = base,
            .boundary_neutral => u.level = s.level,
            else => {
                u.level = s.level;
                if (s.over) |o| u.class = o;
            },
        }
    }
}

/// Resolves each run of characters at one level, those an isolate parts together (rule X10).
fn sequences(arena: std.mem.Allocator, units: []Unit, base: u8) error{OutOfMemory}!void {
    const Run = struct { start: u32, end: u32 };
    var kept: std.ArrayList(u32) = .empty;
    try kept.ensureTotalCapacity(arena, units.len);
    for (units, 0..) |u, i| if (!removed(u.was)) kept.appendAssumeCapacity(@intCast(i));
    const all = kept.items;
    var runs: std.ArrayList(Run) = .empty;
    // The run a character starts, for the end of an isolate, and whether one goes on another.
    const starts = try arena.alloc(u32, units.len);
    @memset(starts, none);
    var k: usize = 0;
    while (k < all.len) {
        var end = k + 1;
        while (end < all.len and units[all[end]].level == units[all[k]].level) end += 1;
        starts[all[k]] = @intCast(runs.items.len);
        try runs.append(arena, .{ .start = @intCast(k), .end = @intCast(end) });
        k = end;
    }
    const goes_on = try arena.alloc(bool, runs.items.len);
    @memset(goes_on, false);
    for (runs.items) |run| if (next(units, all[run.end - 1], starts)) |n| {
        goes_on[n] = true;
    };
    var seq: std.ArrayList(u32) = .empty;
    try seq.ensureTotalCapacity(arena, all.len);
    var pairs: std.ArrayList([2]u32) = .empty;
    for (runs.items, goes_on) |first, on| {
        if (on) continue;
        seq.clearRetainingCapacity();
        var run = first;
        while (true) {
            seq.appendSliceAssumeCapacity(all[run.start..run.end]);
            run = runs.items[next(units, all[run.end - 1], starts) orelse break];
        }
        const head = units[all[first.start]];
        const level = head.level;
        const before = if (first.start > 0) units[all[first.start - 1]].level else base;
        const tail = units[all[run.end - 1]];
        const after = if (run.end < all.len and !(isolates(tail.was) and tail.match == none)) units[all[run.end]].level else base;
        try resolve(arena, units, seq.items, level, side(@max(level, before)), side(@max(level, after)), &pairs);
    }
    for (all) |i| {
        const u = &units[i];
        const odd = u.level & 1 == 1;
        u.level += switch (u.class) {
            .left_to_right => @intFromBool(odd),
            .right_to_left => @intFromBool(!odd),
            .european_number, .arabic_number => if (odd) 1 else 2,
            else => 0,
        };
    }
}

/// The run that goes on after an isolate that the last character of one, `last`, opens.
fn next(units: []const Unit, last: u32, starts: []const u32) ?u32 {
    const u = units[last];
    if (!isolates(u.was) or u.match == none or starts[u.match] == none) return null;
    return starts[u.match];
}

fn side(level: u8) Class {
    return if (level & 1 == 1) .right_to_left else .left_to_right;
}

fn resolve(arena: std.mem.Allocator, units: []Unit, seq: []const u32, level: u8, sos: Class, eos: Class, pairs: *std.ArrayList([2]u32)) error{OutOfMemory}!void {
    // Weak ones (W1 to W7).
    var prev = sos;
    for (seq) |i| {
        const u = &units[i];
        if (u.class == .nonspacing_mark) u.class = if (isolates(prev) or prev == .pop_directional_isolate) .other_neutral else prev;
        prev = u.class;
    }
    var strong = sos;
    for (seq) |i| {
        const u = &units[i];
        switch (u.class) {
            .left_to_right, .right_to_left, .arabic_letter => strong = u.class,
            .european_number => if (strong == .arabic_letter) {
                u.class = .arabic_number;
            },
            else => {},
        }
    }
    for (seq) |i| if (units[i].class == .arabic_letter) {
        units[i].class = .right_to_left;
    };
    for (seq, 0..) |i, k| {
        if (k == 0 or k + 1 == seq.len) continue;
        const u = &units[i];
        const a = units[seq[k - 1]].class;
        if (a != units[seq[k + 1]].class) continue;
        if (a == .european_number and (u.class == .european_separator or u.class == .common_separator)) u.class = a;
        if (a == .arabic_number and u.class == .common_separator) u.class = a;
    }
    var k: usize = 0;
    while (k < seq.len) {
        if (units[seq[k]].class != .european_terminator) {
            k += 1;
            continue;
        }
        const from = k;
        while (k < seq.len and units[seq[k]].class == .european_terminator) k += 1;
        if ((from > 0 and units[seq[from - 1]].class == .european_number) or (k < seq.len and units[seq[k]].class == .european_number))
            for (seq[from..k]) |i| {
                units[i].class = .european_number;
            };
    }
    strong = sos;
    for (seq) |i| {
        const u = &units[i];
        switch (u.class) {
            .european_separator, .european_terminator, .common_separator => u.class = .other_neutral,
            .left_to_right, .right_to_left => strong = u.class,
            .european_number => if (strong == .left_to_right) {
                u.class = .left_to_right;
            },
            else => {},
        }
    }

    // Brackets take the direction of what is in them (N0).
    const own = side(level);
    try bracketPairs(arena, units, seq, pairs);
    for (pairs.items) |p| {
        var other = false;
        const inner: ?Class = for (seq[p[0] + 1 .. p[1]]) |i| {
            const s = strongOf(units[i].class) orelse continue;
            if (s == own) break own;
            other = true;
        } else null;
        const to = inner orelse if (other) blk: {
            var b = p[0];
            const before = while (b > 0) {
                b -= 1;
                if (strongOf(units[seq[b]].class)) |s| break s;
            } else sos;
            break :blk if (before == own) own else before;
        } else continue;
        for (p) |b| {
            units[seq[b]].class = to;
            // Marks on a bracket go with it.
            for (seq[b + 1 ..]) |i| {
                if (units[i].was != .nonspacing_mark) break;
                units[i].class = to;
            }
        }
    }

    // Neutral ones go with what is around them, or the level (N1 and N2).
    k = 0;
    while (k < seq.len) {
        if (strongOf(units[seq[k]].class) != null) {
            k += 1;
            continue;
        }
        const from = k;
        while (k < seq.len and strongOf(units[seq[k]].class) == null) k += 1;
        const a = if (from > 0) strongOf(units[seq[from - 1]].class).? else sos;
        const b = if (k < seq.len) strongOf(units[seq[k]].class).? else eos;
        for (seq[from..k]) |i| units[i].class = if (a == b) a else own;
    }
}

/// The direction of a letter; numbers count as from right to left.
fn strongOf(c: Class) ?Class {
    return switch (c) {
        .left_to_right => .left_to_right,
        .right_to_left, .arabic_letter, .european_number, .arabic_number => .right_to_left,
        else => null,
    };
}

fn bracketPairs(arena: std.mem.Allocator, units: []const Unit, seq: []const u32, pairs: *std.ArrayList([2]u32)) error{OutOfMemory}!void {
    pairs.clearRetainingCapacity();
    var open: [63]struct { u21, u32 } = undefined;
    var n: usize = 0;
    for (seq, 0..) |i, k| {
        const u = units[i];
        if (u.class != .other_neutral) continue;
        const cp, const half, const opens = bracketOf(u.cp) orelse continue;
        if (opens) {
            // Too deep: there are no pairs.
            if (n == open.len) {
                pairs.clearRetainingCapacity();
                return;
            }
            open[n] = .{ half, @intCast(k) };
            n += 1;
            continue;
        }
        var j = n;
        while (j > 0) {
            j -= 1;
            if (open[j][0] != cp) continue;
            try pairs.append(arena, .{ open[j][1], @intCast(k) });
            n = j;
            break;
        }
    }
    std.mem.sort([2]u32, pairs.items, {}, struct {
        fn less(_: void, a: [2]u32, b: [2]u32) bool {
            return a[0] < b[0];
        }
    }.less);
}

fn bracketOf(cp: u21) ?struct { u21, u21, bool } {
    var lo: usize = 0;
    var hi: usize = data.brackets.len;
    while (lo < hi) {
        const mid = (lo + hi) / 2;
        const b = data.brackets[mid];
        if (cp == b[0]) return .{ same(b[0]), same(b[1]), b[2] };
        if (cp < b[0]) hi = mid else lo = mid + 1;
    }
    return null;
}

/// The angle brackets of U+2329 are those of U+3008.
fn same(cp: u21) u21 {
    return switch (cp) {
        0x2329 => 0x3008,
        0x232A => 0x3009,
        else => cp,
    };
}

/// Reverses each stretch of `order`, whose levels are `lv`, at `n` or above, from the highest `n`
/// to the lowest odd one: from the order runs are read in to the one they show in (rule L2).
pub fn reorder(lv: []const u8, order: []u32) void {
    var high: u8 = 0;
    for (lv) |l| high = @max(high, l);
    while (high > 0) : (high -= 1) {
        var i: usize = 0;
        while (i < order.len) {
            if (lv[order[i]] < high) {
                i += 1;
                continue;
            }
            const from = i;
            while (i < order.len and lv[order[i]] >= high) i += 1;
            std.mem.reverse(u32, order[from..i]);
        }
    }
}

const testing = std.testing;

fn expectLevels(want: []const u8, text: []const u8, direction: Direction) !void {
    const got = try testing.allocator.alloc(u8, text.len);
    defer testing.allocator.free(got);
    try levels(testing.allocator, text, direction, got);
    var shown: std.ArrayList(u8) = .empty;
    defer shown.deinit(testing.allocator);
    var i: usize = 0;
    while (i < text.len) : (i += utf8.at(text, i).len) try shown.append(testing.allocator, '0' + got[i]);
    try testing.expectEqualStrings(want, shown.items);
}

test "letters, numbers, spaces and brackets run as those around them do" {
    try expectLevels("00000", "ab 12", .auto);
    try expectLevels("111", "אבג", .auto);
    try expectLevels("000111000", "ab אבג cd", .auto);
    try expectLevels("1111221", "אבג 12.", .auto);
    try expectLevels("0001110", "ab אבג.", .ltr);
    try expectLevels("2211111", "ab אבג.", .rtl);
    // A bracket pair with the paragraph's own direction in it, and a sentence in quotes.
    try expectLevels("00011000", "a (אב b)", .ltr);
    try expectLevels("111111", "אב (ג)", .auto);
    // Arabic makes the numbers after it its own.
    try expectLevels("1122", "سس" ++ "12", .auto);
    // Each paragraph has its own direction.
    try expectLevels("110000110", "א\nab\r\nא\n.", .auto);
    // Isolates keep what is in them from changing what is around.
    try expectLevels("00110", "a\u{2067}\u{2069}"[0..4] ++ "אב" ++ "\u{2069}", .ltr);
}

test "levels are ICU's" {
    if (@import("builtin").os.tag != .linux or !@import("builtin").link_libc) return error.SkipZigTest;
    var lib = std.DynLib.open("libicuuc.so") catch return error.SkipZigTest;
    defer lib.close();
    const Icu = struct {
        open: *const fn () callconv(.c) ?*anyopaque,
        close: *const fn (*anyopaque) callconv(.c) void,
        setPara: *const fn (*anyopaque, [*]const u16, i32, u8, ?[*]u8, *c_int) callconv(.c) void,
        getDirection: *const fn (*const anyopaque) callconv(.c) c_int,
        getLevels: *const fn (*anyopaque, *c_int) callconv(.c) ?[*]const u8,
    };
    var icu: Icu = undefined;
    inline for (@typeInfo(Icu).@"struct".field_names) |field| {
        var name: [64]u8 = undefined;
        const sym = try std.fmt.bufPrintSentinel(&name, "ubidi_{s}_{d}", .{ field, data.icu_major }, 0);
        @field(icu, field) = lib.lookup(@FieldType(Icu, field), sym) orelse return error.SkipZigTest;
    }
    const it = icu.open() orelse return error.SkipZigTest;
    defer icu.close(it);
    const some = [_]u21{ 'a', 'b', 0x5D0, 0x5D1, 0x633, 0x627, '1', '2', 0x661, 0x662, ' ', ' ', '\t', '.', ',', '+', '-', '%', '$', '(', ')', '[', ']', '<', '>', 0x2329, 0x3009, 0x300, 0x5B0, 0x202A, 0x202B, 0x202C, 0x202D, 0x202E, 0x2066, 0x2067, 0x2068, 0x2069, 0x200B, 0x200D, 0x200E, 0x200F, 0x61C, 0x10900, 0x1F600, 0x4E00 };
    var prng: std.Random.DefaultPrng = .init(75);
    const r = prng.random();
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(testing.allocator);
    var wide: std.ArrayList(u16) = .empty;
    defer wide.deinit(testing.allocator);
    for (0..40_000) |round| {
        text.clearRetainingCapacity();
        wide.clearRetainingCapacity();
        // Now and then of a few kinds only, and long or deep.
        const kinds = 1 + r.uintLessThan(usize, some.len);
        const from = r.uintLessThan(usize, some.len);
        const n = if (round % 500 == 0) 400 else 1 + r.uintLessThan(usize, 14);
        for (0..n) |_| {
            const cp = some[(from + r.uintLessThan(usize, kinds)) % some.len];
            var buf: [4]u8 = undefined;
            try text.appendSlice(testing.allocator, buf[0..try std.unicode.utf8Encode(cp, &buf)]);
            if (cp >= 0x10000) {
                try wide.append(testing.allocator, @intCast(0xD800 + ((cp - 0x10000) >> 10)));
                try wide.append(testing.allocator, @intCast(0xDC00 + ((cp - 0x10000) & 0x3FF)));
            } else try wide.append(testing.allocator, @intCast(cp));
        }
        const direction = r.enumValue(Direction);
        const got = try testing.allocator.alloc(u8, text.items.len);
        defer testing.allocator.free(got);
        try levels(testing.allocator, text.items, direction, got);
        var status: c_int = 0;
        icu.setPara(it, wide.items.ptr, @intCast(wide.items.len), switch (direction) {
            .auto => 0xfe,
            .ltr => 0,
            .rtl => 1,
        }, null, &status);
        const want = icu.getLevels(it, &status) orelse return error.TestUnexpectedResult;
        // Text that runs one way all through is at one level to it, whatever is in it.
        const mask: u8 = if (icu.getDirection(it) == 2) 0xff else 1;
        var i: usize = 0;
        var u: usize = 0;
        // ICU sets the spaces the text ends with too.
        var end = text.items.len;
        while (end > 0) {
            var a = end - 1;
            while (a > 0 and text.items[a] & 0xC0 == 0x80) a -= 1;
            if (!trails(utf8.at(text.items, a).cp)) break;
            end = a;
        }
        var on_bracket = false;
        while (i < end) {
            const c = utf8.at(text.items, i);
            const class = data.bidi_class(c.cp);
            // Characters taken out have no level of their own, and ICU leaves a mark on a
            // bracket at the end of a run where it was, which FriBidi does not.
            on_bracket = bracketOf(c.cp) != null or (on_bracket and (class == .nonspacing_mark or removed(class)));
            const odd_one = on_bracket and class == .nonspacing_mark;
            if (!removed(class) and !odd_one and (got[i] ^ want[u]) & mask != 0) {
                std.debug.print("round {d} {t}: character {d} (U+{X}) is {d}, not {d}, in", .{ round, direction, i, c.cp, got[i], want[u] });
                var j: usize = 0;
                while (j < text.items.len) : (j += utf8.at(text.items, j).len) std.debug.print(" {X}", .{utf8.at(text.items, j).cp});
                std.debug.print("\n", .{});
                return error.TestUnexpectedResult;
            }
            i += c.len;
            u += if (c.cp >= 0x10000) 2 else 1;
        }
    }
}

test "runs are put in the order they show in" {
    var order = [_]u32{ 0, 1, 2, 3 };
    reorder(&.{ 0, 1, 2, 1 }, &order);
    try testing.expectEqualSlices(u32, &.{ 0, 3, 2, 1 }, &order);
}
