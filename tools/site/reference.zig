//! Reference pages made from the source: what a file has that is `pub`, with the comments on it.

const std = @import("std");
const html = @import("html.zig");

const Ast = std.zig.Ast;
const Allocator = std.mem.Allocator;

/// What of a file a page shows.
pub const Part = struct {
    file: []const u8,
    /// The name it is used by: `zui.App`. Without it the file's own comment opens the page.
    name: ?[]const u8 = null,
    /// The declaration in the file to show, instead of the file itself.
    of: ?[]const u8 = null,
    /// Of its declarations, only these; all when empty.
    only: []const []const u8 = &.{},
    /// Its fields, or none of them, for one whose fields are its own business.
    fields: bool = true,
    /// Of its fields, only these.
    only_fields: []const []const u8 = &.{},
    /// Other names some of its declarations are used by: `Options` as `ButtonOptions`.
    names: []const [2][]const u8 = &.{},
};

pub const Writing = struct {
    arena: Allocator,
    page: *html.Page,
    tree: Ast,
    part: Part,
    /// Within what the page is of, where the part's own choices no longer hold.
    inside: bool = false,

    pub fn write(arena: Allocator, page: *html.Page, source: [:0]const u8, part: Part) !void {
        const tree = try Ast.parse(arena, source, .{ .mode = .zig });
        if (tree.errors.len > 0) return error.InvalidSource;
        var self: Writing = .{ .arena = arena, .page = page, .tree = tree, .part = part };
        if (part.of) |name| {
            for (tree.rootDecls()) |node| if (self.nameOf(node)) |n| {
                if (std.mem.eql(u8, n, name)) return self.decl(node, part.name orelse name, 2);
            };
            std.log.err("{s} has no {s}", .{ part.file, name });
            return error.NotThere;
        }
        if (part.name) |name| try self.heading(name, 2);
        try self.prose(try self.fileComment());
        try self.members(tree.rootDecls(), part.name, if (part.name == null) 2 else 3);
    }

    fn heading(self: *Writing, name: []const u8, level: u8) !void {
        const id = name;
        try self.page.headings.append(self.arena, .{ .level = level, .id = id, .text = name });
        try self.page.w.print("<h{d} id=\"{s}\"><code>", .{ level, id });
        try html.escape(self.page.w, name);
        try self.page.w.print("</code><a class=\"anchor\" href=\"#{s}\" aria-label=\"Link to this section\">#</a></h{d}>\n", .{ id, level });
    }

    fn nameOf(self: *Writing, node: Ast.Node.Index) ?[]const u8 {
        var buffer: [1]Ast.Node.Index = undefined;
        if (self.tree.fullFnProto(&buffer, node)) |f| {
            if (f.visib_token == null) return null;
            return self.tree.tokenSlice(f.name_token orelse return null);
        }
        if (self.tree.fullVarDecl(node)) |v| {
            if (v.visib_token == null) return null;
            return self.tree.tokenSlice(v.ast.mut_token + 1);
        }
        return null;
    }

    fn members(self: *Writing, list: []const Ast.Node.Index, owner: ?[]const u8, level: u8) !void {
        const top = !self.inside;
        self.inside = true;
        if (!top or self.part.fields) try self.fields(list, if (top) self.part.only_fields else &.{});
        if (top) for (self.part.only) |name| {
            const there = for (list) |node| {
                if (std.mem.eql(u8, self.nameOf(node) orelse continue, name)) break true;
            } else false;
            if (there) continue;
            std.log.err("{s} has no {s}", .{ self.part.file, name });
            return error.NotThere;
        };
        // What is called first, then what it takes.
        for ([_]bool{ true, false }) |calls| for (list) |node| {
            const name = self.nameOf(node) orelse continue;
            var buffer: [1]Ast.Node.Index = undefined;
            if (top and (self.tree.fullFnProto(&buffer, node) != null) != calls) continue;
            if (!top and !calls) continue;
            if (top and self.part.only.len > 0 and !has(self.part.only, name)) continue;
            // Not for apps to call.
            if (has(&.{ "deinit", "format" }, name) and (try self.commentAbove(self.tree.firstToken(node))).len == 0) continue;
            var shown = name;
            for (self.part.names) |n| if (std.mem.eql(u8, n[0], name)) {
                shown = n[1];
            };
            try self.decl(node, if (owner) |o| try std.fmt.allocPrint(self.arena, "{s}.{s}", .{ o, shown }) else shown, level);
        };
    }

    fn decl(self: *Writing, node: Ast.Node.Index, name: []const u8, level: u8) anyerror!void {
        const tree = self.tree;
        const comment = try self.commentAbove(tree.firstToken(node));
        var buffer: [1]Ast.Node.Index = undefined;
        if (tree.fullFnProto(&buffer, node)) |f| {
            const proto = if (tree.nodeTag(node) == .fn_decl) tree.nodeData(node).node_and_node[0] else node;
            try self.heading(name, level);
            try self.signature(try self.oneLine(f.ast.fn_token, tree.lastToken(proto)));
            try self.prose(comment);
            if (tree.nodeTag(node) == .fn_decl) if (self.returned(tree.nodeData(node).node_and_node[1])) |made| {
                var two: [2]Ast.Node.Index = undefined;
                const c = tree.fullContainerDecl(&two, made).?;
                try self.members(c.ast.members, name, @min(level + 1, 5));
            };
            return;
        }
        const v = tree.fullVarDecl(node).?;
        const value = v.ast.init_node.unwrap();
        try self.heading(name, level);
        if (value) |init| {
            var two: [2]Ast.Node.Index = undefined;
            if (tree.fullContainerDecl(&two, init)) |c| {
                try self.prose(comment);
                return self.members(c.ast.members, name, @min(level + 1, 5));
            }
        }
        const text = try self.oneLine(v.ast.mut_token, tree.lastToken(node));
        const end = if (text.len > 160) std.mem.findScalar(u8, text, '=') orelse text.len else text.len;
        try self.signature(std.mem.trimEnd(u8, text[0..end], " "));
        try self.prose(comment);
    }

    /// The container a function that makes a type returns.
    fn returned(self: *Writing, body: Ast.Node.Index) ?Ast.Node.Index {
        var buffer: [2]Ast.Node.Index = undefined;
        const statements = self.tree.blockStatements(&buffer, body) orelse return null;
        for (statements) |s| if (self.tree.nodeTag(s) == .@"return") {
            const what = self.tree.nodeData(s).opt_node.unwrap() orelse continue;
            var two: [2]Ast.Node.Index = undefined;
            if (self.tree.fullContainerDecl(&two, what) != null) return what;
        };
        return null;
    }

    fn fields(self: *Writing, list: []const Ast.Node.Index, only: []const []const u8) !void {
        const w = self.page.w;
        var any = false;
        for (list) |node| {
            const f = self.tree.fullContainerField(node) orelse continue;
            const name = self.tree.tokenSlice(f.ast.main_token);
            if (only.len > 0 and !has(only, name)) continue;
            if (!any) try w.writeAll("<dl class=\"fields\">\n");
            any = true;
            try w.writeAll("<dt><code>");
            try html.code(self.arena, w, "zig", try self.oneLine(f.firstToken(), self.tree.lastToken(node)));
            try w.writeAll("</code></dt><dd>");
            try self.prose(try self.commentAbove(f.firstToken()));
            try w.writeAll("</dd>\n");
            try self.page.text.appendSlice(self.arena, name);
            try self.page.text.append(self.arena, ' ');
        }
        if (any) try w.writeAll("</dl>\n");
    }

    fn signature(self: *Writing, text: []const u8) !void {
        try self.page.w.writeAll("<pre class=\"signature\"><code>");
        try html.code(self.arena, self.page.w, "zig", try wrapped(self.arena, text));
        try self.page.w.writeAll("</code></pre>\n");
    }

    /// Source from one token to another, with the space in it closed up.
    fn oneLine(self: *Writing, first: Ast.TokenIndex, last: Ast.TokenIndex) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        var end: usize = self.tree.tokenStart(first);
        var t = first;
        while (t <= last) : (t += 1) {
            if (self.tree.tokenTag(t) == .doc_comment) continue;
            const start = self.tree.tokenStart(t);
            if (start > end) try out.append(self.arena, ' ');
            const s = self.tree.tokenSlice(t);
            try out.appendSlice(self.arena, s);
            end = start + s.len;
        }
        return std.mem.trimEnd(u8, out.items, ";,");
    }

    /// The `///` lines before `token`.
    fn commentAbove(self: *Writing, token: Ast.TokenIndex) ![]const u8 {
        var first = token;
        while (first > 0 and self.tree.tokenTag(first - 1) == .doc_comment) first -= 1;
        return self.commentLines(first, token);
    }

    fn commentLines(self: *Writing, first: Ast.TokenIndex, end: Ast.TokenIndex) ![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        for (first..end) |t| {
            const s = self.tree.tokenSlice(@intCast(t))[3..];
            try out.appendSlice(self.arena, if (s.len > 0 and s[0] == ' ') s[1..] else s);
            try out.append(self.arena, '\n');
        }
        return out.items;
    }

    fn fileComment(self: *Writing) ![]const u8 {
        var end: Ast.TokenIndex = 0;
        while (self.tree.tokenTag(end) == .container_doc_comment) end += 1;
        return self.commentLines(0, end);
    }

    fn prose(self: *Writing, text: []const u8) !void {
        if (text.len == 0) return;
        try self.page.write(try fenced(self.arena, text), false);
    }
};

fn has(list: []const []const u8, name: []const u8) bool {
    for (list) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

/// Puts the code in comments, which is indented by two or more after an empty line, in fences.
fn fenced(arena: Allocator, text: []const u8) ![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var it = std.mem.splitScalar(u8, std.mem.trimEnd(u8, text, "\n"), '\n');
    var blank = true;
    var indent: usize = 0;
    // Empty lines, which belong to the code only if more of it follows.
    var held: usize = 0;
    while (it.next()) |line| {
        const spaces = line.len - std.mem.trimStart(u8, line, " ").len;
        if (line.len == 0) {
            blank = true;
            held += 1;
            continue;
        }
        if (indent > 0 and spaces < indent) {
            try out.appendSlice(arena, "```\n");
            indent = 0;
        }
        try out.appendNTimes(arena, '\n', held);
        held = 0;
        if (indent == 0 and blank and spaces >= 2) {
            indent = spaces;
            try out.appendSlice(arena, "```zig\n");
        }
        try out.appendSlice(arena, line[@min(indent, spaces)..]);
        try out.append(arena, '\n');
        blank = false;
    }
    if (indent > 0) try out.appendSlice(arena, "```\n");
    return out.items;
}

/// A long function's parameters each on its line.
fn wrapped(arena: Allocator, text: []const u8) ![]const u8 {
    if (text.len <= 88 or !std.mem.startsWith(u8, text, "fn ")) return text;
    var out: std.ArrayList(u8) = .empty;
    var depth: usize = 0;
    var done = false;
    for (text, 0..) |ch, i| {
        const outer = !done and (depth == 1);
        if (ch == ')' or ch == '}' or ch == ']') depth -= 1;
        if (outer and depth == 0) {
            try out.appendSlice(arena, ",\n");
            done = true;
        }
        if (outer and ch == ' ' and text[i - 1] == ',') {
            try out.appendSlice(arena, "\n    ");
            continue;
        }
        try out.append(arena, ch);
        if (ch == '(' or ch == '{' or ch == '[') {
            depth += 1;
            if (depth == 1 and !done) try out.appendSlice(arena, "\n    ");
        }
    }
    return out.items;
}

test "code in a comment is fenced, and a list's lines are not" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    try std.testing.expectEqualStrings("Like\n\n```zig\na(b);\n\n  c;\n```\n\n- one\n  more\n", try fenced(arena.allocator(), "Like\n\n  a(b);\n\n    c;\n\n- one\n  more\n"));
}

test "a long signature is broken at its parameters" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const text = "fn list(cx: *RenderCx, opts: Options, ctx: anytype, comptime row: fn (@TypeOf(ctx), *RenderCx, Row) *Element) *Element";
    try std.testing.expectEqualStrings(
        \\fn list(
        \\    cx: *RenderCx,
        \\    opts: Options,
        \\    ctx: anytype,
        \\    comptime row: fn (@TypeOf(ctx), *RenderCx, Row) *Element,
        \\) *Element
    , try wrapped(arena.allocator(), text));
}

test "what is public shows with its comments" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var w: std.Io.Writer.Allocating = .init(arena.allocator());
    var page: html.Page = .{ .arena = arena.allocator(), .w = &w.writer };
    try Writing.write(arena.allocator(), &page,
        \\//! A file.
        \\/// How it goes.
        \\pub const Options = struct {
        \\    /// How wide.
        \\    width: f32 = 1,
        \\    pub fn double(o: Options) f32 { return o.width * 2; }
        \\};
        \\const hidden = 1;
        \\pub fn Of(comptime T: type) type { return struct { value: T }; }
    , .{ .file = "x.zig", .names = &.{.{ "Options", "BoxOptions" }} });
    var names: std.ArrayList(u8) = .empty;
    for (page.headings.items) |h| try names.print(arena.allocator(), "{s} ", .{h.text});
    try std.testing.expectEqualStrings("Of BoxOptions BoxOptions.double ", names.items);
    for ([_][]const u8{ "How it goes.", "How wide.", "value: " }) |s| try std.testing.expect(std.mem.find(u8, w.written(), s) != null);
}
