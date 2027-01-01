//! Makes the documentation's site: the pages in `site/pages`, with code from `site/examples`,
//! which CI builds and tests, and the reference, from the source itself.
//!
//!   zig build site     # writes zig-out/site

const std = @import("std");
const html = @import("html.zig");
const contents = @import("contents.zig");
const reference = @import("reference.zig");

const Allocator = std.mem.Allocator;
const Dir = std.Io.Dir;

const Made = struct {
    slug: []const u8,
    title: []const u8,
    group: []const u8,
    body: []const u8,
    headings: []const html.Heading,
    links: []const []const u8,
    text: []const u8,
};

const Site = struct {
    arena: Allocator,
    io: std.Io,
    in: Dir,
    out: Dir,
    version: []const u8,
    made: std.ArrayList(Made) = .empty,

    fn read(s: *Site, path: []const u8) ![:0]const u8 {
        return s.in.readFileAllocOptions(s.io, path, s.arena, .limited(4 << 20), .of(u8), 0) catch |err| {
            std.log.err("{s}: {t}", .{ path, err });
            return err;
        };
    }

    fn page(s: *Site, slug: []const u8, title: []const u8, group: []const u8, p: *html.Page, w: *std.Io.Writer.Allocating) !void {
        try s.made.append(s.arena, .{ .slug = slug, .title = title, .group = group, .body = w.written(), .headings = p.headings.items, .links = p.links.items, .text = p.text.items });
    }

    fn written(s: *Site, slug: []const u8, title: []const u8, group: []const u8) !void {
        var w: std.Io.Writer.Allocating = .init(s.arena);
        var p: html.Page = .{ .arena = s.arena, .w = &w.writer, .special = special, .ctx = s };
        try p.write(try s.read(try std.fmt.allocPrint(s.arena, "site/pages/{s}.md", .{slug})), true);
        try s.page(slug, title, group, &p, &w);
    }

    fn referred(s: *Site, r: contents.Reference, group: []const u8) !void {
        var w: std.Io.Writer.Allocating = .init(s.arena);
        var p: html.Page = .{ .arena = s.arena, .w = &w.writer, .deeper = 2, .special = special, .ctx = s };
        try w.writer.print("<h1>{s}</h1>\n", .{r.title});
        for (r.parts) |part| {
            errdefer std.log.err("in the reference of {s}", .{part.file});
            try reference.Writing.write(s.arena, &p, try s.read(part.file), part);
        }
        try s.page(r.slug, r.title, group, &p, &w);
    }

    /// The kit's page of a file, which shows what the kit's root names of it.
    fn component(s: *Site, root: []const u8, c: contents.Component) !void {
        var names: std.ArrayList([2][]const u8) = .empty;
        var only: std.ArrayList([]const u8) = .empty;
        const import = try std.fmt.allocPrint(s.arena, " = @import(\"{s}.zig\");", .{c.file});
        var from: ?[]const u8 = null;
        var it = std.mem.splitScalar(u8, root, '\n');
        while (it.next()) |line| if (std.mem.endsWith(u8, line, import)) {
            const left = line[0 .. line.len - import.len];
            from = left[std.mem.findScalarLast(u8, left, ' ').? + 1 ..];
        };
        const prefix = try std.fmt.allocPrint(s.arena, " = {s}.", .{from orelse return error.NotThere});
        it = std.mem.splitScalar(u8, root, '\n');
        while (it.next()) |line| if (std.mem.startsWith(u8, line, "pub const ")) {
            const at = std.mem.find(u8, line, prefix) orelse continue;
            const there = line[at + prefix.len .. line.len - 1];
            try names.append(s.arena, .{ there, try std.fmt.allocPrint(s.arena, "kit.{s}", .{line["pub const ".len..at]}) });
            try only.append(s.arena, there);
        };
        try s.referred(.{
            .slug = try std.fmt.allocPrint(s.arena, "kit-{s}", .{try html.slug(s.arena, c.file)}),
            .title = c.title,
            .parts = &.{.{
                .file = try std.fmt.allocPrint(s.arena, "src/kit/{s}.zig", .{c.file}),
                .names = names.items,
                .only = only.items,
                // A file that is itself what the root names: `kit.Selection`.
                .name = if (only.items.len == 0) try std.fmt.allocPrint(s.arena, "kit.{s}", .{from.?}) else null,
                .fields = only.items.len == 0,
                .example = try s.exampleOf(c),
            }},
        }, "Components");
    }

    /// The example of a component's page, running, and its code.
    fn exampleOf(s: *Site, c: contents.Component) ![]const u8 {
        if (c.example) |other| return std.fmt.allocPrint(s.arena, "```live\n{s}\n```\n", .{other});
        const source = s.in.readFileAlloc(s.io, try std.fmt.allocPrint(s.arena, "site/examples/components/{s}.zig", .{c.file}), s.arena, .limited(1 << 20)) catch |err| switch (err) {
            error.FileNotFound => return "",
            else => return err,
        };
        const says = std.mem.trimStart(u8, source[0..std.mem.findScalar(u8, source, '\n').?], "/! ");
        return std.fmt.allocPrint(s.arena, "```live\nkit-{s} {s}\n```\n\n```example\ncomponents/{s}.zig example\n```\n", .{ c.file, says, c.file });
    }

    /// The part of an example between `// [name]` and `// [/name]`, or all of it.
    fn example(s: *Site, file: []const u8, name: ?[]const u8) ![]const u8 {
        const source = try s.read(if (std.mem.startsWith(u8, file, "app/") or std.mem.startsWith(u8, file, "extension/")) try std.fmt.allocPrint(s.arena, "site/{s}", .{file}) else try std.fmt.allocPrint(s.arena, "site/examples/{s}", .{file}));
        var lines: std.ArrayList([]const u8) = .empty;
        var inside = name == null;
        var it = std.mem.splitScalar(u8, source, '\n');
        while (it.next()) |line| {
            const t = std.mem.trim(u8, line, " ");
            if (std.mem.startsWith(u8, t, "// [") and std.mem.endsWith(u8, t, "]")) {
                const tag = t["// [".len .. t.len - 1];
                if (name) |n| {
                    if (std.mem.eql(u8, tag, n)) inside = true;
                    if (tag.len > 0 and tag[0] == '/' and std.mem.eql(u8, tag[1..], n)) inside = false;
                }
                continue;
            }
            if (inside) try lines.append(s.arena, line);
        }
        if (std.mem.startsWith(u8, file, "extension/")) for (lines.items) |*l| {
            l.* = try std.mem.replaceOwned(u8, s.arena, l.*, "template", "maps");
        };
        if (lines.items.len == 0) {
            std.log.err("{s} has no [{s}]", .{ file, name orelse "" });
            return error.NotThere;
        }
        var indent: usize = std.math.maxInt(usize);
        for (lines.items) |l| if (l.len > 0) {
            indent = @min(indent, l.len - std.mem.trimStart(u8, l, " ").len);
        };
        var out: std.ArrayList(u8) = .empty;
        for (lines.items) |l| {
            try out.appendSlice(s.arena, l[@min(indent, l.len)..]);
            try out.append(s.arena, '\n');
        }
        return std.mem.trim(u8, out.items, "\n");
    }

    /// A picture. Where `live`, `live.js` runs the example in its place, and shows it only if that fails.
    fn picture(s: *Site, w: *std.Io.Writer, name: []const u8, alt: []const u8, live: bool) !void {
        if (live) {
            const of_kit = std.mem.startsWith(u8, name, "kit-");
            const list = if (of_kit) "site/examples/components.zig" else "tools/web/examples.zig";
            const named = try std.fmt.allocPrint(s.arena, "\n    .{s} = ", .{if (of_kit) name["kit-".len..] else name});
            if (std.mem.find(u8, try s.read(list), named) == null) {
                std.log.err("{s} is not in {s}", .{ name, list });
                return error.NotThere;
            }
        }
        const png = try s.read(try std.fmt.allocPrint(s.arena, "site/images/{s}-light.png", .{name}));
        const width = std.mem.readInt(u32, png[16..20], .big) / 2;
        const height = std.mem.readInt(u32, png[20..24], .big) / 2;
        if (live) try w.print("<figure data-example=\"{s}\" style=\"--width: {d}; --height: {d}\"><div class=\"loading\" role=\"progressbar\" aria-label=\"Loading the example\"></div>", .{ name, width, height }) else try w.writeAll("<figure>");
        try w.print("<picture><source srcset=\"images/{s}-dark.png\" media=\"(prefers-color-scheme: dark)\"><img src=\"images/{s}-light.png\" width=\"{d}\" height=\"{d}\" alt=\"{s}\"{s}></picture>", .{ name, name, width, height, alt, if (live) " loading=\"lazy\"" else "" });
        if (live) try w.writeAll("<figcaption hidden><button type=\"button\">Run</button><span role=\"status\"></span></figcaption>");
        try w.writeAll("</figure>\n");
    }

    /// ` ```example ` takes code from an example, ` ```picture ` shows a picture of one, and ` ```live `
    /// one that runs in its place.
    fn special(p: *html.Page, lang: []const u8, text: []const u8) anyerror!bool {
        const s: *Site = @ptrCast(@alignCast(p.ctx.?));
        const line = std.mem.trim(u8, text, " \n");
        const space = std.mem.findScalar(u8, line, ' ');
        const first = line[0 .. space orelse line.len];
        const rest: ?[]const u8 = if (space) |i| line[i + 1 ..] else null;
        if (std.mem.eql(u8, lang, "example")) {
            try p.codeBlock("zig", try s.example(first, rest));
        } else if (std.mem.eql(u8, lang, "picture") or std.mem.eql(u8, lang, "live")) {
            try s.picture(p.w, first, rest orelse return error.NoAltText, std.mem.eql(u8, lang, "live"));
        } else return false;
        return true;
    }

    /// The front page, whose `{{example file part}}` and `{{live name alt}}` are filled in.
    fn front(s: *Site) !void {
        var w: std.Io.Writer.Allocating = .init(s.arena);
        var p: html.Page = .{ .arena = s.arena, .w = &w.writer, .special = special, .ctx = s, .columns = 72 };
        var rest: []const u8 = try s.read("site/index.html");
        while (std.mem.find(u8, rest, "{{")) |at| {
            const end = std.mem.find(u8, rest, "}}") orelse return error.Unclosed;
            try w.writer.writeAll(rest[0..at]);
            const inner = rest[at + 2 .. end];
            const space = std.mem.findScalar(u8, inner, ' ') orelse return error.Unknown;
            if (!try special(&p, inner[0..space], inner[space + 1 ..])) return error.Unknown;
            rest = rest[end + 2 ..];
        }
        try w.writer.writeAll(rest);
        var file: std.Io.Writer.Allocating = .init(s.arena);
        try s.head(&file.writer, "ZUI: a UI library for Zig", "front");
        try file.writer.writeAll(w.written());
        try file.writer.writeAll("</body>\n</html>\n");
        try s.out.writeFile(s.io, .{ .sub_path = "index.html", .data = file.written() });
    }

    fn head(s: *Site, w: *std.Io.Writer, title: []const u8, class: []const u8) !void {
        try w.print(
            \\<!DOCTYPE html>
            \\<html lang="en">
            \\<head>
            \\<meta charset="utf-8">
            \\<meta name="viewport" content="width=device-width, initial-scale=1">
            \\<meta name="color-scheme" content="light dark">
            \\<meta name="description" content="A GPU-accelerated, declarative UI library for Zig on Linux, Windows, macOS and the web.">
            \\<title>{s}</title>
            \\<link rel="icon" href="mark.svg" type="image/svg+xml">
            \\<link rel="stylesheet" href="style.css">
            \\<script>document.documentElement.classList.add("live")</script>
            \\<script src="theme.js"></script>
            \\<script src="search.js" defer></script>
            \\<script src="code.js" defer></script>
            \\<script src="live.js" type="module" onerror="document.documentElement.classList.remove('live')"></script>
            \\</head>
            \\<body class="{s}">
            \\<header class="bar">
            \\<a class="home" href="index.html"><svg viewBox="0 0 32 32" width="30" height="30" aria-hidden="true">{s}</svg>ZUI <span class="version">{s}</span></a>
            \\<nav><a href="getting-started.html">Guide</a><a href="components.html">Components</a><a href="api-ui.html">Reference</a><a href="{s}">GitHub</a></nav>
            \\<div class="search"><input type="search" placeholder="Search" aria-label="Search the documentation" autocomplete="off"><ul hidden></ul></div>
            \\<button type="button" class="theme"><svg class="sun" viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M8 12a4 4 0 1 0 8 0a4 4 0 1 0 -8 0zM12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"/></svg><svg class="moon" viewBox="0 0 24 24" width="18" height="18" fill="none" stroke="currentColor" stroke-width="2" stroke-linecap="round" stroke-linejoin="round" aria-hidden="true"><path d="M20 14.5A8 8 0 0 1 9.5 4a8 8 0 1 0 10.5 10.5z"/></svg></button>
            \\</header>
            \\
        , .{ title, class, try s.mark(), s.version, contents.repository });
    }

    /// The shapes of the mark, without the tab icon's own colors.
    fn mark(s: *Site) ![]const u8 {
        const svg = try s.read("brand/mark-small.svg");
        const start = std.mem.find(u8, svg, "<path").?;
        return std.mem.trim(u8, svg[start..std.mem.findLast(u8, svg, "</svg>").?], " \n");
    }

    fn writePage(s: *Site, i: usize) !void {
        const m = s.made.items[i];
        var out: std.Io.Writer.Allocating = .init(s.arena);
        const w = &out.writer;
        try s.head(w, try std.fmt.allocPrint(s.arena, "{s} · ZUI", .{m.title}), "page");
        try w.writeAll("<input type=\"checkbox\" id=\"menu\" hidden><label for=\"menu\" class=\"menu\">Contents</label>\n<nav class=\"side\" aria-label=\"Pages\">\n");
        var group: []const u8 = "";
        for (s.made.items) |o| {
            if (!std.mem.eql(u8, o.group, group)) {
                if (group.len > 0) try w.writeAll("</ul></details>\n");
                group = o.group;
                try w.print("<details{s}><summary>{s}</summary><ul>\n", .{ if (std.mem.eql(u8, group, m.group) or !std.mem.eql(u8, group, "Components") and !std.mem.eql(u8, group, "Reference")) " open" else "", group });
            }
            try w.print("<li><a href=\"{s}.html\"{s}>{s}</a></li>\n", .{ o.slug, if (o.slug.ptr == m.slug.ptr) " aria-current=\"page\"" else "", o.title });
        }
        try w.writeAll("</ul></details>\n</nav>\n<main>\n");
        try w.writeAll(m.body);
        try w.writeAll("<footer>");
        if (i > 0) try w.print("<a href=\"{s}.html\">← {s}</a>", .{ s.made.items[i - 1].slug, s.made.items[i - 1].title });
        if (i + 1 < s.made.items.len) try w.print("<a class=\"next\" href=\"{s}.html\">{s} →</a>", .{ s.made.items[i + 1].slug, s.made.items[i + 1].title });
        try w.writeAll("</footer>\n</main>\n<nav class=\"toc\" aria-label=\"On this page\">\n");
        var least: u8 = 6;
        for (m.headings) |h| least = @min(least, h.level);
        if (m.headings.len > 1) {
            try w.writeAll("<p>On this page</p><ul>\n");
            for (m.headings) |h| if (h.level <= least + 1) {
                try w.print("<li class=\"l{d}\"><a href=\"#{s}\">", .{ h.level - least, h.id });
                try html.escape(w, if (h.level > least) h.text[if (std.mem.findScalarLast(u8, h.text, '.')) |d| (if (std.mem.findScalar(u8, h.text, ' ') == null) d + 1 else 0) else 0..] else h.text);
                try w.writeAll("</a></li>\n");
            };
            try w.writeAll("</ul>\n");
        }
        try w.writeAll("</nav>\n</body>\n</html>\n");
        try s.out.writeFile(s.io, .{ .sub_path = try std.fmt.allocPrint(s.arena, "{s}.html", .{m.slug}), .data = out.written() });
    }

    /// Every page's title, headings and text, as `search.js` looks through.
    fn index(s: *Site) !void {
        var out: std.Io.Writer.Allocating = .init(s.arena);
        var json: std.json.Stringify = .{ .writer = &out.writer };
        try json.beginArray();
        for (s.made.items) |m| {
            try json.beginObject();
            try json.objectField("u");
            try json.write(m.slug);
            try json.objectField("t");
            try json.write(m.title);
            try json.objectField("g");
            try json.write(m.group);
            try json.objectField("h");
            try json.beginArray();
            for (m.headings) |h| try json.write([2][]const u8{ h.id, h.text });
            try json.endArray();
            // The reference is found by its names; its text would drown the guide's.
            try json.objectField("x");
            try json.write(if (std.mem.eql(u8, m.group, "Components") or std.mem.eql(u8, m.group, "Reference")) "" else m.text);
            try json.endObject();
        }
        try json.endArray();
        try s.out.writeFile(s.io, .{ .sub_path = "search.json", .data = out.written() });
    }

    /// Every link within the site must go somewhere.
    fn check(s: *Site) !void {
        var broken = false;
        for (s.made.items) |m| {
            for (m.headings, 0..) |h, i| for (m.headings[0..i]) |o| if (std.mem.eql(u8, h.id, o.id)) {
                std.log.err("{s} has two headings #{s}", .{ m.slug, h.id });
                broken = true;
            };
            for (m.links) |href| if (!s.goesSomewhere(m, href)) {
                std.log.err("{s} links to {s}, which is not there", .{ m.slug, href });
                broken = true;
            };
        }
        if (broken) return error.BrokenLinks;
    }

    fn goesSomewhere(s: *Site, from: Made, href: []const u8) bool {
        if (std.mem.startsWith(u8, href, "https://")) return true;
        const hash = std.mem.findScalar(u8, href, '#') orelse href.len;
        const to: Made = if (hash == 0) from else for (s.made.items) |m| {
            if (std.mem.endsWith(u8, href[0..hash], ".html") and std.mem.eql(u8, href[0 .. hash - 5], m.slug)) break m;
        } else return false;
        if (hash == href.len) return true;
        for (to.headings) |h| if (std.mem.eql(u8, h.id, href[hash + 1 ..])) return true;
        return false;
    }
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    if (args.len != 4) return error.Usage; // site <source> <output> <version>
    var s: Site = .{
        .arena = arena,
        .io = init.io,
        .in = try Dir.cwd().openDir(init.io, args[1], .{}),
        .out = try Dir.cwd().createDirPathOpen(init.io, args[2], .{}),
        .version = args[3],
    };
    for (contents.guide) |g| try s.written(g[0], g[1], "Guide");
    for (contents.topics) |t| try s.written(t[0], t[1], "Topics");
    for (contents.references) |r| try s.referred(r, "Reference");
    const root = try s.read("src/kit/root.zig");
    for (contents.components) |c| try s.component(root, c);
    try s.check();
    for (0..s.made.items.len) |i| try s.writePage(i);
    try s.front();
    try s.index();
    for (contents.files) |f| try s.in.copyFile(f[0], s.out, f[1], init.io, .{ .make_path = true });
    var images = try s.in.openDir(init.io, "site/images", .{ .iterate = true });
    var it = images.iterate();
    while (try it.next(init.io)) |entry| try images.copyFile(entry.name, s.out, try std.fmt.allocPrint(arena, "images/{s}", .{entry.name}), init.io, .{ .make_path = true });
}

test {
    _ = html;
    _ = @import("fold.zig");
    _ = reference;
}
