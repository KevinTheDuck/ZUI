//! Line break opportunities where Chromium finds them: the rules of UAX #14 over the full
//! Line_Break table, as ICU's line breaker applies them, under Blink's own rules for spaces and
//! for pairs of Latin-1 characters.

const std = @import("std");
const data = @import("unicode_data.zig");
const C = data.LineBreak;

pub const Break = struct {
    /// Byte offset where the next line may start.
    index: u32,
    mandatory: bool,
};

/// A character with any combining marks and ZWJs that follow it (rule LB9).
const Unit = struct {
    class: C,
    start: u32,
    /// The base character, for the rules that look past its class; 0 for a mark standing alone.
    cp: u21,
    /// Ends with a ZWJ, after which nothing breaks (LB8a).
    zwj: bool = false,

    fn initialQuote(u: Unit) bool {
        return u.class == .qu and data.in(&data.initial_punctuation, u.cp);
    }

    fn finalQuote(u: Unit) bool {
        return u.class == .qu and data.in(&data.final_punctuation, u.cp);
    }

    fn eastAsian(u: Unit) bool {
        return data.in(&data.east_asian, u.cp);
    }

    fn pictographicUnassigned(u: Unit) bool {
        return data.in(&data.pictographic_unassigned, u.cp);
    }

    fn dottedCircle(u: Unit) bool {
        return u.cp == 0x25CC;
    }
};

/// Appends the opportunities in `text`, in order. The end of the text is not included unless it
/// follows a line break, where it is mandatory.
pub fn find(gpa: std.mem.Allocator, text: []const u8, out: *std.ArrayList(Break)) error{OutOfMemory}!void {
    var units: std.ArrayList(Unit) = .empty;
    defer units.deinit(gpa);
    try segment(gpa, text, &units);
    const u = units.items;
    // The unit that starts at or after `pos`.
    var k: usize = 0;
    var last_last: u21 = 0;
    var last: u21 = 0;
    var pos: u32 = 0;
    while (pos < text.len) {
        const n = sequenceLength(text, pos);
        const cur = decode(text, pos, n);
        if (pos > 0) {
            while (k < u.len and u[k].start < pos) k += 1;
            const unit_start = k < u.len and u[k].start == pos;
            if (unit_start and hardBreak(u, k)) {
                try out.append(gpa, .{ .index = pos, .mandatory = true });
            } else if (!breakableSpace(cur)) {
                const allowed = breakableSpace(last) or fast(last_last, last, cur) orelse (unit_start and decide(u, k) == .allowed);
                if (allowed) try out.append(gpa, .{ .index = pos, .mandatory = false });
            }
        }
        last_last = last;
        last = cur;
        pos += n;
    }
    if (u.len > 0 and hardBreak(u, u.len)) try out.append(gpa, .{ .index = pos, .mandatory = true });
}

/// Whether a line must end before unit `k` (LB4, LB5).
fn hardBreak(u: []const Unit, k: usize) bool {
    return switch (u[k - 1].class) {
        .bk, .lf, .nl => true,
        .cr => k == u.len or u[k].class != .lf,
        else => false,
    };
}

fn sequenceLength(text: []const u8, pos: u32) u32 {
    if (text[pos] < 0x80) return 1;
    return @intCast(@min(std.unicode.utf8ByteSequenceLength(text[pos]) catch 1, text.len - pos));
}

fn decode(text: []const u8, pos: u32, n: u32) u21 {
    if (n == 1) return if (text[pos] < 0x80) text[pos] else 0xFFFD;
    return std.unicode.utf8Decode(text[pos..][0..n]) catch 0xFFFD;
}

/// Splits `text` into units, with their resolved classes.
fn segment(gpa: std.mem.Allocator, text: []const u8, units: *std.ArrayList(Unit)) error{OutOfMemory}!void {
    try units.ensureTotalCapacity(gpa, text.len);
    var pos: u32 = 0;
    while (pos < text.len) {
        const n = sequenceLength(text, pos);
        const cp = decode(text, pos, n);
        const class = classOf(cp);
        defer pos += n;
        if (class == .cm or class == .zwj) {
            if (units.items.len > 0) {
                const last = &units.items[units.items.len - 1];
                switch (last.class) {
                    .bk, .cr, .lf, .nl, .sp, .zw => {},
                    else => {
                        last.zwj = class == .zwj;
                        continue;
                    },
                }
            }
            // LB10: a mark with nothing to attach to is a letter.
            units.appendAssumeCapacity(.{ .class = .al, .start = pos, .cp = 0, .zwj = class == .zwj });
            continue;
        }
        units.appendAssumeCapacity(.{ .class = class, .start = pos, .cp = cp });
    }
}

/// The resolved Line_Break class of `cp`. CJ, small kana and the like, start lines as
/// ideographs do under CSS `line-break: normal`.
fn classOf(cp: u21) C {
    if (cp < latin1_classes.len) return latin1_classes[cp];
    return switch (data.lineBreak(cp)) {
        .cj => .id,
        else => |c| c,
    };
}

const latin1_classes = blk: {
    @setEvalBranchQuota(100_000);
    var t: [0x100]C = undefined;
    for (&t, 0..) |*c, cp| c.* = data.lineBreak(cp);
    break :blk t;
};

/// Spaces Blink never breaks before, and always after the last of.
fn breakableSpace(cp: u21) bool {
    return cp == ' ' or cp == '\t' or cp == '\n';
}

/// Blink's verdict on a pair without the Unicode rules, null when it defers to them.
fn fast(last_last: u21, last: u21, cur: u21) ?bool {
    if (last < fast_min or cur < fast_min) return false;
    if (last == '-') {
        // A hyphen before a digit may be a minus sign, unless it follows a letter or digit.
        if (cur > 0x7F) return null;
        if (std.ascii.isDigit(@intCast(cur))) return last_last <= 0x7F and std.ascii.isAlphanumeric(@intCast(last_last));
    }
    if (last <= fast_max and cur <= fast_max) return fast_pairs[last - fast_min] >> @intCast(cur - fast_min) & 1 != 0;
    // U+2019 is mostly an apostrophe in English.
    if (cur == 0x2019) {
        if (last <= fast_max and last != 0x85) return false;
    } else if (last == 0x2019 and cur <= fast_max) return false;
    return null;
}

const fast_min = 0x21;
const fast_max = 0xFF;

/// ICU's breaks between pairs of Latin-1 characters, with Blink's choices for ASCII, compatible
/// with older browsers: breaks before opening brackets, and after hyphens and question marks.
const fast_pairs = blk: {
    @setEvalBranchQuota(100_000);
    var t = data.latin1_pairs;
    const all = .{ '!', 0x7F };
    const pairs = .{
        .{ all, all, false },
        .{ all, .{ '(', '(' }, true },
        .{ all, .{ '<', '<' }, true },
        .{ all, .{ '[', '[' }, true },
        .{ all, .{ '{', '{' }, true },
        .{ .{ '-', '-' }, all, true },
        .{ .{ '?', '?' }, all, true },
        .{ .{ '-', '-' }, .{ '$', '$' }, false },
        .{ all, .{ '!', '!' }, false },
        .{ .{ '?', '?' }, .{ '"', '"' }, false },
        .{ .{ '?', '?' }, .{ '\'', '\'' }, false },
        .{ all, .{ ')', ')' }, false },
        .{ all, .{ ',', ',' }, false },
        .{ all, .{ '.', '.' }, false },
        .{ all, .{ '/', '/' }, false },
        .{ .{ '-', '-' }, .{ '0', '9' }, false },
        .{ all, .{ ':', ':' }, false },
        .{ all, .{ ';', ';' }, false },
        .{ all, .{ '?', '?' }, false },
        .{ all, .{ ']', ']' }, false },
        .{ all, .{ '}', '}' }, false },
        .{ .{ '$', '$' }, all, false },
        .{ .{ '\'', '\'' }, all, false },
        .{ .{ '(', '(' }, all, false },
        .{ .{ '/', '/' }, all, false },
        .{ .{ '0', '9' }, all, false },
        .{ .{ '<', '<' }, all, false },
        .{ .{ '@', '@' }, all, false },
        .{ .{ 'A', 'Z' }, all, false },
        .{ .{ '[', '[' }, all, false },
        .{ .{ '^', '`' }, all, false },
        .{ .{ 'a', 'z' }, all, false },
        .{ .{ '{', '{' }, all, false },
        .{ .{ 0x7F, 0x7F }, all, false },
    };
    for (pairs) |p| {
        for (p[0][0]..p[0][1] + 1) |a| for (p[1][0]..p[1][1] + 1) |b| {
            const bit = @as(u256, 1) << (b - fast_min);
            if (p[2]) t[a - fast_min] |= bit else t[a - fast_min] &= ~bit;
        };
    }
    break :blk t;
};

/// The opportunities of UAX #14 alone, as ICU's line breaker finds them for `line-break: normal`.
fn uax14(gpa: std.mem.Allocator, text: []const u8, out: *std.ArrayList(Break)) error{OutOfMemory}!void {
    var units: std.ArrayList(Unit) = .empty;
    defer units.deinit(gpa);
    try segment(gpa, text, &units);
    const u = units.items;
    for (1..u.len) |k| {
        const rule = decide(u, k);
        if (rule != .none) try out.append(gpa, .{ .index = u[k].start, .mandatory = rule == .mandatory });
    }
    if (u.len > 0 and hardBreak(u, u.len)) try out.append(gpa, .{ .index = @intCast(text.len), .mandatory = true });
}

const Rule = enum { none, allowed, mandatory };

fn any(c: C, comptime set: []const C) bool {
    inline for (set) |x| if (c == x) return true;
    return false;
}

/// The index of the last unit before `k` that is not a space.
fn beforeSpaces(u: []const Unit, k: usize) ?usize {
    var j = k;
    while (j > 0) {
        j -= 1;
        if (u[j].class != .sp) return j;
    }
    return null;
}

/// Whether u[0..end] ends with a run of NU, SY and IS containing a NU (the number of LB25).
fn endsInNumber(u: []const Unit, end: usize) bool {
    var j = end;
    var number = false;
    while (j > 0 and any(u[j - 1].class, &.{ .nu, .sy, .is })) {
        j -= 1;
        if (u[j].class == .nu) number = true;
    }
    return number;
}

/// Whether u[k..] starts with a NU, or an IS and a NU.
fn startsNumber(u: []const Unit, k: usize) bool {
    if (k < u.len and u[k].class == .nu) return true;
    return k + 1 < u.len and u[k].class == .is and u[k + 1].class == .nu;
}

/// The rule for the boundary before unit `k`, in the order UAX #14 applies them.
fn decide(u: []const Unit, k: usize) Rule {
    const a = u[k - 1];
    const b = u[k];
    const next: ?Unit = if (k + 1 < u.len) u[k + 1] else null;
    const prev: ?Unit = if (k >= 2) u[k - 2] else null;
    const ac = a.class;
    const bc = b.class;

    // LB4, LB5: hard line breaks.
    if (ac == .cr and bc == .lf) return .none;
    if (any(ac, &.{ .bk, .cr, .lf, .nl })) return .mandatory;
    // LB6, LB7.
    if (any(bc, &.{ .bk, .cr, .lf, .nl, .sp, .zw })) return .none;
    // LB8: ZW SP* ÷
    if (beforeSpaces(u, k)) |j| {
        if (u[j].class == .zw) return .allowed;
    }
    // LB8a.
    if (a.zwj) return .none;
    // LB11.
    if (ac == .wj or bc == .wj) return .none;
    // LB12, LB12a.
    if (ac == .gl) return .none;
    if (bc == .gl and !any(ac, &.{ .sp, .ba, .hy, .hh })) return .none;
    // LB13.
    if (any(bc, &.{ .cl, .cp, .ex, .sy })) return .none;
    // LB14: OP SP* ×
    const spaced = beforeSpaces(u, k);
    if (spaced) |j| {
        if (u[j].class == .op) return .none;
    }
    // LB15a: an opening quote at the start of a phrase binds to what follows.
    if (spaced) |j| {
        if (u[j].initialQuote() and (j == 0 or any(u[j - 1].class, &.{ .bk, .cr, .lf, .nl, .op, .qu, .gl, .sp, .zw }))) return .none;
    }
    // LB15b: a closing quote at the end of a phrase binds to what precedes.
    if (b.finalQuote() and (next == null or any(next.?.class, &.{ .sp, .gl, .wj, .cl, .qu, .cp, .ex, .is, .sy, .bk, .cr, .lf, .nl, .zw }))) return .none;
    // LB15c, LB15d.
    if (ac == .sp and bc == .is and next != null and next.?.class == .nu) return .allowed;
    if (bc == .is) return .none;
    // LB16: (CL | CP) SP* × NS
    if (spaced) |j| {
        if (bc == .ns and any(u[j].class, &.{ .cl, .cp })) return .none;
        // LB17: B2 SP* × B2
        if (bc == .b2 and u[j].class == .b2) return .none;
    }
    // LB18.
    if (ac == .sp) return .allowed;
    // LB19: quotes that are not clearly opening or closing bind both ways.
    if (bc == .qu and !b.initialQuote()) return .none;
    if (ac == .qu and !a.finalQuote()) return .none;
    // LB19a: and so do quotes outside East Asian text.
    if (bc == .qu and (!a.eastAsian() or next == null or !next.?.eastAsian())) return .none;
    if (ac == .qu and (!b.eastAsian() or prev == null or !prev.?.eastAsian())) return .none;
    // LB20.
    if (ac == .cb or bc == .cb) return .allowed;
    // LB20a: a hyphen starting a word stays with it.
    if (any(ac, &.{ .hy, .hh }) and any(bc, &.{ .al, .hl }) and (prev == null or any(prev.?.class, &.{ .bk, .cr, .lf, .nl, .sp, .zw, .cb, .gl }))) return .none;
    // LB21.
    if (any(bc, &.{ .ba, .hh, .hy, .ns }) or ac == .bb) return .none;
    // LB21a, LB21b.
    if (any(ac, &.{ .hy, .hh }) and prev != null and prev.?.class == .hl and bc != .hl) return .none;
    if (ac == .sy and bc == .hl) return .none;
    // LB22.
    if (bc == .in) return .none;
    // LB23, LB23a, LB24.
    if (any(ac, &.{ .al, .hl }) and bc == .nu) return .none;
    if (ac == .nu and any(bc, &.{ .al, .hl })) return .none;
    if (ac == .pr and any(bc, &.{ .id, .eb, .em })) return .none;
    if (any(ac, &.{ .id, .eb, .em }) and bc == .po) return .none;
    if (any(ac, &.{ .pr, .po }) and any(bc, &.{ .al, .hl })) return .none;
    if (any(ac, &.{ .al, .hl }) and any(bc, &.{ .pr, .po })) return .none;
    // LB25: numbers with their prefixes, suffixes and separators.
    if (any(ac, &.{ .pr, .po }) and (bc == .nu or (any(bc, &.{ .op, .hy }) and startsNumber(u, k + 1)))) return .none;
    // ICU also keeps a separator with the digit after it where no number comes before.
    if (any(ac, &.{ .op, .hy, .is }) and bc == .nu) return .none;
    if (any(bc, &.{ .nu, .sy, .is, .cl, .cp }) and endsInNumber(u, k)) return .none;
    if (any(bc, &.{ .po, .pr }) and (endsInNumber(u, k) or (any(ac, &.{ .cl, .cp }) and endsInNumber(u, k - 1)))) return .none;
    // LB26, LB27: Korean syllables.
    if (ac == .jl and any(bc, &.{ .jl, .jv, .h2, .h3 })) return .none;
    if (any(ac, &.{ .jv, .h2 }) and any(bc, &.{ .jv, .jt })) return .none;
    if (any(ac, &.{ .jt, .h3 }) and bc == .jt) return .none;
    if (any(ac, &.{ .jl, .jv, .jt, .h2, .h3 }) and bc == .po) return .none;
    if (ac == .pr and any(bc, &.{ .jl, .jv, .jt, .h2, .h3 })) return .none;
    // LB28.
    if (any(ac, &.{ .al, .hl }) and any(bc, &.{ .al, .hl })) return .none;
    // LB28a: Brahmic orthographic syllables.
    const a_base = any(ac, &.{ .ak, .as }) or a.dottedCircle();
    const b_base = any(bc, &.{ .ak, .as }) or b.dottedCircle();
    if (ac == .ap and b_base) return .none;
    if (a_base and any(bc, &.{ .vf, .vi })) return .none;
    if (ac == .vi and (bc == .ak or b.dottedCircle()) and prev != null and (any(prev.?.class, &.{ .ak, .as }) or prev.?.dottedCircle())) return .none;
    if (a_base and b_base and next != null and next.?.class == .vf) return .none;
    // LB29.
    if (ac == .is and any(bc, &.{ .al, .hl })) return .none;
    // LB30.
    if (any(ac, &.{ .al, .hl, .nu }) and bc == .op and !b.eastAsian()) return .none;
    if (ac == .cp and !a.eastAsian() and any(bc, &.{ .al, .hl, .nu })) return .none;
    // LB30a: flags pair up.
    if (ac == .ri and bc == .ri) {
        var n: usize = 0;
        var j = k;
        while (j > 0 and u[j - 1].class == .ri) : (j -= 1) n += 1;
        if (n % 2 == 1) return .none;
    }
    // LB30b.
    if (bc == .em and (ac == .eb or a.pictographicUnassigned())) return .none;
    // LB31.
    return .allowed;
}

fn indices(text: []const u8) error{OutOfMemory}![]const u32 {
    const S = struct {
        var buf: [32]u32 = undefined;
    };
    var list: std.ArrayList(Break) = .empty;
    defer list.deinit(std.testing.allocator);
    try find(std.testing.allocator, text, &list);
    for (list.items, 0..) |br, i| S.buf[i] = br.index;
    return S.buf[0..list.items.len];
}

test "breaks as Chromium does around spaces, hyphens, slashes and punctuation" {
    try std.testing.expectEqualSlices(u32, &.{ 7, 14 }, try indices("Hello, world! Again"));
    try std.testing.expectEqualSlices(u32, &.{ 5, 10 }, try indices("well-made a/b"));
    try std.testing.expectEqualSlices(u32, &.{}, try indices("(x) 1-2"[0..3]));
    try std.testing.expectEqualSlices(u32, &.{ 2, 4 }, try indices("1-2 x"));
    try std.testing.expectEqualSlices(u32, &.{}, try indices("(-1"));
    try std.testing.expectEqualSlices(u32, &.{5}, try indices("10%% x"));
    try std.testing.expectEqualSlices(u32, &.{ 7, 9 }, try indices("it\u{2019}s a (test)"));
    try std.testing.expectEqualSlices(u32, &.{2}, try indices("a e\u{301}"));
}

test "newlines are mandatory and CJK breaks between ideographs" {
    var list: std.ArrayList(Break) = .empty;
    defer list.deinit(std.testing.allocator);
    try find(std.testing.allocator, "a\r\nb\n", &list);
    try std.testing.expectEqualSlices(Break, &.{ .{ .index = 3, .mandatory = true }, .{ .index = 5, .mandatory = true } }, list.items);
    try std.testing.expectEqualSlices(u32, &.{ 3, 6 }, try indices("中文字"));
}

test "UAX #14 breaks where ICU's line breaker does" {
    const gpa = std.testing.allocator;
    // ICU needs the C runtime, and is loaded as Linux ships it.
    if (!@import("builtin").link_libc or @import("builtin").os.tag != .linux) return error.SkipZigTest;
    var lib = std.DynLib.open("libicuuc.so") catch return error.SkipZigTest;
    defer lib.close();
    const Icu = struct {
        open: *const fn (c_int, [*:0]const u8, ?[*]const u16, i32, *c_int) callconv(.c) ?*anyopaque,
        close: *const fn (*anyopaque) callconv(.c) void,
        setText: *const fn (*anyopaque, [*]const u16, i32, *c_int) callconv(.c) void,
        first: *const fn (*anyopaque) callconv(.c) i32,
        next: *const fn (*anyopaque) callconv(.c) i32,
        getRuleStatus: *const fn (*anyopaque) callconv(.c) i32,
    };
    // Only the ICU the table came from: another may follow another Unicode version.
    var icu: Icu = undefined;
    inline for (@typeInfo(Icu).@"struct".field_names) |field| {
        var name: [64]u8 = undefined;
        const sym = try std.fmt.bufPrintSentinel(&name, "ubrk_{s}_{d}", .{ field, data.icu_major }, 0);
        @field(icu, field) = lib.lookup(@FieldType(Icu, field), sym) orelse return error.SkipZigTest;
    }
    var status: c_int = 0;
    const line = 2;
    const it = icu.open(line, "en@lb=normal", null, 0, &status) orelse return error.SkipZigTest;
    defer icu.close(it);

    // Every class, and the characters of ordinary text more often.
    var pool: std.ArrayList(u21) = .empty;
    defer pool.deinit(gpa);
    for (data.line_break) |r| try pool.appendSlice(gpa, &.{ r[0], r[1] });
    const common = "aZ1 -.,:;!?/()[]{}\"'$%#&+=<>|*\n\r\t\u{A0}\u{AD}\u{2010}\u{2013}\u{2014}\u{2018}\u{2019}\u{201C}\u{201D}\u{AB}\u{BB}\u{20AC}\u{2026}\u{200B}\u{2060}\u{200D}\u{301}\u{5D0}\u{5BE}\u{915}\u{94D}\u{E01}\u{25CC}\u{3001}\u{3002}\u{300C}\u{300D}\u{3042}\u{3063}\u{30FC}\u{4E00}\u{FF08}\u{FF09}\u{AC00}\u{1100}\u{1161}\u{11A8}\u{1F600}\u{1F44D}\u{1F3FD}\u{1F1EF}\u{1F1F5}\u{2764}\u{FE0F}\u{20E3}\u{1FFFD}";
    var view = (try std.unicode.Utf8View.init(common)).iterator();
    while (view.nextCodepoint()) |cp| for (0..40) |_| try pool.append(gpa, cp);

    var prng = std.Random.DefaultPrng.init(1);
    const rand = prng.random();
    var text: std.ArrayList(u8) = .empty;
    defer text.deinit(gpa);
    var wide: std.ArrayList(u16) = .empty;
    defer wide.deinit(gpa);
    // The byte offset of each UTF-16 unit.
    var offsets: std.ArrayList(u32) = .empty;
    defer offsets.deinit(gpa);
    var ours: std.ArrayList(Break) = .empty;
    defer ours.deinit(gpa);
    var theirs: std.ArrayList(Break) = .empty;
    defer theirs.deinit(gpa);
    for (0..20000) |_| {
        text.clearRetainingCapacity();
        wide.clearRetainingCapacity();
        offsets.clearRetainingCapacity();
        for (0..rand.intRangeAtMost(usize, 2, 10)) |_| {
            const cp = pool.items[rand.uintLessThan(usize, pool.items.len)];
            if (cp >= 0xD800 and cp <= 0xDFFF) continue;
            var b: [4]u8 = undefined;
            const n = try std.unicode.utf8Encode(cp, &b);
            var w: [2]u16 = undefined;
            const wn = try std.unicode.utf8ToUtf16Le(&w, b[0..n]);
            for (0..wn) |_| try offsets.append(gpa, @intCast(text.items.len));
            try wide.appendSlice(gpa, w[0..wn]);
            try text.appendSlice(gpa, b[0..n]);
        }
        try offsets.append(gpa, @intCast(text.items.len));
        ours.clearRetainingCapacity();
        theirs.clearRetainingCapacity();
        try uax14(gpa, text.items, &ours);
        icu.setText(it, wide.items.ptr, @intCast(wide.items.len), &status);
        _ = icu.first(it);
        while (true) {
            const p = icu.next(it);
            if (p < 0) break;
            // Rule statuses 100 to 199 are hard breaks.
            const hard = icu.getRuleStatus(it) >= 100;
            const at = offsets.items[@intCast(p)];
            if (at < text.items.len or hard) try theirs.append(gpa, .{ .index = at, .mandatory = hard });
        }
        std.testing.expectEqualSlices(Break, theirs.items, ours.items) catch |err| {
            std.debug.print("in {any}\n", .{text.items});
            return err;
        };
    }
}
