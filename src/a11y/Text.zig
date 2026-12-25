//! An input's text as screen readers go through it: characters are code points, and a unit ends
//! where the next one starts.

const std = @import("std");
const text = @import("text");
const Tree = @import("Tree.zig");
const Node = Tree.Node;
const boundaries = text.boundaries;

const Allocator = std.mem.Allocator;
const Text = @This();

s: []const u8,
/// Which byte of the text shown it starts at: past the start only in a very long one, of
/// which the tree has the part around the caret.
base: u32 = 0,

pub fn of(a: Allocator, tree: *const Tree, n: *const Node) error{OutOfMemory}!Text {
    if (n.value.len > 0 or n.selection == null) return .{ .s = n.value };
    var out: std.ArrayList(u8) = .empty;
    var base: ?u32 = null;
    for (n.children) |id| {
        const run = tree.get(id) orelse continue;
        if (run.role != .text_run) continue;
        const start = run.role.text_run.start;
        if (base == null) base = start;
        const at = start -| base.?;
        // What wrapping left out between two lines.
        if (at > out.items.len) try out.appendNTimes(a, ' ', at - out.items.len);
        out.shrinkRetainingCapacity(at);
        try out.appendSlice(a, run.value);
    }
    return .{ .s = out.items, .base = base orelse 0 };
}

pub fn count(t: Text) u32 {
    return t.charAt(@intCast(t.s.len));
}

/// How many characters are before a byte.
pub fn charAt(t: Text, byte: u32) u32 {
    var n: u32 = 0;
    for (t.s[0..@min(byte, t.s.len)]) |b| n += @intFromBool(b & 0xC0 != 0x80);
    return n;
}

/// Where a character starts; the end for one past it, and for -1, which means it.
pub fn byteAt(t: Text, char: i32) u32 {
    if (char < 0) return @intCast(t.s.len);
    var left = char;
    for (t.s, 0..) |b, i| if (b & 0xC0 != 0x80) {
        if (left == 0) return @intCast(i);
        left -= 1;
    };
    return @intCast(t.s.len);
}

/// The caret or the selection's other end, in characters.
pub fn place(t: Text, tree: *const Tree, p: Tree.Place) u32 {
    return t.charAt((tree.byteAt(p) orelse t.base) -| t.base);
}

pub const Unit = enum(u32) { char, word, sentence, line, paragraph, _ };

/// The bytes of the unit that byte `at` is in, up to where the next one starts.
pub fn around(t: Text, tree: *const Tree, n: *const Node, unit: Unit, at: u32) [2]u32 {
    const end: u32 = @intCast(t.s.len);
    switch (unit) {
        .line => for (n.children) |id| {
            const run = tree.get(id) orelse continue;
            if (run.role != .text_run) continue;
            const from = run.role.text_run.start -| t.base;
            const to = from + @as(u32, @intCast(run.value.len));
            // The end of the text is on its last line.
            if (at >= from and (at < to or (to == end and at == end))) return .{ from, to };
        },
        .char => {
            if (at >= end) return .{ end, end };
            var i: u32 = 0;
            while (i < end) {
                const next: u32 = @intCast(boundaries.nextChar(t.s, i));
                if (next > at) return .{ i, next };
                i = next;
            }
        },
        .word, .sentence, .paragraph => {},
        _ => return .{ 0, end },
    }
    var from: u32 = 0;
    var i: u32 = 0;
    while (i < end) {
        const next: u32 = @intCast(boundaries.nextChar(t.s, i));
        if (i > 0 and t.starts(unit, i)) {
            if (i > at) return .{ from, i };
            from = i;
        }
        i = next;
    }
    return .{ from, end };
}

fn starts(t: Text, unit: Unit, i: u32) bool {
    const before = t.s[i - 1];
    if (before == '\n') return true;
    if (unit != .word and unit != .sentence) return false;
    if (!std.ascii.isWhitespace(before) or std.ascii.isWhitespace(t.s[i])) return false;
    if (unit == .word) return true;
    const said = std.mem.trimEnd(u8, t.s[0..i], &std.ascii.whitespace);
    return said.len > 0 and std.mem.indexOfScalar(u8, ".!?", said[said.len - 1]) != null;
}

test "a text's offsets count characters, and its units end where the next starts" {
    const t: Text = .{ .s = "Žluťoučký kůň. Ano!\nNe" };
    try std.testing.expectEqual(22, t.count());
    try std.testing.expectEqual(t.s.len, t.byteAt(-1));
    try std.testing.expectEqual(10, t.charAt(t.byteAt(10)));
    var tree: Tree = .init(std.testing.allocator);
    defer tree.deinit();
    const n: Node = .{ .id = 2, .role = .{ .element = .text_input } };
    const cases = [_]struct { Text.Unit, i32, []const u8 }{
        .{ .char, 1, "l" },
        .{ .char, 0, "Ž" },
        .{ .word, 3, "Žluťoučký " },
        .{ .word, 10, "kůň. " },
        .{ .word, 20, "Ne" },
        .{ .sentence, 12, "Žluťoučký kůň. " },
        .{ .sentence, 16, "Ano!\n" },
        .{ .paragraph, 4, "Žluťoučký kůň. Ano!\n" },
        .{ .paragraph, 21, "Ne" },
        .{ .char, 22, "" },
    };
    for (cases) |c| {
        const r = t.around(&tree, &n, c[0], t.byteAt(c[1]));
        try std.testing.expectEqualStrings(c[2], t.s[r[0]..r[1]]);
    }
}
