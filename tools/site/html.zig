//! HTML from text, code and Markdown.

const std = @import("std");
const markdown = @import("markdown");
const syntax = @import("syntax");
const fold = @import("fold.zig").fold;

const Writer = std.Io.Writer;
const Allocator = std.mem.Allocator;

pub fn escape(w: *Writer, s: []const u8) Writer.Error!void {
    for (s) |ch| switch (ch) {
        '<' => try w.writeAll("&lt;"),
        '>' => try w.writeAll("&gt;"),
        '&' => try w.writeAll("&amp;"),
        '"' => try w.writeAll("&quot;"),
        else => try w.writeByte(ch),
    };
}

/// `s` as the id of a heading: lowercase words joined by dashes.
pub fn slug(arena: Allocator, s: []const u8) error{OutOfMemory}![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    for (s) |ch| {
        if (std.ascii.isAlphanumeric(ch) or ch == '_' or ch == '.') {
            try out.append(arena, std.ascii.toLower(ch));
        } else if (out.items.len > 0 and out.items[out.items.len - 1] != '-') try out.append(arena, '-');
    }
    return std.mem.trim(u8, out.items, "-");
}

/// Code with a span around each token that has a color.
pub fn code(arena: Allocator, w: *Writer, lang: []const u8, text: []const u8) !void {
    var tokens: std.ArrayList(syntax.Token) = .empty;
    try syntax.tokenize(arena, syntax.languageFor(lang), text, &tokens);
    var at: usize = 0;
    for (tokens.items) |t| {
        if (t.kind == .plain) continue;
        try escape(w, text[at..t.start]);
        try w.print("<span class=\"{t}\">", .{t.kind});
        try escape(w, text[t.start..t.end]);
        try w.writeAll("</span>");
        at = t.end;
    }
    try escape(w, text[at..]);
}

pub const Heading = struct { level: u8, id: []const u8, text: []const u8 };

/// Writes Markdown, and tells of what is in it.
pub const Page = struct {
    arena: Allocator,
    w: *Writer,
    /// Added to every heading's level.
    deeper: u8 = 0,
    /// The most characters in a line of Zig.
    columns: usize = 80,
    headings: std.ArrayList(Heading) = .empty,
    /// What its links go to, to check.
    links: std.ArrayList([]const u8) = .empty,
    /// Its text, to search.
    text: std.ArrayList(u8) = .empty,
    /// Writes a code block of a language of the site's own, or says it is not one.
    special: ?*const fn (page: *Page, lang: []const u8, text: []const u8) anyerror!bool = null,
    ctx: ?*anyopaque = null,

    pub fn write(p: *Page, source: []const u8, typographer: bool) !void {
        const doc = try markdown.parse(p.arena, source, .{ .typographer = typographer, .autolinks = false });
        try p.blocks(&doc, doc.blocks, false);
    }

    fn blocks(p: *Page, doc: *const markdown.Document, list: []const markdown.Block, tight: bool) anyerror!void {
        for (list) |b| switch (b) {
            .paragraph => |spans| {
                if (!tight) try p.w.writeAll("<p>");
                try p.run(doc, spans);
                try p.w.writeAll(if (tight) "\n" else "</p>\n");
            },
            .heading => |h| {
                const level = @min(h.level + p.deeper, 6);
                var plain: std.ArrayList(u8) = .empty;
                for (h.spans) |s| try plain.appendSlice(p.arena, s.text);
                const id = try slug(p.arena, plain.items);
                if (level > 1) try p.headings.append(p.arena, .{ .level = level, .id = id, .text = plain.items });
                try p.w.print("<h{d} id=\"{s}\">", .{ level, id });
                try p.run(doc, h.spans);
                if (level > 1) try p.w.print("<a class=\"anchor\" href=\"#{s}\" aria-label=\"Link to this section\">#</a>", .{id});
                try p.w.print("</h{d}>\n", .{level});
            },
            .code => |c| {
                if (p.special) |f| if (try f(p, c.lang, c.text)) continue;
                try p.codeBlock(c.lang, c.text);
            },
            .quote => |q| {
                if (q.callout) |c| try p.w.print("<aside class=\"{t}\"><strong>{s}</strong>\n", .{ c, c.label() }) else try p.w.writeAll("<blockquote>\n");
                try p.blocks(doc, q.blocks, false);
                try p.w.writeAll(if (q.callout != null) "</aside>\n" else "</blockquote>\n");
            },
            .list => |l| {
                try p.w.writeAll(if (l.ordered) "<ol>\n" else "<ul>\n");
                for (l.items) |item| {
                    try p.w.writeAll("<li>");
                    try p.blocks(doc, item.blocks, l.tight);
                    try p.w.writeAll("</li>\n");
                }
                try p.w.writeAll(if (l.ordered) "</ol>\n" else "</ul>\n");
            },
            .table => |t| {
                try p.w.writeAll("<div class=\"wide\"><table><thead>");
                for (t.head) |cells| try p.row(doc, cells, "th");
                try p.w.writeAll("</thead><tbody>");
                for (t.body) |cells| try p.row(doc, cells, "td");
                try p.w.writeAll("</tbody></table></div>\n");
            },
            .image => |i| {
                const img = doc.images[i];
                try p.w.writeAll("<p><img src=\"");
                try escape(p.w, img.src);
                try p.w.writeAll("\" alt=\"");
                try escape(p.w, img.alt);
                try p.w.writeAll("\"></p>\n");
            },
            .rule => try p.w.writeAll("<hr>\n"),
        };
    }

    pub fn codeBlock(p: *Page, lang: []const u8, text: []const u8) !void {
        const whole = std.mem.trimEnd(u8, text, "\n");
        try p.w.writeAll("<div class=\"code\"><pre><code>");
        try code(p.arena, p.w, lang, if (std.mem.eql(u8, lang, "zig")) try fold(p.arena, whole, p.columns) else whole);
        try p.w.writeAll("</code></pre></div>\n");
    }

    fn row(p: *Page, doc: *const markdown.Document, cells: markdown.Row, tag: []const u8) !void {
        try p.w.writeAll("<tr>");
        for (cells) |cell| {
            try p.w.print("<{s}>", .{tag});
            try p.run(doc, cell);
            try p.w.print("</{s}>", .{tag});
        }
        try p.w.writeAll("</tr>");
    }

    fn run(p: *Page, doc: *const markdown.Document, list: []const markdown.Span) !void {
        for (list) |s| {
            if (s.link) |l| {
                const href = doc.links[l].href;
                try p.links.append(p.arena, try p.arena.dupe(u8, href));
                try p.w.writeAll("<a href=\"");
                try escape(p.w, href);
                try p.w.writeAll("\">");
            }
            if (s.strong) try p.w.writeAll("<strong>");
            if (s.em) try p.w.writeAll("<em>");
            if (s.code) try p.w.writeAll("<code>");
            try escape(p.w, s.text);
            if (s.code) try p.w.writeAll("</code>");
            if (s.em) try p.w.writeAll("</em>");
            if (s.strong) try p.w.writeAll("</strong>");
            if (s.link != null) try p.w.writeAll("</a>");
            try p.text.appendSlice(p.arena, s.text);
        }
        try p.text.append(p.arena, ' ');
    }
};

test "code is escaped and colored" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var w: Writer.Allocating = .init(arena.allocator());
    try code(arena.allocator(), &w.writer, "zig", "const a = 1 < 2;");
    try std.testing.expect(std.mem.startsWith(u8, w.written(), "<span class=\"keyword\">const</span> a = "));
    try std.testing.expect(std.mem.find(u8, w.written(), "&lt;") != null);
}

test "headings get ids, and links are kept to check" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var w: Writer.Allocating = .init(arena.allocator());
    var p: Page = .{ .arena = arena.allocator(), .w = &w.writer };
    try p.write("## Two words\n\nSee [that](views.html).", true);
    try std.testing.expectEqualStrings("two-words", p.headings.items[0].id);
    try std.testing.expectEqualStrings("views.html", p.links.items[0]);
}
