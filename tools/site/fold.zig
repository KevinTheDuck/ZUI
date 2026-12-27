//! Breaks long lines of Zig as `zig fmt` lays out code whose lists end in a comma, so that code fits
//! the page.

const std = @import("std");
const Token = std.zig.Token;
const Allocator = std.mem.Allocator;

/// `source` with lines of up to `most` characters, where there is a list to break.
pub fn fold(arena: Allocator, source: []const u8, most: usize) error{OutOfMemory}![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var lines = std.mem.splitScalar(u8, source, '\n');
    var first = true;
    while (lines.next()) |line| {
        if (!first) try out.append(arena, '\n');
        first = false;
        const text = std.mem.trimStart(u8, line, " ");
        try put(arena, &out, line.len - text.len, if (line.len > most) try closer(arena, text) else text, most);
    }
    return out.items;
}

/// A comment after code without the spaces that line it up with those of other lines.
fn closer(arena: Allocator, text: []const u8) error{OutOfMemory}![]const u8 {
    const at = std.mem.find(u8, text, "  // ") orelse return text;
    return std.fmt.allocPrint(arena, "{s} {s}", .{ std.mem.trimEnd(u8, text[0..at], " "), text[at + 2 ..] });
}

fn put(arena: Allocator, out: *std.ArrayList(u8), indent: usize, text: []const u8, most: usize) error{OutOfMemory}!void {
    const broken = if (indent + text.len > most) try longest(arena, text) else null;
    const l = broken orelse {
        try out.appendNTimes(arena, ' ', indent);
        return out.appendSlice(arena, text);
    };
    try put(arena, out, indent, std.mem.trimEnd(u8, text[0..l.start], " "), most);
    for (l.items) |item| {
        try out.append(arena, '\n');
        try put(arena, out, indent + 4, try std.fmt.allocPrint(arena, "{s},", .{item}), most);
    }
    try out.append(arena, '\n');
    try put(arena, out, indent, text[l.end..], most);
}

/// What is between two brackets: from after the one to the other.
const List = struct { start: usize, end: usize, items: []const []const u8 };

/// The longest list in a line, or the one in it that takes most of it: `f(cx, .{ … })` breaks within
/// the braces.
fn longest(arena: Allocator, text: []const u8) error{OutOfMemory}!?List {
    const source = try arena.dupeSentinel(u8, text, 0);
    var tokenizer: std.zig.Tokenizer = .init(source);
    var tokens: std.ArrayList(Token) = .empty;
    while (true) {
        const t = tokenizer.next();
        if (t.tag == .eof) break;
        // Comments, and strings of several lines.
        if (t.tag == .invalid or t.tag == .multiline_string_literal_line or t.tag == .doc_comment) return null;
        try tokens.append(arena, t);
    }
    if (tokens.items.len == 0 or std.mem.trim(u8, text[tokens.items[tokens.items.len - 1].loc.end..], " ").len > 0) return null;
    var best = try longestIn(arena, text, tokens.items) orelse return null;
    while (true) {
        var within = tokens.items;
        while (within.len > 0 and within[0].loc.start < best.start) within = within[1..];
        while (within.len > 0 and within[within.len - 1].loc.end > best.end) within.len -= 1;
        const inner = try longestIn(arena, text, within) orelse return best;
        const one = best.items.len == 1;
        if (!one and 2 * (inner.end - inner.start) < best.end - best.start) return best;
        // Of a list of fields each has a line, whatever it holds.
        if (best.items[0][0] == '.' and std.mem.find(u8, best.items[0], " = ") != null) return best;
        best = inner;
    }
}

fn longestIn(arena: Allocator, text: []const u8, tokens: []const Token) error{OutOfMemory}!?List {
    var best: ?List = null;
    var depth: usize = 0;
    var open: usize = 0;
    var items: std.ArrayList([]const u8) = .empty;
    var from: usize = 0;
    var plain = true;
    for (tokens, 0..) |t, i| switch (t.tag) {
        .l_paren, .l_brace, .l_bracket => {
            if (!closes(tokens[i..])) continue;
            if (depth == 0) {
                open = i;
                from = t.loc.end;
                items = .empty;
                plain = true;
            }
            depth += 1;
        },
        .comma => if (depth == 1) {
            try items.append(arena, std.mem.trim(u8, text[from..t.loc.start], " "));
            from = t.loc.end;
        },
        .semicolon => if (depth == 1) {
            plain = false;
        },
        .r_paren, .r_brace, .r_bracket => {
            // Of a list begun on a line before.
            if (depth == 0) continue;
            depth -= 1;
            if (depth > 0) continue;
            const last = std.mem.trim(u8, text[from..t.loc.start], " ");
            if (last.len > 0) try items.append(arena, last);
            const start = tokens[open].loc.end;
            if (!plain or items.items.len == 0 or !isList(tokens, open)) continue;
            if (best == null or t.loc.start - start > best.?.end - best.?.start) best = .{ .start = start, .end = t.loc.start, .items = items.items };
        },
        else => {},
    };
    return best;
}

/// Whether the bracket at the start of `tokens` closes on the line.
fn closes(tokens: []const Token) bool {
    var depth: usize = 0;
    for (tokens) |t| switch (t.tag) {
        .l_paren, .l_brace, .l_bracket => depth += 1,
        .r_paren, .r_brace, .r_bracket => {
            depth -= 1;
            if (depth == 0) return true;
        },
        else => {},
    };
    return false;
}

/// Whether what the bracket opens may end in a comma: arguments, fields and elements do, a
/// condition does not.
fn isList(tokens: []const Token, open: usize) bool {
    const before = if (open > 0) tokens[open - 1].tag else return false;
    return switch (tokens[open].tag) {
        .l_paren => before == .identifier or before == .builtin or before == .keyword_for,
        .l_brace => before == .period or before == .identifier or before == .r_bracket or before == .keyword_struct or before == .keyword_enum,
        else => false,
    };
}

fn expectFold(most: usize, source: []const u8, want: []const u8) !void {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings(want, try fold(arena.allocator(), source, most));
}

test "long lines break at their longest list, others stay" {
    try expectFold(60,
        \\const short = f(1, 2);
        \\    kit.button(cx, .{ .text = "Click me", .variant = .primary, .on_click = .on0(cx, self, click) }),
        \\    // A comment (that is, one that is long) stays, whatever (a, b, c) is in it.
        \\kit.segmented(cx, .{ .bind = &self.range })              // an enum's
    ,
        \\const short = f(1, 2);
        \\    kit.button(cx, .{
        \\        .text = "Click me",
        \\        .variant = .primary,
        \\        .on_click = .on0(cx, self, click),
        \\    }),
        \\    // A comment (that is, one that is long) stays, whatever (a, b, c) is in it.
        \\kit.segmented(cx, .{ .bind = &self.range }) // an enum's
    );
    try expectFold(60,
        \\return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(20) } }).children(.{
        \\}).child(ui.text(cx, .{ .style = .{ .color = .muted, .font_weight = 600 } }, title));
    ,
        \\return ui.col(cx, .{
        \\    .style = .{ .padding = .px(24), .gap = .px(20) },
        \\}).children(.{
        \\}).child(ui.text(cx, .{
        \\    .style = .{ .color = .muted, .font_weight = 600 },
        \\}, title));
    );
}

test "conditions and blocks are not lists" {
    try expectFold(40,
        \\if (something_long and other_things) return .{ .first = 1, .second = 2 };
        \\while (something_long and other_things) { f(1); g(2); }
        \\fn add(self: *Board, row: fn (@TypeOf(self), u8) *Element) void {
        \\kit.modal(cx, .{ .title = "Delete?", .on_close = cancel }, .{
    ,
        \\if (something_long and other_things) return .{
        \\    .first = 1,
        \\    .second = 2,
        \\};
        \\while (something_long and other_things) { f(1); g(2); }
        \\fn add(
        \\    self: *Board,
        \\    row: fn (@TypeOf(self), u8) *Element,
        \\) void {
        \\kit.modal(cx, .{
        \\    .title = "Delete?",
        \\    .on_close = cancel,
        \\}, .{
    );
}
