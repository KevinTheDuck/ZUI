//! Markdown as elements: headings, paragraphs with bold, italic, code and links, lists and
//! task lists, quotes and GitHub's callouts, tables, images, rules, and code blocks with
//! their tokens colored. The source is parsed again only when it changes.
//!
//!   kit.markdown(cx, .{ .source = lesson.body, .base = lesson.dir, .on_link = .on(cx, self, open, .{}) })

const std = @import("std");
const style = @import("style");
const element = @import("element");
const md = @import("markdown");
const App = @import("app").App;
const kit = @import("root.zig");
const state = @import("state.zig");
const codeBlock = @import("code.zig").codeBlock;
const image = @import("image.zig").image;

const ui = element.ui;
const Element = element.Element;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;
const Look = kit.Look;

/// A link clicked in the text.
pub const Link = struct {
    href: []const u8,
    title: []const u8,
};

pub const Options = struct {
    /// The Markdown. Parsed when it changes, and kept with the view between.
    source: []const u8 = "",
    /// A document the app parsed and keeps alive, shown in place of `source`.
    doc: ?*const md.Document = null,
    parse: md.Options = .{},
    /// The folder relative image paths are in.
    base: []const u8 = "",
    /// A link clicked: open it, or go to the lesson it names. Links do nothing without it.
    on_link: ?element.Handler(Link) = null,
    /// Shows fenced blocks its own way: a diagram for ```` ```mermaid ````, a runnable example.
    code: ?CodeHook = null,
    /// Text selected in it, when the drag ends, or cleared: to act on, as "Ask about this".
    on_select: ?element.Handler(element.SelectEvent) = null,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// What shows a fenced block: an element, or null for the usual block of code.
pub const CodeHook = struct {
    ctx: *anyopaque,
    f: *const fn (*anyopaque, *RenderCx, md.Code) ?*Element,

    pub fn of(ptr: anytype, comptime f: fn (@TypeOf(ptr), *RenderCx, md.Code) ?*Element) CodeHook {
        return .{ .ctx = @ptrCast(@constCast(ptr)), .f = struct {
            fn call(ctx: *anyopaque, cx: *RenderCx, c: md.Code) ?*Element {
                return f(@ptrCast(@alignCast(ctx)), cx, c);
            }
        }.call };
    }
};

const Parsed = struct {
    doc: ?md.Document = null,
    hash: u64 = 0,
    shown: ?*const md.Document = null,
    on_link: ?element.Handler(Link) = null,

    pub fn deinit(self: *Parsed, _: *App) void {
        if (self.doc) |*d| d.deinit();
    }

    fn of(self: *Parsed, cx: *RenderCx, source: []const u8, opts: md.Options) ?*const md.Document {
        var h: std.hash.Wyhash = .init(0);
        h.update(source);
        h.update(std.mem.asBytes(&opts));
        const hash = h.final();
        if (self.doc == null or self.hash != hash) {
            const doc = md.parse(cx.app.gpa, source, opts) catch {
                cx.build.failed = true;
                return null;
            };
            if (self.doc) |*d| d.deinit();
            self.doc = doc;
            self.hash = hash;
        }
        return &self.doc.?;
    }
};

pub fn markdown(cx: *RenderCx, opts: Options) *Element {
    const l = kit.look(cx);
    const parsed = cx.state(Parsed, opts.key);
    const doc = opts.doc orelse parsed.of(cx, opts.source, opts.parse) orelse return @constCast(ui.none);
    parsed.shown = doc;
    parsed.on_link = opts.on_link;
    const root = ui.div(cx, .{
        .key = opts.key,
        .class = state.classes(cx, &.{&l.prose.root}, opts.class),
        .style = opts.style,
        .on_link = .on(cx, parsed, linked, .{}),
        .on_select = opts.on_select,
    });
    const r: Render = .{ .cx = cx, .l = &l.prose, .doc = doc, .base = opts.base, .code = opts.code };
    r.blocks(root, doc.blocks);
    return root;
}

fn linked(parsed: *Parsed, _: *EventCx, e: *element.LinkEvent) void {
    const doc = parsed.shown orelse return;
    const h = parsed.on_link orelse return;
    if (e.link >= doc.links.len) return;
    e.stop();
    var link: Link = .{ .href = doc.links[e.link].href, .title = doc.links[e.link].title };
    h.call(&link);
}

const Render = struct {
    cx: *RenderCx,
    l: *const Look.Prose,
    doc: *const md.Document,
    base: []const u8,
    code: ?CodeHook,
    /// In a tight list's item.
    tight: bool = false,
    /// How many lists it is in.
    depth: u8 = 0,

    fn blocks(r: Render, into: *Element, items: []const md.Block) void {
        for (items) |b| into.add(r.block(b));
    }

    fn block(r: Render, b: md.Block) *Element {
        const cx = r.cx;
        return switch (b) {
            .paragraph => |s| r.paragraph(s, false),
            .heading => |h| ui.rich(cx, .{
                .class = &.{&r.l.headings[@min(h.level, 6) -| 1]},
                .a11y = .{ .role = .heading, .level = h.level },
            }, r.inlines(h.spans)),
            .code => |c| (if (r.code) |h| h.f(h.ctx, cx, c) else null) orelse codeBlock(cx, .{ .text = c.text, .lang = c.lang }),
            .quote => |q| r.quote(q),
            .list => |ls| r.list(ls),
            .table => |t| r.table(t),
            .image => |i| r.picture(r.doc.images[i]),
            .rule => ui.div(cx, .{ .class = &.{&r.l.rule}, .a11y = .{ .role = .separator } }),
        };
    }

    fn paragraph(r: Render, spans: []const md.Span, last: bool) *Element {
        const classes = ui.classes(r.cx, .{ &r.l.paragraph, .{ r.tight, &r.l.paragraph_tight }, .{ last, &r.l.callout_last } });
        return ui.rich(r.cx, .{ .class = classes }, r.inlines(spans));
    }

    fn inlines(r: Render, spans: []const md.Span) []const element.Span {
        const out = r.cx.build.arena.alloc(element.Span, spans.len) catch {
            r.cx.build.failed = true;
            return &.{};
        };
        for (spans, out) |s, *o| {
            o.* = .{ .text = s.text, .link = s.link };
            if (s.strong) apply(o, r.l.strong);
            if (s.em) apply(o, r.l.em);
            if (s.strike) apply(o, r.l.strike);
            if (s.code) apply(o, r.l.code);
            if (s.link != null) apply(o, r.l.link);
            // An image inside a sentence shows its alt text.
            if (s.image != null) apply(o, r.l.em);
        }
        return out;
    }

    fn apply(o: *element.Span, in: Look.Prose.Inline) void {
        if (in.weight) |w| o.weight = w;
        if (in.italic) o.font_style = .italic;
        if (in.font) |f| o.font = f;
        if (in.size) |s| o.size = s;
        if (in.color) |c| o.color = c;
        if (in.background) |c| o.background = c;
        if (in.box) |b| o.box = b;
        if (in.decoration) |d| {
            const now: u8 = @bitCast(o.decoration orelse style.TextDecoration.none);
            o.decoration = @bitCast(now | @as(u8, @bitCast(d)));
        }
    }

    fn quote(in: Render, q: md.Quote) *Element {
        var r = in;
        r.tight = false;
        const cx = r.cx;
        const kind = q.callout orelse {
            const box = ui.div(cx, .{ .class = &.{&r.l.quote} });
            r.blocks(box, q.blocks);
            return box;
        };
        const i = @backingInt(kind);
        const box = ui.div(cx, .{ .class = &.{ &r.l.callout, &r.l.callouts[i] }, .a11y = .{ .role = .group, .label = kind.label() } });
        box.add(ui.text(cx, .{ .class = &.{ &r.l.callout_head, &r.l.callout_heads[i] } }, kind.label()));
        for (q.blocks, 1..) |b, n| box.add(if (b == .paragraph) r.paragraph(b.paragraph, n == q.blocks.len) else r.block(b));
        return box;
    }

    fn list(in: Render, ls: md.List) *Element {
        var r = in;
        r.tight = ls.tight;
        r.depth +|= 1;
        const cx = r.cx;
        const box = ui.div(cx, .{ .class = ui.classes(cx, .{ &r.l.list, .{ ls.tight, &r.l.list_tight } }), .a11y = .{ .role = .list } });
        for (ls.items, 0..) |item, n| {
            const marker = if (item.task) |done|
                ui.div(cx, .{ .class = ui.classes(cx, .{ &r.l.task, .{ done, &r.l.task_done } }), .a11y = .{ .role = .image, .label = if (done) "Done" else "To do" } })
                    .child(if (done) ui.icon(cx, .{}, kit.look(cx).check_icon, 12) else null)
            else if (ls.ordered)
                ui.text(cx, .{ .class = &.{&r.l.marker} }, ui.fmt(cx, "{d}.", .{ls.start + n}))
            else if (r.l.bullets) |*b|
                ui.div(cx, .{ .class = &.{&b[@min(r.depth, 3) - 1]} })
            else
                ui.text(cx, .{ .class = &.{&r.l.marker} }, "\u{2022}");
            const body = ui.div(cx, .{ .class = &.{&r.l.item_body} });
            r.blocks(body, item.blocks);
            box.add(ui.div(cx, .{ .class = &.{&r.l.item}, .a11y = .{ .role = .list_item } }).children(.{ marker, body }));
        }
        return box;
    }

    fn table(r: Render, t: md.Table) *Element {
        const cx = r.cx;
        const arena = cx.build.arena;
        const tracks = arena.alloc(style.Track, t.columns.len) catch {
            cx.build.failed = true;
            return @constCast(ui.none);
        };
        @memset(tracks, .table);
        const grid = ui.div(cx, .{ .class = &.{&r.l.table}, .style = .{ .grid_template_columns = tracks }, .a11y = .{ .role = .group } });
        const rows = t.head.len + t.body.len;
        for (0..rows) |y| {
            const head = y < t.head.len;
            const row = if (head) t.head[y] else t.body[y - t.head.len];
            for (t.columns, 0..) |a, x| {
                const spans: []const md.Span = if (x < row.len) row[x] else &.{};
                const cell = ui.rich(cx, .{
                    .class = ui.classes(cx, .{
                        &r.l.cell,
                        .{ head, &r.l.head_cell },
                        .{ !head and (y - t.head.len) % 2 == 1, &r.l.cell_even },
                        .{ x + 1 == t.columns.len, &r.l.cell_last_column },
                        .{ y + 1 == rows, &r.l.cell_last_row },
                    }),
                    .style = .{ .text_align = switch (a) {
                        .default, .left => .start,
                        .center => .center,
                        .right => .end,
                    } },
                }, r.inlines(spans));
                grid.add(cell);
            }
        }
        return ui.div(cx, .{ .class = &.{&r.l.table_wrap} }).child(grid);
    }

    fn picture(r: Render, img: md.Image) *Element {
        const cx = r.cx;
        if (img.src.len == 0 or std.mem.indexOf(u8, img.src, "://") != null or std.ascii.startsWithIgnoreCase(img.src, "data:")) {
            // Not fetched: its alt text stands in.
            return ui.rich(cx, .{ .class = &.{&r.l.paragraph} }, r.inlines(&.{.{ .text = if (img.alt.len > 0) img.alt else img.src, .em = true }}));
        }
        const path = if (r.base.len == 0 or std.fs.path.isAbsolute(img.src))
            img.src
        else
            std.fs.path.join(cx.build.arena, &.{ r.base, img.src }) catch {
                cx.build.failed = true;
                return @constCast(ui.none);
            };
        return image(cx, .{ .src = .{ .path = path }, .alt = img.alt, .fit = .contain, .class = &.{&r.l.image} });
    }
};
