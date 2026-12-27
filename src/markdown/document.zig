//! Markdown (CommonMark with GitHub's tables, strikethrough, task lists, autolinks and
//! callouts) parsed with md4c into a document of blocks and styled spans, which a view
//! turns into elements (`kit.markdown`).

const std = @import("std");
const utf8 = @import("core").utf8;

pub const Document = struct {
    arena: std.heap.ArenaAllocator,
    blocks: []const Block = &.{},
    links: []const Link = &.{},
    images: []const Image = &.{},

    pub fn deinit(self: *Document) void {
        self.arena.deinit();
        self.* = undefined;
    }
};

pub const Block = union(enum) {
    paragraph: []const Span,
    heading: Heading,
    code: Code,
    quote: Quote,
    list: List,
    table: Table,
    /// A paragraph of an image alone: `images[i]`.
    image: u32,
    rule,
};

pub const Heading = struct { level: u8, spans: []const Span };

pub const Code = struct {
    /// The fence's first word: `zig`, `cpp`; empty for indented code.
    lang: []const u8,
    text: []const u8,
};

pub const Quote = struct {
    blocks: []const Block,
    /// GitHub's alerts: `> [!NOTE]` on the quote's first line, which is taken out.
    callout: ?Callout = null,
};

pub const Callout = enum {
    note,
    tip,
    important,
    warning,
    caution,

    pub fn label(c: Callout) []const u8 {
        return switch (c) {
            .note => "Note",
            .tip => "Tip",
            .important => "Important",
            .warning => "Warning",
            .caution => "Caution",
        };
    }
};

pub const List = struct {
    ordered: bool,
    start: u32 = 1,
    /// Items without blank lines between them, whose paragraphs show without spacing.
    tight: bool = true,
    items: []const Item,
};

pub const Item = struct {
    blocks: []const Block,
    /// A task list item's box: checked or not.
    task: ?bool = null,
};

pub const Table = struct {
    columns: []const Align,
    head: []const Row,
    body: []const Row,
};

pub const Align = enum { default, left, center, right };

/// A row's cells, each a run of spans.
pub const Row = []const []const Span;

/// A run of text in one style. A hard line break is a `\n` in `text`.
pub const Span = struct {
    text: []const u8,
    strong: bool = false,
    em: bool = false,
    code: bool = false,
    strike: bool = false,
    /// `links[i]`.
    link: ?u32 = null,
    /// An image inside text: `images[i]`, with its alt text as `text`.
    image: ?u32 = null,

    fn sameStyle(a: Span, b: Span) bool {
        return a.strong == b.strong and a.em == b.em and a.code == b.code and a.strike == b.strike and
            a.link == b.link and a.image == null and b.image == null;
    }
};

pub const Link = struct { href: []const u8, title: []const u8 = "" };

pub const Image = struct { src: []const u8, alt: []const u8 = "", title: []const u8 = "" };

pub const Options = struct {
    /// URLs, `www.` and e-mail addresses in text become links.
    autolinks: bool = true,
    tables: bool = true,
    strikethrough: bool = true,
    tasks: bool = true,
    /// GitHub's `> [!NOTE]` alerts.
    callouts: bool = true,
    /// Curly quotes, en and em dashes for `--` and `---`, and an ellipsis for `...`, as
    /// markdown-it's typographer.
    typographer: bool = true,
};

pub const Error = error{ OutOfMemory, InvalidMarkdown };

/// Parses `source` into a document that owns its memory.
pub fn parse(gpa: std.mem.Allocator, source: []const u8, opts: Options) Error!Document {
    var doc: Document = .{ .arena = .init(gpa) };
    errdefer doc.arena.deinit();
    var b: Builder = .{ .arena = doc.arena.allocator(), .opts = opts };
    try b.open(.doc);
    var flags: c_uint = md_flag_nohtml;
    if (opts.autolinks) flags |= md_flag_permissive_autolinks;
    if (opts.tables) flags |= md_flag_tables;
    if (opts.strikethrough) flags |= md_flag_strikethrough;
    if (opts.tasks) flags |= md_flag_tasklists;
    const parser: MdParser = .{
        .flags = flags,
        .enter_block = Builder.enterBlock,
        .leave_block = Builder.leaveBlock,
        .enter_span = Builder.enterSpan,
        .leave_span = Builder.leaveSpan,
        .text = Builder.onText,
    };
    const size = std.math.cast(c_uint, source.len) orelse return error.InvalidMarkdown;
    if (md_parse(source.ptr, size, &parser, &b) != 0) return b.failed orelse error.InvalidMarkdown;
    if (b.failed) |e| return e;
    doc.blocks = b.stack.items[0].blocks.items;
    doc.links = b.links.items;
    doc.images = b.images.items;
    return doc;
}

// md4c, as `md4c.h` declares it.
const MdParser = extern struct {
    abi_version: c_uint = 0,
    flags: c_uint,
    enter_block: *const fn (c_int, ?*anyopaque, ?*anyopaque) callconv(.c) c_int,
    leave_block: *const fn (c_int, ?*anyopaque, ?*anyopaque) callconv(.c) c_int,
    enter_span: *const fn (c_int, ?*anyopaque, ?*anyopaque) callconv(.c) c_int,
    leave_span: *const fn (c_int, ?*anyopaque, ?*anyopaque) callconv(.c) c_int,
    text: *const fn (c_int, [*]const u8, c_uint, ?*anyopaque) callconv(.c) c_int,
    debug_log: ?*const fn ([*:0]const u8, ?*anyopaque) callconv(.c) void = null,
    syntax: ?*const fn () callconv(.c) void = null,
};
const MdAttribute = extern struct {
    text: ?[*]const u8,
    size: c_uint,
    /// Null for an empty attribute, as a link without a title.
    substr_types: ?[*]const c_int,
    substr_offsets: ?[*]const c_uint,
};
const UlDetail = extern struct { is_tight: c_int, mark: u8 };
const OlDetail = extern struct { start: c_uint, is_tight: c_int, mark_delimiter: u8 };
const LiDetail = extern struct { is_task: c_int, task_mark: u8, task_mark_offset: c_uint };
const HDetail = extern struct { level: c_uint };
const CodeDetail = extern struct { info: MdAttribute, lang: MdAttribute, fence_char: u8 };
const TdDetail = extern struct { alignment: c_int };
const ADetail = extern struct { href: MdAttribute, title: MdAttribute, is_autolink: c_int };
const ImgDetail = extern struct { src: MdAttribute, title: MdAttribute };
const EntityC = extern struct { name: [*:0]const u8, codepoints: [2]c_uint };

extern fn md_parse(text: [*]const u8, size: c_uint, parser: *const MdParser, userdata: ?*anyopaque) c_int;
extern fn entity_lookup(name: [*]const u8, name_size: usize) ?*const EntityC;

const md_flag_permissive_autolinks: c_uint = 0x0004 | 0x0008 | 0x0400;
const md_flag_nohtml: c_uint = 0x0020 | 0x0040;
const md_flag_tables: c_uint = 0x0100;
const md_flag_strikethrough: c_uint = 0x0200;
const md_flag_tasklists: c_uint = 0x0800;

const BlockType = enum(c_int) { doc, quote, ul, ol, li, hr, h, code, html, p, table, thead, tbody, tr, th, td, _ };
const SpanType = enum(c_int) { em, strong, a, img, code, del, latexmath, latexmath_display, wikilink, u, _ };
const TextType = enum(c_int) { normal, nullchar, br, softbr, entity, code, html, latexmath, _ };

/// An open block, gathering what goes in it.
const Open = struct {
    kind: BlockType,
    blocks: std.ArrayList(Block) = .empty,
    spans: std.ArrayList(Span) = .empty,
    /// The last span's text, while it grows.
    tail: std.ArrayList(u8) = .empty,
    items: std.ArrayList(Item) = .empty,
    rows: std.ArrayList(Row) = .empty,
    cells: std.ArrayList([]const Span) = .empty,
    columns: std.ArrayList(Align) = .empty,
    head_rows: usize = 0,
    in_head: bool = false,
    code: std.ArrayList(u8) = .empty,
    lang: []const u8 = "",
    level: u8 = 0,
    start: u32 = 1,
    tight: bool = true,
    task: ?bool = null,
};

const Builder = struct {
    arena: std.mem.Allocator,
    opts: Options,
    stack: std.ArrayList(Open) = .empty,
    links: std.ArrayList(Link) = .empty,
    images: std.ArrayList(Image) = .empty,
    /// How deep in each the text is: any depth, as `**` may nest hundreds deep.
    strong: u32 = 0,
    em: u32 = 0,
    code: u32 = 0,
    strike: u32 = 0,
    link_stack: std.ArrayList(u32) = .empty,
    /// The images the text is inside, each with where its alt text starts in `alt`.
    image_stack: std.ArrayList(struct { image: u32, from: usize }) = .empty,
    alt: std.ArrayList(u8) = .empty,
    /// The last character written to text, for curly quotes.
    prev: u21 = ' ',
    failed: ?Error = null,
    /// How many quotes and lists the text is in.
    depth: u32 = 0,

    /// Past this, what nests deeper goes in what is around it, as no one reads that deep and
    /// each level takes stack to show.
    const max_depth = 100;

    fn nests(kind: BlockType) bool {
        return kind == .quote or kind == .ul or kind == .ol;
    }

    fn of(ud: ?*anyopaque) *Builder {
        return @ptrCast(@alignCast(ud.?));
    }

    fn open(b: *Builder, kind: BlockType) Error!void {
        try b.stack.append(b.arena, .{ .kind = kind });
    }

    fn top(b: *Builder) *Open {
        return &b.stack.items[b.stack.items.len - 1];
    }

    fn enterBlock(t: c_int, detail: ?*anyopaque, ud: ?*anyopaque) callconv(.c) c_int {
        const b = of(ud);
        b.enter(@fromBackingInt(@intCast(t)), detail) catch |e| {
            b.failed = e;
            return 1;
        };
        return 0;
    }

    fn enter(b: *Builder, kind: BlockType, detail: ?*anyopaque) Error!void {
        if (kind == .doc) return;
        try b.itemText(b.top());
        if (nests(kind)) b.depth += 1;
        if (b.depth > max_depth and (nests(kind) or kind == .li)) return;
        try b.open(kind);
        const o = b.top();
        b.prev = ' ';
        switch (kind) {
            .h => o.level = @intCast(@as(*const HDetail, @ptrCast(@alignCast(detail.?))).level),
            .ul => o.tight = @as(*const UlDetail, @ptrCast(@alignCast(detail.?))).is_tight != 0,
            .ol => {
                const d: *const OlDetail = @ptrCast(@alignCast(detail.?));
                o.tight = d.is_tight != 0;
                o.start = d.start;
            },
            .li => {
                const d: *const LiDetail = @ptrCast(@alignCast(detail.?));
                if (d.is_task != 0) o.task = d.task_mark != ' ';
            },
            .code => {
                const d: *const CodeDetail = @ptrCast(@alignCast(detail.?));
                o.lang = try b.attribute(d.lang);
            },
            .thead => b.parentOf(.table).in_head = true,
            .tbody => b.parentOf(.table).in_head = false,
            .th, .td => {
                const d: *const TdDetail = @ptrCast(@alignCast(detail.?));
                const table = b.parentOf(.table);
                const tr = b.parentOf(.tr);
                if (table.head_rows == 0 and table.in_head and tr.cells.items.len == table.columns.items.len) {
                    try table.columns.append(b.arena, switch (d.alignment) {
                        1 => .left,
                        2 => .center,
                        3 => .right,
                        else => .default,
                    });
                }
            },
            else => {},
        }
    }

    /// A tight item's text comes without a paragraph around it: it becomes one, before the
    /// block that follows it. That of an item nested too deep comes to the quote it is in.
    fn itemText(b: *Builder, o: *Open) Error!void {
        if ((o.kind != .li and o.kind != .quote) or o.spans.items.len == 0) return;
        try o.blocks.append(b.arena, paragraph(o.spans.items));
        o.spans = .empty;
        o.tail = .empty;
    }

    /// The innermost open block of `kind`.
    fn parentOf(b: *Builder, kind: BlockType) *Open {
        var i = b.stack.items.len;
        while (i > 0) {
            i -= 1;
            if (b.stack.items[i].kind == kind) return &b.stack.items[i];
        }
        unreachable;
    }

    fn leaveBlock(t: c_int, _: ?*anyopaque, ud: ?*anyopaque) callconv(.c) c_int {
        const b = of(ud);
        b.leave(@fromBackingInt(@intCast(t))) catch |e| {
            b.failed = e;
            return 1;
        };
        return 0;
    }

    fn leave(b: *Builder, kind: BlockType) Error!void {
        if (kind == .doc) return;
        try b.itemText(b.top());
        const deep = b.depth > max_depth and (nests(kind) or kind == .li);
        if (nests(kind)) b.depth -= 1;
        if (deep) return;
        const o = b.stack.pop().?;
        const parent = b.top();
        const block: ?Block = switch (kind) {
            .p => paragraph(o.spans.items),
            .h => .{ .heading = .{ .level = o.level, .spans = o.spans.items } },
            .code => .{ .code = .{ .lang = o.lang, .text = trimEnd(o.code.items) } },
            .quote => try b.quote(o.blocks.items),
            .ul, .ol => .{ .list = .{ .ordered = kind == .ol, .start = o.start, .tight = o.tight, .items = o.items.items } },
            .hr => .rule,
            .table => .{ .table = .{ .columns = o.columns.items, .head = o.rows.items[0..o.head_rows], .body = o.rows.items[o.head_rows..] } },
            .li => {
                try parent.items.append(b.arena, .{ .blocks = o.blocks.items, .task = o.task });
                return;
            },
            .tr => {
                const table = b.parentOf(.table);
                try table.rows.append(b.arena, o.cells.items);
                if (table.in_head) table.head_rows += 1;
                return;
            },
            .th, .td => {
                try parent.cells.append(b.arena, o.spans.items);
                return;
            },
            else => null,
        };
        if (block) |bl| try parent.blocks.append(b.arena, bl);
    }

    fn paragraph(spans: []const Span) Block {
        var image: ?u32 = null;
        for (spans) |sp| {
            if (sp.image) |i| {
                if (image != null) return .{ .paragraph = spans };
                image = i;
            } else if (std.mem.trim(u8, sp.text, " \n").len > 0) return .{ .paragraph = spans };
        }
        return if (image) |i| .{ .image = i } else .{ .paragraph = spans };
    }

    /// A quote, or a callout when its first paragraph opens with `[!KIND]`.
    fn quote(b: *Builder, blocks: []const Block) Error!Block {
        if (!b.opts.callouts or blocks.len == 0 or blocks[0] != .paragraph) return .{ .quote = .{ .blocks = blocks } };
        const spans = blocks[0].paragraph;
        if (spans.len == 0 or !spans[0].sameStyle(.{ .text = "" })) return .{ .quote = .{ .blocks = blocks } };
        const first_text = spans[0].text;
        const kinds = [_]struct { []const u8, Callout }{ .{ "[!NOTE]", .note }, .{ "[!TIP]", .tip }, .{ "[!IMPORTANT]", .important }, .{ "[!WARNING]", .warning }, .{ "[!CAUTION]", .caution } };
        for (kinds) |k| if (first_text.len >= k[0].len and std.ascii.eqlIgnoreCase(first_text[0..k[0].len], k[0])) {
            const after = first_text[k[0].len..];
            // Only its own word: `[!NOTE]s` is text.
            if (if (after.len > 0) after[0] != ' ' and after[0] != '\n' else spans.len > 1) break;
            const rest = std.mem.trimStart(u8, after, " \n");
            var first = try b.arena.dupe(Span, spans);
            first[0].text = rest;
            const kept: []const Span = if (rest.len == 0) first[1..] else first;
            var out = try b.arena.dupe(Block, blocks);
            if (kept.len == 0) {
                out = out[1..];
            } else out[0] = .{ .paragraph = kept };
            return .{ .quote = .{ .blocks = out, .callout = k[1] } };
        };
        return .{ .quote = .{ .blocks = blocks } };
    }

    fn enterSpan(t: c_int, detail: ?*anyopaque, ud: ?*anyopaque) callconv(.c) c_int {
        const b = of(ud);
        b.span(@fromBackingInt(@intCast(t)), detail, true) catch |e| {
            b.failed = e;
            return 1;
        };
        return 0;
    }

    fn leaveSpan(t: c_int, detail: ?*anyopaque, ud: ?*anyopaque) callconv(.c) c_int {
        const b = of(ud);
        b.span(@fromBackingInt(@intCast(t)), detail, false) catch |e| {
            b.failed = e;
            return 1;
        };
        return 0;
    }

    fn span(b: *Builder, kind: SpanType, detail: ?*anyopaque, in: bool) Error!void {
        switch (kind) {
            .strong => b.strong = if (in) b.strong +| 1 else b.strong -| 1,
            .em, .u => b.em = if (in) b.em +| 1 else b.em -| 1,
            .code => b.code = if (in) b.code +| 1 else b.code -| 1,
            .del => b.strike = if (in) b.strike +| 1 else b.strike -| 1,
            .a => if (in) {
                const d: *const ADetail = @ptrCast(@alignCast(detail.?));
                try b.links.append(b.arena, .{ .href = try b.attribute(d.href), .title = try b.attribute(d.title) });
                try b.link_stack.append(b.arena, @intCast(b.links.items.len - 1));
            } else {
                _ = b.link_stack.pop();
            },
            .img => if (in) {
                const d: *const ImgDetail = @ptrCast(@alignCast(detail.?));
                try b.images.append(b.arena, .{ .src = try b.attribute(d.src), .title = try b.attribute(d.title) });
                try b.image_stack.append(b.arena, .{ .image = @intCast(b.images.items.len - 1), .from = b.alt.items.len });
            } else if (b.image_stack.pop()) |at| {
                const alt = try b.arena.dupe(u8, b.alt.items[at.from..]);
                b.images.items[at.image].alt = alt;
                // One in another's alt text is only text there.
                if (b.image_stack.items.len > 0) return;
                b.alt.clearRetainingCapacity();
                try b.top().spans.append(b.arena, .{ .text = alt, .image = at.image, .link = b.currentLink() });
            },
            else => {},
        }
    }

    fn currentLink(b: *const Builder) ?u32 {
        return if (b.link_stack.items.len > 0) b.link_stack.items[b.link_stack.items.len - 1] else null;
    }

    fn onText(t: c_int, ptr: [*]const u8, size: c_uint, ud: ?*anyopaque) callconv(.c) c_int {
        const b = of(ud);
        b.text(@fromBackingInt(@intCast(t)), ptr[0..size]) catch |e| {
            b.failed = e;
            return 1;
        };
        return 0;
    }

    fn text(b: *Builder, kind: TextType, s: []const u8) Error!void {
        const o = b.top();
        if (o.kind == .code) return o.code.appendSlice(b.arena, s);
        var buf: [8]u8 = undefined;
        const piece: []const u8 = switch (kind) {
            .softbr => " ",
            .br => "\n",
            .nullchar => "\u{FFFD}",
            .entity => decodeEntity(s, &buf),
            .html => return,
            else => s,
        };
        if (b.image_stack.items.len > 0) return b.alt.appendSlice(b.arena, piece);
        const smart = b.opts.typographer and b.code == 0 and kind == .normal;
        const out = if (smart) try b.typography(piece) else piece;
        if (out.len > 0) b.prev = lastCodepoint(out);
        const sp: Span = .{ .text = out, .strong = b.strong > 0, .em = b.em > 0, .code = b.code > 0, .strike = b.strike > 0, .link = b.currentLink() };
        // Pieces in the same style join, so a paragraph is a few spans.
        if (o.spans.items.len > 0) {
            const last = &o.spans.items[o.spans.items.len - 1];
            if (last.sameStyle(sp)) {
                try o.tail.appendSlice(b.arena, out);
                last.text = o.tail.items;
                return;
            }
        }
        o.tail = .empty;
        try o.tail.appendSlice(b.arena, out);
        try o.spans.append(b.arena, sp);
        o.spans.items[o.spans.items.len - 1].text = o.tail.items;
    }

    fn lastCodepoint(s: []const u8) u21 {
        return utf8.last(s).cp;
    }

    /// Whether a quote after `c` opens: after a space, an opening bracket, a dash or another
    /// opening quote.
    fn opensAfter(c: u21) bool {
        return switch (c) {
            ' ', '\t', '\n', '(', '[', '{', '-', 0xA0, 0x2013, 0x2014, 0x2018, 0x201C => true,
            else => false,
        };
    }

    /// Curly quotes, dashes and ellipses in `s`.
    fn typography(b: *Builder, s: []const u8) Error![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        var prev = b.prev;
        var i: usize = 0;
        while (i < s.len) {
            const ch = s[i];
            if (std.mem.startsWith(u8, s[i..], "---")) {
                try out.appendSlice(b.arena, "\u{2014}");
                i += 3;
                prev = '-';
                continue;
            }
            if (std.mem.startsWith(u8, s[i..], "--")) {
                try out.appendSlice(b.arena, "\u{2013}");
                i += 2;
                prev = '-';
                continue;
            }
            if (std.mem.startsWith(u8, s[i..], "...")) {
                try out.appendSlice(b.arena, "\u{2026}");
                i += 3;
                prev = '.';
                continue;
            }
            if (ch == '"' or ch == '\'') {
                const opening = opensAfter(prev);
                const q = if (ch == '"')
                    (if (opening) "\u{201C}" else "\u{201D}")
                else
                    (if (opening) "\u{2018}" else "\u{2019}");
                try out.appendSlice(b.arena, q);
                prev = lastCodepoint(q);
                i += 1;
                continue;
            }
            const c = utf8.at(s, i);
            try out.appendSlice(b.arena, s[i..][0..c.len]);
            prev = c.cp;
            i += c.len;
        }
        return out.items;
    }

    /// An attribute's text, its entities decoded.
    fn attribute(b: *Builder, a: MdAttribute) Error![]const u8 {
        const t = a.text orelse return "";
        if (a.size == 0) return "";
        const offsets = a.substr_offsets orelse return t[0..a.size];
        const types = a.substr_types orelse return t[0..a.size];
        var out: std.ArrayList(u8) = .empty;
        var k: usize = 0;
        while (offsets[k] < a.size) : (k += 1) {
            const piece = t[offsets[k]..offsets[k + 1]];
            var buf: [8]u8 = undefined;
            const kind: TextType = @fromBackingInt(@intCast(types[k]));
            try out.appendSlice(b.arena, switch (kind) {
                .entity => decodeEntity(piece, &buf),
                .nullchar => "\u{FFFD}",
                else => piece,
            });
        }
        return out.items;
    }
};

fn trimEnd(s: []const u8) []const u8 {
    return std.mem.trimEnd(u8, s, "\n");
}

/// `&amp;`, `&#38;` or `&#x26;` as UTF-8 in `buf`; the entity itself when unknown.
fn decodeEntity(s: []const u8, buf: *[8]u8) []const u8 {
    if (s.len < 3 or s[0] != '&' or s[s.len - 1] != ';') return s;
    const body = s[1 .. s.len - 1];
    var cps: [2]u21 = .{ 0, 0 };
    if (body[0] == '#') {
        const hex = body.len > 1 and (body[1] == 'x' or body[1] == 'X');
        const digits = if (hex) body[2..] else body[1..];
        const v = std.fmt.parseInt(u32, digits, if (hex) 16 else 10) catch return s;
        cps[0] = if (v == 0 or v > 0x10FFFF or (v >= 0xD800 and v <= 0xDFFF)) 0xFFFD else @intCast(v);
    } else {
        const e = entity_lookup(s.ptr, s.len) orelse return s;
        cps = .{ @intCast(e.codepoints[0]), @intCast(e.codepoints[1]) };
    }
    var n: usize = 0;
    for (cps) |cp| if (cp != 0) {
        n += std.unicode.utf8Encode(cp, buf[n..]) catch return s;
    };
    return buf[0..n];
}

const testing = std.testing;

test "blocks, spans, links and images" {
    var doc = try parse(testing.allocator,
        \\# Title *here*
        \\
        \\Some **bold**, _em_, `code` and ~~gone~~ with a [link](https://x.dev "X") &amp; www.zig.dev.
        \\Line one\
        \\line two.
        \\
        \\![a cat](cat.png)
        \\
        \\---
    , .{});
    defer doc.deinit();
    try testing.expectEqual(@as(usize, 4), doc.blocks.len);
    const h = doc.blocks[0].heading;
    try testing.expectEqual(@as(u8, 1), h.level);
    try testing.expectEqualStrings("Title ", h.spans[0].text);
    try testing.expect(h.spans[1].em);

    const p = doc.blocks[1].paragraph;
    var saw: struct { bold: bool = false, em: bool = false, code: bool = false, strike: bool = false, link: bool = false, auto: bool = false, amp: bool = false, br: bool = false } = .{};
    for (p) |sp| {
        if (sp.strong and std.mem.eql(u8, sp.text, "bold")) saw.bold = true;
        if (sp.em and std.mem.eql(u8, sp.text, "em")) saw.em = true;
        if (sp.code and std.mem.eql(u8, sp.text, "code")) saw.code = true;
        if (sp.strike and std.mem.eql(u8, sp.text, "gone")) saw.strike = true;
        if (sp.link) |l| {
            if (std.mem.eql(u8, sp.text, "link")) saw.link = std.mem.eql(u8, doc.links[l].href, "https://x.dev") and std.mem.eql(u8, doc.links[l].title, "X");
            if (std.mem.eql(u8, sp.text, "www.zig.dev")) saw.auto = true;
        }
        if (std.mem.indexOf(u8, sp.text, " & ") != null) saw.amp = true;
        if (std.mem.indexOf(u8, sp.text, "one\nline") != null) saw.br = true;
    }
    try testing.expect(saw.bold and saw.em and saw.code and saw.strike and saw.link and saw.auto and saw.amp and saw.br);

    const img = doc.images[doc.blocks[2].image];
    try testing.expectEqualStrings("cat.png", img.src);
    try testing.expectEqualStrings("a cat", img.alt);
    try testing.expect(doc.blocks[3] == .rule);
}

test "code, lists, tasks, quotes, callouts and tables" {
    var doc = try parse(testing.allocator,
        \\```cpp extra
        \\int main() {}
        \\```
        \\
        \\3. three
        \\4. four
        \\
        \\- [x] done
        \\- [ ] todo
        \\
        \\> plain quote
        \\
        \\> [!WARNING]
        \\> Mind the gap.
        \\
        \\| a | b |
        \\|:--|--:|
        \\| 1 | **2** |
    , .{});
    defer doc.deinit();
    const code = doc.blocks[0].code;
    try testing.expectEqualStrings("cpp", code.lang);
    try testing.expectEqualStrings("int main() {}", code.text);

    const ol = doc.blocks[1].list;
    try testing.expect(ol.ordered and ol.tight);
    try testing.expectEqual(@as(u32, 3), ol.start);
    try testing.expectEqualStrings("four", ol.items[1].blocks[0].paragraph[0].text);

    const tasks = doc.blocks[2].list;
    try testing.expectEqual(@as(?bool, true), tasks.items[0].task);
    try testing.expectEqual(@as(?bool, false), tasks.items[1].task);

    try testing.expectEqual(@as(?Callout, null), doc.blocks[3].quote.callout);
    const warn = doc.blocks[4].quote;
    try testing.expectEqual(@as(?Callout, .warning), warn.callout);
    try testing.expectEqualStrings("Mind the gap.", warn.blocks[0].paragraph[0].text);

    const t = doc.blocks[5].table;
    try testing.expectEqualSlices(Align, &.{ .left, .right }, t.columns);
    try testing.expectEqual(@as(usize, 1), t.head.len);
    try testing.expectEqualStrings("a", t.head[0][0][0].text);
    try testing.expect(t.body[0][1][0].strong);
}

test "typography curls quotes and joins dashes, but not in code" {
    var doc = try parse(testing.allocator, "\"Hi\" -- it's ok... `\"raw\" --`", .{});
    defer doc.deinit();
    const p = doc.blocks[0].paragraph;
    try testing.expectEqualStrings("\u{201C}Hi\u{201D} \u{2013} it\u{2019}s ok\u{2026} ", p[0].text);
    try testing.expectEqualStrings("\"raw\" --", p[1].text);
}

test "an image in another's alt text is text there" {
    var doc = try parse(testing.allocator, "![a ![b](in.png) c](out.png) d", .{});
    defer doc.deinit();
    const p = doc.blocks[0].paragraph;
    try testing.expectEqual(@as(usize, 2), p.len);
    try testing.expectEqualStrings("out.png", doc.images[p[0].image.?].src);
    try testing.expectEqualStrings("a b c", p[0].text);
    try testing.expectEqualStrings(" d", p[1].text);
}

test "a tight item's text stays before the blocks after it" {
    var doc = try parse(testing.allocator, "- one\n  - two\n- # head\n  tail", .{});
    defer doc.deinit();
    const items = doc.blocks[0].list.items;
    try testing.expectEqualStrings("one", items[0].blocks[0].paragraph[0].text);
    try testing.expect(items[0].blocks[1] == .list);
    try testing.expect(items[1].blocks[0] == .heading);
    try testing.expectEqualStrings("tail", items[1].blocks[1].paragraph[0].text);
}

test "only a callout's own word opens one" {
    for ([_][]const u8{ "> [!NOTE]foo", "> **[!NOTE]** foo", "> `[!NOTE]`", "> [!NOTE]**foo**" }) |s| {
        var doc = try parse(testing.allocator, s, .{});
        defer doc.deinit();
        try testing.expectEqual(null, doc.blocks[0].quote.callout);
    }
    var doc = try parse(testing.allocator, "> [!note]\n> **foo**", .{});
    defer doc.deinit();
    try testing.expectEqual(Callout.note, doc.blocks[0].quote.callout.?);
    try testing.expect(doc.blocks[0].quote.blocks[0].paragraph[0].strong);
}

test "quotes open after dashes, spaces past ASCII and other quotes" {
    var doc = try parse(testing.allocator, "\"'Hi' she\" --- \"a\"---\"b\"\u{A0}\"c\" \u{E9}\"", .{});
    defer doc.deinit();
    try testing.expectEqualStrings("\u{201C}\u{2018}Hi\u{2019} she\u{201D} \u{2014} \u{201C}a\u{201D}\u{2014}\u{201C}b\u{201D}\u{A0}\u{201C}c\u{201D} \u{E9}\u{201D}", doc.blocks[0].paragraph[0].text);
}

test "a character cut short at the end of a piece" {
    for ([_][]const u8{ "caf\xe9", "日本語"[0..8], "**日本語"[0..10], "a \xf0\x9f *b*", "\"\xe2" }) |s| {
        var d = try parse(testing.allocator, s, .{});
        d.deinit();
    }
}

test "quotes and lists nested past the limit keep their text in what is around them" {
    const gpa = std.testing.allocator;
    const Deep = struct {
        /// How deep the blocks go, and whether any says "end".
        fn look(items: []const Block, depth: usize) struct { usize, bool } {
            var most = depth;
            var found = false;
            for (items) |b| {
                switch (b) {
                    .paragraph => |spans| for (spans) |s| {
                        if (std.mem.indexOf(u8, s.text, "end") != null) found = true;
                    },
                    .quote => |q| {
                        const in = look(q.blocks, depth + 1);
                        most = @max(most, in[0]);
                        found = found or in[1];
                    },
                    .list => |l| for (l.items) |item| {
                        const in = look(item.blocks, depth + 1);
                        most = @max(most, in[0]);
                        found = found or in[1];
                    },
                    else => {},
                }
            }
            return .{ most, found };
        }
    };
    for ([_][]const u8{ ">", "- ", "> - " }) |marks| {
        var source: std.ArrayList(u8) = .empty;
        defer source.deinit(gpa);
        for (0..1000) |_| try source.appendSlice(gpa, marks);
        try source.appendSlice(gpa, " end");
        var doc = try parse(gpa, source.items, .{});
        defer doc.deinit();
        const got = Deep.look(doc.blocks, 0);
        try std.testing.expectEqual(@as(usize, 100), got[0]);
        try std.testing.expect(got[1]);
    }
}
