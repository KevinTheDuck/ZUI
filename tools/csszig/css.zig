//! A stylesheet as rules: selectors and declarations, with comments dropped, line numbers kept
//! and the enclosing `@media` (or other conditional at-rule) noted. Values stay text for
//! `values.zig`. `@keyframes` blocks are kept by name, their frames as rules whose selectors
//! are offsets; blocks of other at-rules (`@font-face`) are skipped and listed.

const std = @import("std");

pub const Decl = struct {
    name: []const u8,
    value: []const u8,
    important: bool = false,
    line: u32,
};

pub const Rule = struct {
    selectors: []const []const u8,
    decls: []const Decl,
    line: u32,
    /// The conditional at-rule around the rule: "@media (max-width: 900px)".
    at: ?[]const u8 = null,
};

/// `@keyframes name { from { … } 50% { … } }`: one rule per frame, its selectors the offsets.
pub const Keyframes = struct {
    name: []const u8,
    frames: []const Rule,
    line: u32,
};

pub const Skipped = struct {
    prelude: []const u8,
    line: u32,
};

pub const Sheet = struct {
    file: []const u8,
    rules: []const Rule,
    skipped: []const Skipped,
    keyframes: []const Keyframes = &.{},
};

pub fn parse(arena: std.mem.Allocator, file: []const u8, source: []const u8) error{OutOfMemory}!Sheet {
    const src = try arena.dupe(u8, source);
    blankComments(src);
    var p: Parser = .{ .arena = arena, .src = src };
    try p.block(null);
    return .{
        .file = file,
        .rules = try p.rules.toOwnedSlice(arena),
        .skipped = try p.skipped.toOwnedSlice(arena),
        .keyframes = try p.keyframes.toOwnedSlice(arena),
    };
}

/// Replaces comments with spaces, keeping newlines so lines still count.
fn blankComments(src: []u8) void {
    var i: usize = 0;
    var quote: u8 = 0;
    while (i < src.len) : (i += 1) {
        const ch = src[i];
        if (quote != 0) {
            if (ch == '\\' and i + 1 < src.len) {
                i += 1;
            } else if (ch == quote) {
                quote = 0;
            }
            continue;
        }
        if (ch == '"' or ch == '\'') {
            quote = ch;
        } else if (ch == '/' and i + 1 < src.len and src[i + 1] == '*') {
            const end = std.mem.indexOfPos(u8, src, i + 2, "*/") orelse src.len - 2;
            for (src[i .. end + 2]) |*c| {
                if (c.* != '\n') c.* = ' ';
            }
            i = end + 1;
        }
    }
}

const Parser = struct {
    arena: std.mem.Allocator,
    src: []const u8,
    pos: usize = 0,
    rules: std.ArrayList(Rule) = .empty,
    skipped: std.ArrayList(Skipped) = .empty,
    keyframes: std.ArrayList(Keyframes) = .empty,

    fn lineAt(p: *const Parser, pos: usize) u32 {
        return @intCast(std.mem.count(u8, p.src[0..pos], "\n") + 1);
    }

    fn skipSpace(p: *Parser) void {
        while (p.pos < p.src.len and std.ascii.isWhitespace(p.src[p.pos])) p.pos += 1;
    }

    /// Text up to one of `stops` outside quotes and parentheses; leaves `pos` on the stop.
    fn until(p: *Parser, stops: []const u8) []const u8 {
        const start = p.pos;
        var depth: usize = 0;
        var quote: u8 = 0;
        while (p.pos < p.src.len) : (p.pos += 1) {
            const ch = p.src[p.pos];
            if (quote != 0) {
                if (ch == '\\' and p.pos + 1 < p.src.len) {
                    p.pos += 1;
                } else if (ch == quote) {
                    quote = 0;
                }
            } else if (ch == '"' or ch == '\'') {
                quote = ch;
            } else if (ch == '(' or ch == '[') {
                depth += 1;
            } else if ((ch == ')' or ch == ']') and depth > 0) {
                depth -= 1;
            } else if (depth == 0 and std.mem.indexOfScalar(u8, stops, ch) != null) {
                break;
            }
        }
        return p.src[start..p.pos];
    }

    /// Rules until a closing brace or the end.
    fn block(p: *Parser, at: ?[]const u8) error{OutOfMemory}!void {
        while (true) {
            p.skipSpace();
            if (p.pos >= p.src.len) return;
            if (p.src[p.pos] == '}') {
                p.pos += 1;
                return;
            }
            const start = p.pos;
            const prelude = std.mem.trim(u8, p.until("{;}"), " \t\r\n");
            const line = p.lineAt(start);
            if (p.pos >= p.src.len) return;
            if (p.src[p.pos] != '{') {
                // `@import ...;` or a stray token.
                p.pos += 1;
                continue;
            }
            p.pos += 1;
            if (prelude.len > 0 and prelude[0] == '@') {
                if (std.mem.startsWith(u8, prelude, "@media") or std.mem.startsWith(u8, prelude, "@supports") or std.mem.startsWith(u8, prelude, "@container") or std.mem.eql(u8, prelude, "@starting-style")) {
                    try p.block(prelude);
                } else if (keyframesName(prelude)) |name| {
                    const first = p.rules.items.len;
                    try p.block(null);
                    const frames = try p.arena.dupe(Rule, p.rules.items[first..]);
                    p.rules.shrinkRetainingCapacity(first);
                    try p.keyframes.append(p.arena, .{ .name = name, .frames = frames, .line = line });
                } else {
                    try p.skipped.append(p.arena, .{ .prelude = prelude, .line = line });
                    p.skipBlock();
                }
                continue;
            }
            try p.rules.append(p.arena, .{
                .selectors = try splitTop(p.arena, prelude, ','),
                .decls = try p.declarations(),
                .line = line,
                .at = at,
            });
        }
    }

    /// To the end of the block `pos` is in; a brace in quotes ends none.
    fn skipBlock(p: *Parser) void {
        var depth: usize = 1;
        while (depth > 0) {
            _ = p.until("{}");
            if (p.pos >= p.src.len) return;
            if (p.src[p.pos] == '{') depth += 1 else depth -= 1;
            p.pos += 1;
        }
    }

    fn declarations(p: *Parser) error{OutOfMemory}![]const Decl {
        var out: std.ArrayList(Decl) = .empty;
        while (true) {
            p.skipSpace();
            if (p.pos >= p.src.len) break;
            if (p.src[p.pos] == '}') {
                p.pos += 1;
                break;
            }
            const start = p.pos;
            const text = p.until(";}");
            if (p.pos < p.src.len and p.src[p.pos] == ';') p.pos += 1;
            const colon = std.mem.indexOfScalar(u8, text, ':') orelse continue;
            var value = std.mem.trim(u8, text[colon + 1 ..], " \t\r\n");
            var important = false;
            if (std.mem.endsWith(u8, value, "!important")) {
                important = true;
                value = std.mem.trim(u8, value[0 .. value.len - "!important".len], " \t\r\n");
            }
            try out.append(p.arena, .{
                .name = std.mem.trim(u8, text[0..colon], " \t\r\n"),
                .value = value,
                .important = important,
                .line = p.lineAt(start),
            });
        }
        return out.toOwnedSlice(p.arena);
    }
};

/// Splits at `sep` outside parentheses, brackets and quotes, trimming each part.
pub fn splitTop(arena: std.mem.Allocator, s: []const u8, sep: u8) error{OutOfMemory}![]const []const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    var depth: usize = 0;
    var quote: u8 = 0;
    var start: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        const ch = s[i];
        if (quote != 0) {
            if (ch == '\\' and i + 1 < s.len) {
                i += 1;
            } else if (ch == quote) {
                quote = 0;
            }
        } else if (ch == '"' or ch == '\'') {
            quote = ch;
        } else if (ch == '(' or ch == '[') {
            depth += 1;
        } else if ((ch == ')' or ch == ']') and depth > 0) {
            depth -= 1;
        } else if (ch == sep and depth == 0) {
            const part = std.mem.trim(u8, s[start..i], " \t\r\n");
            if (part.len > 0) try out.append(arena, part);
            start = i + 1;
        }
    }
    const last = std.mem.trim(u8, s[start..], " \t\r\n");
    if (last.len > 0) try out.append(arena, last);
    return out.toOwnedSlice(arena);
}

fn keyframesName(prelude: []const u8) ?[]const u8 {
    for ([_][]const u8{ "@keyframes", "@-webkit-keyframes" }) |at| {
        if (std.mem.startsWith(u8, prelude, at) and prelude.len > at.len and std.ascii.isWhitespace(prelude[at.len]))
            return std.mem.trim(u8, prelude[at.len..], " \t\r\n\"'");
    }
    return null;
}

test "rules, at-rules, comments and lines" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const sheet = try parse(arena.allocator(), "a.css",
        \\/* a; comment { } */
        \\.a, .b:hover { color: red; background: url("x;y") !important }
        \\@media (max-width: 900px) {
        \\  .c { gap: 1px }
        \\}
        \\@keyframes spin { to { transform: rotate(360deg) } }
        \\@font-face { font-family: X }
        \\.d { font-family: 'A, B', sans-serif; }
    );
    try std.testing.expectEqual(3, sheet.rules.len);
    const a = sheet.rules[0];
    try std.testing.expectEqual(2, a.line);
    try std.testing.expectEqualStrings(".b:hover", a.selectors[1]);
    try std.testing.expectEqualStrings("url(\"x;y\")", a.decls[1].value);
    try std.testing.expect(a.decls[1].important);
    try std.testing.expectEqualStrings("@media (max-width: 900px)", sheet.rules[1].at.?);
    try std.testing.expectEqual(4, sheet.rules[1].line);
    try std.testing.expectEqualStrings("'A, B', sans-serif", sheet.rules[2].decls[0].value);
    try std.testing.expectEqual(1, sheet.skipped.len);
    try std.testing.expectEqualStrings("@font-face", sheet.skipped[0].prelude);
    try std.testing.expectEqual(1, sheet.keyframes.len);
    try std.testing.expectEqualStrings("spin", sheet.keyframes[0].name);
    try std.testing.expectEqualStrings("to", sheet.keyframes[0].frames[0].selectors[0]);
    try std.testing.expectEqualStrings("rotate(360deg)", sheet.keyframes[0].frames[0].decls[0].value);
}

test "escaped quotes inside strings do not split declarations or selectors" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const sheet = try parse(arena.allocator(), "q.css",
        \\.a[title="x\"y;z"], .b { font-family: "Font \"1\" /* not comment */", 'O\'Brien'; }
    );
    try std.testing.expectEqual(@as(usize, 1), sheet.rules.len);
    try std.testing.expectEqual(@as(usize, 2), sheet.rules[0].selectors.len);
    try std.testing.expectEqualStrings(".a[title=\"x\\\"y;z\"]", sheet.rules[0].selectors[0]);
    try std.testing.expectEqualStrings("\"Font \\\"1\\\" /* not comment */\", 'O\\'Brien'", sheet.rules[0].decls[0].value);
}
