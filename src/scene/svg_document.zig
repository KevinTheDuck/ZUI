//! SVG documents into a `Document`: shapes as path data in the document's coordinates, each
//! with its fill and stroke, and text runs for whoever has fonts. Styles come as SVG has them:
//! presentation attributes, `<style>` sheets, `style` attributes, inherited down the tree.
//! Groups, transforms, `<use>`, markers, `<tspan>`s and dashes are drawn; gradients draw in
//! their first stop's color; filters, masks, clip paths and `<foreignObject>` are left out.

const std = @import("std");
const Color = @import("core").Color;
const Path = @import("Path.zig");
const Transform = @import("Transform.zig").Transform;
const stroke = @import("stroke.zig");
const svg = @import("svg.zig");
const css = @import("svg_css.zig");

/// An SVG image: shapes in a view box, drawn in order, scaled to the box it is drawn into
/// (centered and fitted, as `preserveAspectRatio` defaults to).
pub const Document = struct {
    /// Its intrinsic width and height.
    size: [2]f32,
    /// The view box: x, y, width, height.
    view: [4]f32,
    parts: []const Part,

    pub const Part = struct {
        /// SVG path data, in the document's coordinates.
        d: []const u8,
        fill: ?Color = null,
        rule: Path.FillRule = .nonzero,
        stroke: ?Color = null,
        style: stroke.Style = .{},
        /// Text, which draws once its glyphs' outlines are made its `d`: the scene has no fonts,
        /// so whoever paints the image with fonts at hand does that (the element tree does).
        text: ?Text = null,
    };

    /// A run of text in one style, set where the run before it ended unless it says where.
    pub const Text = struct {
        /// Where it starts. A run with `x` starts a chunk, which its anchor aligns as a whole.
        x: ?f32 = null,
        y: ?f32 = null,
        dx: f32 = 0,
        dy: f32 = 0,
        content: []const u8,
        /// A CSS font family list.
        family: []const u8 = "sans-serif",
        size: f32 = 16,
        weight: u16 = 400,
        italic: bool = false,
        anchor: Anchor = .start,
        baseline: Baseline = .alphabetic,
        /// From the text's coordinates to the document's.
        transform: Transform = .identity,
        /// Starts a `<text>` element, whose runs set from 0, 0.
        first: bool = true,

        pub const Anchor = enum { start, middle, end };
        /// What `y` is the place of: the baseline, the middle of the letters, their top or bottom.
        pub const Baseline = enum { alphabetic, central, middle, hanging, top, bottom };
    };

    /// Whether it has text to make into outlines before it draws.
    pub fn hasText(doc: *const Document) bool {
        for (doc.parts) |part| if (part.text != null) return true;
        return false;
    }
};

pub const Error = error{ OutOfMemory, InvalidSvg };

/// Parses an SVG document. Strings in the result are allocated with `arena`.
pub fn parse(arena: std.mem.Allocator, src: []const u8) Error!Document {
    var w: Walker = .{ .arena = arena };
    try w.read(src);
    const root = for (w.nodes.items, 0..) |n, i| {
        if (std.mem.eql(u8, n.name, "svg")) break @as(u32, @intCast(i));
    } else return error.InvalidSvg;
    w.root = root;

    var sheet_src: std.ArrayList(u8) = .empty;
    for (w.nodes.items, 0..) |n, i| {
        if (n.id.len > 0) try w.ids.put(arena, n.id, @intCast(i));
        if (std.mem.eql(u8, n.name, "style")) for (n.children.items) |c| {
            try sheet_src.appendSlice(arena, w.nodes.items[c].text);
            try sheet_src.append(arena, '\n');
        };
    }
    w.sheet = try css.parseSheet(arena, sheet_src.items);

    const r = w.nodes.items[root];
    var doc: Document = .{ .size = .{ 300, 150 }, .view = .{ 0, 0, 300, 150 }, .parts = &.{} };
    const vb = attr(r.attrs, "viewBox");
    if (vb) |v| {
        var nums = numbers(v);
        for (&doc.view) |*x| x.* = nums.next() orelse return error.InvalidSvg;
        doc.size = .{ doc.view[2], doc.view[3] };
    }
    // A percentage, as `width="100%"`, leaves the view box's size.
    for ([_][]const u8{ "width", "height" }, &doc.size) |name, *x| {
        const v = attr(r.attrs, name) orelse continue;
        if (std.mem.indexOfScalar(u8, v, '%') == null) x.* = w.length(&.{}, v, 0) orelse continue;
    }
    if (vb == null) doc.view = .{ 0, 0, doc.size[0], doc.size[1] };
    w.view = doc.view;

    const top: State = .{};
    try w.walk(root, &top, null, .identity);
    doc.parts = w.parts.items;
    return doc;
}

const Attr = struct { name: []const u8, value: []const u8 };

const Node = struct {
    /// The tag's local name; empty for character data.
    name: []const u8,
    attrs: []const Attr = &.{},
    id: []const u8 = "",
    /// Character data, entities decoded.
    text: []const u8 = "",
    parent: ?u32 = null,
    children: std.ArrayList(u32) = .empty,
};

/// What styles an element with, inherited by what is inside it.
const State = struct {
    fill: ?Color = .black,
    fill_opacity: f32 = 1,
    rule: Path.FillRule = .nonzero,
    stroke: ?Color = null,
    stroke_opacity: f32 = 1,
    line: stroke.Style = .{},
    /// The product of its and its groups' opacity.
    alpha: f32 = 1,
    color: Color = .black,
    family: []const u8 = "sans-serif",
    size: f32 = 16,
    weight: u16 = 400,
    italic: bool = false,
    anchor: Document.Text.Anchor = .start,
    baseline: Document.Text.Baseline = .alphabetic,
    visible: bool = true,
    marker_start: ?[]const u8 = null,
    marker_end: ?[]const u8 = null,
    // Its own, not inherited.
    hidden: bool = false,
    opacity: f32 = 1,
};

/// Where the next run of text goes, from the `x`, `y`, `dx` and `dy` before it.
const Pending = struct { x: ?f32 = null, y: ?f32 = null, dx: f32 = 0, dy: f32 = 0 };

const Walker = struct {
    arena: std.mem.Allocator,
    nodes: std.ArrayList(Node) = .empty,
    ids: std.StringHashMapUnmanaged(u32) = .empty,
    sheet: css.Sheet = .{},
    root: u32 = 0,
    view: [4]f32 = .{ 0, 0, 300, 150 },
    parts: std.ArrayList(Document.Part) = .empty,
    /// Markers drawing, so one that uses itself stops.
    depth: u32 = 0,
    /// Elements still to draw, and how deep they nest: `<use>` can repeat a subtree many
    /// times over, and a hostile file nest without end.
    budget: u32 = 200_000,
    nesting: u32 = 0,
    pending: Pending = .{},
    /// Whether the text so far ends in a space, or there is none yet.
    space: bool = true,
    first: bool = true,

    // Reading.

    fn read(w: *Walker, src: []const u8) Error!void {
        var open: std.ArrayList(u32) = .empty;
        var i: usize = 0;
        while (i < src.len) {
            const lt = std.mem.indexOfScalarPos(u8, src, i, '<') orelse src.len;
            if (lt > i) try w.chars(&open, src[i..lt], true);
            if (lt >= src.len) break;
            const rest = src[lt..];
            if (std.mem.startsWith(u8, rest, "<!--")) {
                i = (std.mem.indexOfPos(u8, src, lt + 4, "-->") orelse return error.InvalidSvg) + 3;
                continue;
            }
            if (std.mem.startsWith(u8, rest, "<![CDATA[")) {
                const end = std.mem.indexOfPos(u8, src, lt + 9, "]]>") orelse return error.InvalidSvg;
                try w.chars(&open, src[lt + 9 .. end], false);
                i = end + 3;
                continue;
            }
            if (rest.len > 1 and rest[1] == '?') {
                i = (std.mem.indexOfPos(u8, src, lt, "?>") orelse return error.InvalidSvg) + 2;
                continue;
            }
            if (rest.len > 1 and rest[1] == '!') {
                // A doctype, and its internal subset in brackets.
                const bracket = std.mem.indexOfScalarPos(u8, src, lt, '[');
                const gt = std.mem.indexOfScalarPos(u8, src, lt, '>') orelse return error.InvalidSvg;
                i = if (bracket != null and bracket.? < gt)
                    (std.mem.indexOfPos(u8, src, bracket.?, "]>") orelse return error.InvalidSvg) + 2
                else
                    gt + 1;
                continue;
            }
            const gt = tagEnd(src, lt) orelse return error.InvalidSvg;
            i = gt + 1;
            const tag = src[lt + 1 .. gt];
            if (tag.len == 0) return error.InvalidSvg;
            if (tag[0] == '/') {
                _ = open.pop();
                continue;
            }
            const closed = tag[tag.len - 1] == '/';
            const body = if (closed) tag[0 .. tag.len - 1] else tag;
            var k: usize = 0;
            while (k < body.len and !std.ascii.isWhitespace(body[k])) k += 1;
            const qname = body[0..k];
            const name = if (std.mem.lastIndexOfScalar(u8, qname, ':')) |c| qname[c + 1 ..] else qname;
            var attrs: std.ArrayList(Attr) = .empty;
            var id: []const u8 = "";
            while (try nextAttr(body, &k)) |a| {
                const local = if (std.mem.lastIndexOfScalar(u8, a.name, ':')) |c| a.name[c + 1 ..] else a.name;
                const value = try decode(w.arena, a.value);
                if (std.mem.eql(u8, a.name, "id")) id = value;
                try attrs.append(w.arena, .{ .name = local, .value = value });
            }
            const idx: u32 = @intCast(w.nodes.items.len);
            const parent: ?u32 = if (open.items.len > 0) open.items[open.items.len - 1] else null;
            try w.nodes.append(w.arena, .{ .name = name, .attrs = attrs.items, .id = id, .parent = parent });
            if (parent) |p| try w.nodes.items[p].children.append(w.arena, idx);
            if (!closed) try open.append(w.arena, idx);
        }
    }

    /// Character data inside the open element; spaces alone count only in text.
    fn chars(w: *Walker, open: *std.ArrayList(u32), raw: []const u8, entities: bool) Error!void {
        const p = if (open.items.len > 0) open.items[open.items.len - 1] else return;
        const pname = w.nodes.items[p].name;
        const in_text = std.mem.eql(u8, pname, "text") or std.mem.eql(u8, pname, "tspan") or std.mem.eql(u8, pname, "textPath") or std.mem.eql(u8, pname, "a");
        if (!in_text and std.mem.trim(u8, raw, " \t\r\n").len == 0) return;
        const t = if (entities) try decode(w.arena, raw) else raw;
        const idx: u32 = @intCast(w.nodes.items.len);
        try w.nodes.append(w.arena, .{ .name = "", .text = t, .parent = p });
        try w.nodes.items[p].children.append(w.arena, idx);
    }

    // Styles.

    fn subjectOf(n: *const Node, parent: ?*const css.Subject) css.Subject {
        return .{ .tag = n.name, .id = n.id, .classes = attr(n.attrs, "class") orelse "", .parent = parent };
    }

    /// `n`'s style: what it inherits, then its attributes, the sheet's rules, its `style`.
    fn style(w: *Walker, n: *const Node, inherited: *const State, subject: *const css.Subject) Error!State {
        var s = inherited.*;
        s.hidden = false;
        s.opacity = 1;
        const parent = inherited.*;
        for (n.attrs) |a| w.apply(&s, &parent, a.name, a.value);
        const rules = try w.sheet.matching(w.arena, subject);
        const own = if (attr(n.attrs, "style")) |st| try css.parseDecls(w.arena, st) else &.{};
        for (rules) |d| if (!d.important) w.apply(&s, &parent, d.name, d.value);
        for (own) |d| if (!d.important) w.apply(&s, &parent, d.name, d.value);
        for (rules) |d| if (d.important) w.apply(&s, &parent, d.name, d.value);
        for (own) |d| if (d.important) w.apply(&s, &parent, d.name, d.value);
        s.alpha = inherited.alpha * s.opacity;
        return s;
    }

    /// One property; values it cannot read leave it as it was, as CSS drops them.
    fn apply(w: *Walker, s: *State, parent: *const State, name: []const u8, value: []const u8) void {
        const v = std.mem.trim(u8, value, " \t\r\n");
        const eql = std.mem.eql;
        if (eql(u8, v, "inherit")) return;
        if (eql(u8, name, "fill")) {
            if (w.paint(s, v)) |p| s.fill = p.color;
        } else if (eql(u8, name, "stroke")) {
            if (w.paint(s, v)) |p| s.stroke = p.color;
        } else if (eql(u8, name, "color")) {
            s.color = Color.parse(v) catch return;
        } else if (eql(u8, name, "fill-opacity")) {
            s.fill_opacity = fraction(v) orelse return;
        } else if (eql(u8, name, "stroke-opacity")) {
            s.stroke_opacity = fraction(v) orelse return;
        } else if (eql(u8, name, "opacity")) {
            s.opacity = fraction(v) orelse return;
        } else if (eql(u8, name, "fill-rule")) {
            s.rule = if (eql(u8, v, "evenodd")) .evenodd else .nonzero;
        } else if (eql(u8, name, "stroke-width")) {
            s.line.width = w.length(parent, v, 0) orelse return;
        } else if (eql(u8, name, "stroke-linecap")) {
            s.line.cap = std.meta.stringToEnum(stroke.Cap, v) orelse return;
        } else if (eql(u8, name, "stroke-linejoin")) {
            s.line.join = std.meta.stringToEnum(stroke.Join, v) orelse if (eql(u8, v, "miter-clip") or eql(u8, v, "arcs")) .miter else return;
        } else if (eql(u8, name, "stroke-miterlimit")) {
            s.line.miter_limit = num(v) orelse return;
        } else if (eql(u8, name, "stroke-dasharray")) {
            s.line.dash = w.dashes(parent, v) orelse return;
        } else if (eql(u8, name, "stroke-dashoffset")) {
            s.line.dash_offset = w.length(parent, v, 0) orelse return;
        } else if (eql(u8, name, "font-family")) {
            s.family = v;
        } else if (eql(u8, name, "font-size")) {
            s.size = w.length(parent, v, parent.size) orelse return;
        } else if (eql(u8, name, "font-weight")) {
            s.weight = if (eql(u8, v, "normal")) 400 else if (eql(u8, v, "bold")) 700 else if (eql(u8, v, "bolder")) @min(900, parent.weight +| 300) else if (eql(u8, v, "lighter")) @max(100, parent.weight -| 300) else std.math.clamp(std.fmt.parseInt(u16, v, 10) catch return, 1, 1000);
        } else if (eql(u8, name, "font-style")) {
            s.italic = eql(u8, v, "italic") or eql(u8, v, "oblique");
        } else if (eql(u8, name, "text-anchor")) {
            s.anchor = std.meta.stringToEnum(Document.Text.Anchor, v) orelse return;
        } else if (eql(u8, name, "dominant-baseline") or eql(u8, name, "alignment-baseline")) {
            s.baseline = if (eql(u8, v, "central")) .central else if (eql(u8, v, "middle")) .middle else if (eql(u8, v, "hanging")) .hanging else if (eql(u8, v, "text-before-edge") or eql(u8, v, "text-top") or eql(u8, v, "before-edge")) .top else if (eql(u8, v, "text-after-edge") or eql(u8, v, "text-bottom") or eql(u8, v, "after-edge") or eql(u8, v, "ideographic")) .bottom else .alphabetic;
        } else if (eql(u8, name, "display")) {
            s.hidden = eql(u8, v, "none");
        } else if (eql(u8, name, "visibility")) {
            s.visible = eql(u8, v, "visible");
        } else if (eql(u8, name, "marker-start")) {
            s.marker_start = if (eql(u8, v, "none")) null else v;
        } else if (eql(u8, name, "marker-end")) {
            s.marker_end = if (eql(u8, v, "none")) null else v;
        } else if (eql(u8, name, "marker")) {
            s.marker_start = if (eql(u8, v, "none")) null else v;
            s.marker_end = s.marker_start;
        }
    }

    /// A fill or stroke: a color, `none`, `currentColor`, or a gradient as its first stop.
    fn paint(w: *Walker, s: *const State, v: []const u8) ?struct { color: ?Color } {
        if (std.mem.eql(u8, v, "none")) return .{ .color = null };
        if (std.ascii.eqlIgnoreCase(v, "currentColor")) return .{ .color = s.color };
        if (std.mem.startsWith(u8, v, "url(")) {
            const close = std.mem.indexOfScalar(u8, v, ')') orelse return null;
            if (w.firstStop(v[0 .. close + 1])) |c| return .{ .color = c };
            const fallback = std.mem.trim(u8, v[close + 1 ..], " ");
            if (fallback.len == 0 or std.mem.eql(u8, fallback, "none")) return .{ .color = null };
            return .{ .color = Color.parse(fallback) catch return null };
        }
        return .{ .color = Color.parse(v) catch return null };
    }

    fn firstStop(w: *Walker, url: []const u8) ?Color {
        const idx = w.ref(url) orelse return null;
        for (w.nodes.items[idx].children.items) |c| {
            const n = &w.nodes.items[c];
            if (!std.mem.eql(u8, n.name, "stop")) continue;
            var color: Color = .black;
            var opacity: f32 = 1;
            const own = if (attr(n.attrs, "style")) |st| css.parseDecls(w.arena, st) catch &.{} else &.{};
            for (n.attrs) |a| stopProp(&color, &opacity, a.name, a.value);
            for (own) |d| stopProp(&color, &opacity, d.name, d.value);
            return color.withAlpha(color.a * opacity);
        }
        // A gradient may take its stops from the one it links to.
        if (attr(w.nodes.items[idx].attrs, "href")) |h| if (w.depth < 8) {
            w.depth += 1;
            defer w.depth -= 1;
            var buf: [256]u8 = undefined;
            const as_url = std.fmt.bufPrint(&buf, "url({s})", .{h}) catch return null;
            return w.firstStop(as_url);
        };
        return null;
    }

    fn stopProp(color: *Color, opacity: *f32, name: []const u8, v: []const u8) void {
        if (std.mem.eql(u8, name, "stop-color")) color.* = Color.parse(v) catch color.*;
        if (std.mem.eql(u8, name, "stop-opacity")) opacity.* = fraction(v) orelse opacity.*;
    }

    /// The element `url(#id)` or `#id` names.
    fn ref(w: *Walker, v: []const u8) ?u32 {
        var t = std.mem.trim(u8, v, " ");
        if (std.mem.startsWith(u8, t, "url(")) t = std.mem.trim(u8, t[4 .. std.mem.indexOfScalar(u8, t, ')') orelse t.len], " '\"");
        if (t.len < 2 or t[0] != '#') return null;
        return w.ids.get(t[1..]);
    }

    /// A length in user units: px, em and ex of `parent`'s font, pt, or a percentage of
    /// `basis` (the view box's width when 0).
    fn length(w: *const Walker, parent: *const State, v: []const u8, basis: f32) ?f32 {
        const t = std.mem.trim(u8, v, " ");
        const units = [_]struct { []const u8, f32 }{ .{ "px", 1 }, .{ "pt", 4.0 / 3.0 }, .{ "pc", 16 }, .{ "mm", 96.0 / 25.4 }, .{ "cm", 96.0 / 2.54 }, .{ "in", 96 } };
        for (units) |u| if (std.mem.endsWith(u8, t, u[0])) return if (num(t[0 .. t.len - u[0].len])) |x| x * u[1] else null;
        if (std.mem.endsWith(u8, t, "em")) return if (num(t[0 .. t.len - 2])) |x| x * parent.size else null;
        if (std.mem.endsWith(u8, t, "ex")) return if (num(t[0 .. t.len - 2])) |x| x * parent.size / 2 else null;
        if (std.mem.endsWith(u8, t, "%")) return if (num(t[0 .. t.len - 1])) |x| x * (if (basis > 0) basis else w.view[2]) / 100 else null;
        return num(t);
    }

    fn dashes(w: *Walker, parent: *const State, v: []const u8) ?[]const f32 {
        if (std.mem.eql(u8, v, "none")) return &.{};
        var list: std.ArrayList(f32) = .empty;
        var it = std.mem.tokenizeAny(u8, v, ", ");
        var total: f32 = 0;
        while (it.next()) |tok| {
            const x = w.length(parent, tok, 0) orelse return null;
            if (x < 0) return null;
            total += x;
            list.append(w.arena, x) catch return null;
        }
        if (total == 0) return &.{};
        // An odd list repeats to make it even.
        if (list.items.len % 2 == 1) {
            list.ensureUnusedCapacity(w.arena, list.items.len) catch return null;
            list.appendSliceAssumeCapacity(list.items);
        }
        return list.items;
    }

    // Drawing.

    fn walk(w: *Walker, idx: u32, inherited: *const State, up: ?*const css.Subject, m: Transform) Error!void {
        const n = &w.nodes.items[idx];
        if (n.name.len == 0) return;
        if (w.budget == 0 or w.nesting >= 256) return;
        w.budget -= 1;
        w.nesting += 1;
        defer w.nesting -= 1;
        const subject = subjectOf(n, up);
        const s = try w.style(n, inherited, &subject);
        if (s.hidden) return;
        var t = m;
        if (attr(n.attrs, "transform")) |tv| t = m.mul(parseTransform(tv) orelse .identity);
        const name = n.name;
        const eql = std.mem.eql;
        if (eql(u8, name, "svg")) {
            if (idx != w.root) t = t.mul(.translate(w.length(&s, attr(n.attrs, "x") orelse "0", 0) orelse 0, w.length(&s, attr(n.attrs, "y") orelse "0", 0) orelse 0));
            try w.children(idx, &s, &subject, t);
        } else if (eql(u8, name, "g") or eql(u8, name, "a") or eql(u8, name, "switch")) {
            try w.children(idx, &s, &subject, t);
        } else if (eql(u8, name, "use")) {
            const target = w.ref(attr(n.attrs, "href") orelse return) orelse return;
            if (w.depth >= 16) return;
            w.depth += 1;
            defer w.depth -= 1;
            const at = t.mul(.translate(w.length(&s, attr(n.attrs, "x") orelse "0", 0) orelse 0, w.length(&s, attr(n.attrs, "y") orelse "0", 0) orelse 0));
            if (eql(u8, w.nodes.items[target].name, "symbol")) {
                try w.children(target, &s, &subject, at);
            } else try w.walk(target, &s, &subject, at);
        } else if (eql(u8, name, "text")) {
            try w.text(idx, &s, &subject, t);
        } else if (try shape(w, &s, name, n.attrs)) |d| {
            try w.draw(name, d, &s, t);
        }
        // Anything else, from `defs` and `marker` to `foreignObject`, draws only when used.
    }

    fn children(w: *Walker, idx: u32, s: *const State, subject: *const css.Subject, m: Transform) Error!void {
        for (w.nodes.items[idx].children.items) |c| try w.walk(c, s, subject, m);
    }

    fn draw(w: *Walker, name: []const u8, local: []const u8, s: *const State, m: Transform) Error!void {
        if (local.len == 0 or !s.visible) return;
        const k = @sqrt(@abs(m.determinant()));
        const d = if (isIdentity(m)) local else try transformPath(w.arena, local, m);
        if (d.len == 0) return;
        var line = s.line;
        line.width *= k;
        line.dash_offset *= k;
        if (k != 1 and line.dash.len > 0) {
            const ds = try w.arena.dupe(f32, line.dash);
            for (ds) |*x| x.* *= k;
            line.dash = ds;
        }
        const fill = if (s.fill) |c| c.withAlpha(c.a * s.fill_opacity * s.alpha) else null;
        const ink = if (s.stroke) |c| c.withAlpha(c.a * s.stroke_opacity * s.alpha) else null;
        const is_line = std.mem.eql(u8, name, "line");
        try w.parts.append(w.arena, .{
            .d = d,
            .fill = if (is_line) null else fill,
            .rule = s.rule,
            .stroke = if (line.width > 0) ink else null,
            .style = line,
        });
        const pathy = is_line or std.mem.eql(u8, name, "path") or std.mem.eql(u8, name, "polyline") or std.mem.eql(u8, name, "polygon");
        if (pathy and (s.marker_start != null or s.marker_end != null)) try w.markers(local, s, m);
    }

    /// The markers at a path's ends, turned along it.
    fn markers(w: *Walker, local: []const u8, s: *const State, m: Transform) Error!void {
        var path: Path = .{};
        svg.parse(w.arena, local, &path) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidPath => return,
        };
        const ends = pathEnds(&path) orelse return;
        if (s.marker_start) |r| try w.marker(r, ends.start, ends.start_angle, true, s.line.width, m);
        if (s.marker_end) |r| try w.marker(r, ends.end, ends.end_angle, false, s.line.width, m);
    }

    fn marker(w: *Walker, r: []const u8, at: [2]f32, angle: f32, start: bool, width: f32, m: Transform) Error!void {
        const idx = w.ref(r) orelse return;
        const n = &w.nodes.items[idx];
        if (!std.mem.eql(u8, n.name, "marker") or w.depth >= 8) return;
        w.depth += 1;
        defer w.depth -= 1;
        const own = try w.inheritedAt(idx);
        const orient = attr(n.attrs, "orient") orelse "0";
        const turn: f32 = if (std.mem.eql(u8, orient, "auto"))
            angle
        else if (std.mem.eql(u8, orient, "auto-start-reverse"))
            (if (start) angle + std.math.pi else angle)
        else
            std.math.degreesToRadians(num(std.mem.trimEnd(u8, orient, "deg")) orelse 0);
        const units: f32 = if (std.mem.eql(u8, attr(n.attrs, "markerUnits") orelse "", "userSpaceOnUse")) 1 else width;
        const mw = w.length(&own.state, attr(n.attrs, "markerWidth") orelse "3", 0) orelse 3;
        const mh = w.length(&own.state, attr(n.attrs, "markerHeight") orelse "3", 0) orelse 3;
        var k: f32 = 1;
        if (attr(n.attrs, "viewBox")) |v| {
            var nums = numbers(v);
            _ = nums.next();
            _ = nums.next();
            const vw = nums.next() orelse 0;
            const vh = nums.next() orelse 0;
            if (vw > 0 and vh > 0) k = @min(mw / vw, mh / vh);
        }
        const ref_x = w.length(&own.state, attr(n.attrs, "refX") orelse "0", 0) orelse 0;
        const ref_y = w.length(&own.state, attr(n.attrs, "refY") orelse "0", 0) orelse 0;
        const t = m.mul(.translate(at[0], at[1])).mul(.rotate(turn)).mul(.scale(units * k, units * k)).mul(.translate(-ref_x, -ref_y));
        try w.children(idx, &own.state, own.subject, t);
    }

    const Styled = struct { state: State, subject: *const css.Subject };

    /// The style of the element at `idx`, as its ancestors give it: what a marker's contents
    /// inherit, wherever it is used.
    fn inheritedAt(w: *Walker, idx: u32) Error!Styled {
        var chain: std.ArrayList(u32) = .empty;
        var at: ?u32 = idx;
        while (at) |i| : (at = w.nodes.items[i].parent) try chain.append(w.arena, i);
        var state: State = .{};
        var subject: ?*const css.Subject = null;
        var i = chain.items.len;
        while (i > 0) {
            i -= 1;
            const n = &w.nodes.items[chain.items[i]];
            const sub = try w.arena.create(css.Subject);
            sub.* = subjectOf(n, subject);
            state = try w.style(n, &state, sub);
            subject = sub;
        }
        return .{ .state = state, .subject = subject.? };
    }

    // Text.

    fn text(w: *Walker, idx: u32, s: *const State, subject: *const css.Subject, m: Transform) Error!void {
        w.pending = .{};
        w.position(&w.nodes.items[idx], s);
        w.space = true;
        w.first = true;
        const start = w.parts.items.len;
        try w.runs(idx, s, subject, m);
        // No space at the end.
        var i = w.parts.items.len;
        while (i > start) {
            i -= 1;
            const t = &(w.parts.items[i].text orelse continue);
            if (t.content.len > 0 and t.content[t.content.len - 1] == ' ') t.content = t.content[0 .. t.content.len - 1];
            if (t.content.len > 0) break;
        }
    }

    /// `x`, `y`, `dx` and `dy` for the run that comes next.
    fn position(w: *Walker, n: *const Node, s: *const State) void {
        const first = struct {
            fn of(v: ?[]const u8) ?[]const u8 {
                var it = std.mem.tokenizeAny(u8, v orelse return null, ", ");
                return it.next();
            }
        }.of;
        if (first(attr(n.attrs, "x"))) |v| w.pending.x = w.length(s, v, 0);
        if (first(attr(n.attrs, "y"))) |v| w.pending.y = w.length(s, v, w.view[3]);
        if (first(attr(n.attrs, "dx"))) |v| w.pending.dx += w.length(s, v, 0) orelse 0;
        if (first(attr(n.attrs, "dy"))) |v| w.pending.dy += w.length(s, v, w.view[3]) orelse 0;
    }

    fn runs(w: *Walker, idx: u32, s: *const State, subject: *const css.Subject, m: Transform) Error!void {
        if (w.nesting >= 256) return;
        w.nesting += 1;
        defer w.nesting -= 1;
        for (w.nodes.items[idx].children.items) |c| {
            const n = &w.nodes.items[c];
            if (n.name.len == 0) {
                try w.run(n.text, s, m);
                continue;
            }
            const eql = std.mem.eql;
            if (!(eql(u8, n.name, "tspan") or eql(u8, n.name, "a") or eql(u8, n.name, "textPath"))) continue;
            const sub = subjectOf(n, subject);
            const st = try w.style(n, s, &sub);
            if (st.hidden) continue;
            w.position(n, &st);
            try w.runs(c, &st, &sub, m);
        }
    }

    /// Characters as SVG sets them by default: newlines gone, tabs as spaces, runs of spaces
    /// as one, none at the start.
    fn run(w: *Walker, raw: []const u8, s: *const State, m: Transform) Error!void {
        var out: std.ArrayList(u8) = .empty;
        for (raw) |ch0| {
            if (ch0 == '\n' or ch0 == '\r') continue;
            const ch = if (ch0 == '\t') ' ' else ch0;
            if (ch == ' ' and w.space) continue;
            w.space = ch == ' ';
            try out.append(w.arena, ch);
        }
        if (out.items.len == 0) return;
        const fill = if (s.fill) |c| c.withAlpha(c.a * s.fill_opacity * s.alpha) else null;
        try w.parts.append(w.arena, .{ .d = "", .fill = if (s.visible) fill else null, .text = .{
            .x = w.pending.x,
            .y = w.pending.y,
            .dx = w.pending.dx,
            .dy = w.pending.dy,
            .content = out.items,
            .family = s.family,
            .size = s.size,
            .weight = s.weight,
            .italic = s.italic,
            .anchor = s.anchor,
            .baseline = s.baseline,
            .transform = m,
            .first = w.first,
        } });
        w.first = false;
        w.pending = .{};
    }
};

fn attr(attrs: []const Attr, name: []const u8) ?[]const u8 {
    for (attrs) |a| if (std.mem.eql(u8, a.name, name)) return a.value;
    return null;
}

/// The `>` that ends the tag opening at `lt`, outside quoted values.
fn tagEnd(s: []const u8, lt: usize) ?usize {
    var q: u8 = 0;
    var i = lt + 1;
    while (i < s.len) : (i += 1) {
        const c = s[i];
        if (q != 0) {
            if (c == q) q = 0;
        } else if (c == '"' or c == '\'') {
            q = c;
        } else if (c == '>') return i;
    }
    return null;
}

fn nextAttr(s: []const u8, i: *usize) Error!?Attr {
    while (i.* < s.len and std.ascii.isWhitespace(s[i.*])) i.* += 1;
    if (i.* >= s.len) return null;
    const eq = std.mem.indexOfScalarPos(u8, s, i.*, '=') orelse return error.InvalidSvg;
    const name = std.mem.trim(u8, s[i.*..eq], " \t\r\n");
    var q = eq + 1;
    while (q < s.len and std.ascii.isWhitespace(s[q])) q += 1;
    if (q >= s.len or (s[q] != '"' and s[q] != '\'')) return error.InvalidSvg;
    const end = std.mem.indexOfScalarPos(u8, s, q + 1, s[q]) orelse return error.InvalidSvg;
    i.* = end + 1;
    return .{ .name = name, .value = s[q + 1 .. end] };
}

/// `raw` with its character and entity references decoded; unknown entities stay as written.
fn decode(arena: std.mem.Allocator, raw: []const u8) Error![]const u8 {
    if (std.mem.indexOfScalar(u8, raw, '&') == null) return raw;
    var out: std.ArrayList(u8) = .empty;
    var k: usize = 0;
    while (k < raw.len) {
        const ch = raw[k];
        if (ch != '&') {
            try out.append(arena, ch);
            k += 1;
            continue;
        }
        const semi = std.mem.indexOfScalarPos(u8, raw, k, ';') orelse {
            try out.appendSlice(arena, raw[k..]);
            break;
        };
        const name = raw[k + 1 .. semi];
        const eql = std.mem.eql;
        const cp: ?u21 = if (eql(u8, name, "amp")) '&' else if (eql(u8, name, "lt")) '<' else if (eql(u8, name, "gt")) '>' else if (eql(u8, name, "quot")) '"' else if (eql(u8, name, "apos")) '\'' else if (eql(u8, name, "nbsp")) 0xA0 else if (name.len > 1 and name[0] == '#')
            (if (name[1] == 'x' or name[1] == 'X') std.fmt.parseInt(u21, name[2..], 16) else std.fmt.parseInt(u21, name[1..], 10)) catch null
        else
            null;
        if (cp) |c| {
            var buf: [4]u8 = undefined;
            const len = std.unicode.utf8Encode(c, &buf) catch 0;
            try out.appendSlice(arena, buf[0..len]);
        } else try out.appendSlice(arena, raw[k .. semi + 1]);
        k = semi + 1;
    }
    return out.items;
}

fn num(s: []const u8) ?f32 {
    const v = std.fmt.parseFloat(f32, std.mem.trim(u8, s, " ")) catch return null;
    // "nan" and "inf" parse, and are no lengths.
    return if (std.math.isFinite(v)) v else null;
}

/// A number, or a percentage as a fraction, clamped to 0..1.
fn fraction(v: []const u8) ?f32 {
    const x = if (std.mem.endsWith(u8, v, "%")) (num(v[0 .. v.len - 1]) orelse return null) / 100 else num(v) orelse return null;
    return std.math.clamp(x, 0, 1);
}

const Numbers = std.mem.TokenIterator(u8, .any);

fn numbers(v: []const u8) struct {
    it: Numbers,
    fn next(self: *@This()) ?f32 {
        return num(self.it.next() orelse return null);
    }
} {
    return .{ .it = std.mem.tokenizeAny(u8, v, ", \t\r\n") };
}

/// The attribute `name` as a length, a percentage being of `basis`; 0 without it.
fn attrLength(w: *const Walker, s: *const State, a: []const Attr, name: []const u8, basis: f32) f32 {
    return w.length(s, attr(a, name) orelse return 0, basis) orelse 0;
}

/// A basic shape's outline as path data, or null for an element that is not a shape.
fn shape(walker: *const Walker, s: *const State, name: []const u8, a: []const Attr) Error!?[]const u8 {
    const eql = std.mem.eql;
    const arena = walker.arena;
    const size = [2]f32{ walker.view[2], walker.view[3] };
    if (eql(u8, name, "path")) return attr(a, "d") orelse "";
    if (eql(u8, name, "rect")) {
        const x = attrLength(walker, s, a, "x", size[0]);
        const y = attrLength(walker, s, a, "y", size[1]);
        const w = attrLength(walker, s, a, "width", size[0]);
        const h = attrLength(walker, s, a, "height", size[1]);
        if (w <= 0 or h <= 0) return "";
        var rx: ?f32 = if (attr(a, "rx")) |v| walker.length(s, v, size[0]) else null;
        var ry: ?f32 = if (attr(a, "ry")) |v| walker.length(s, v, size[1]) else null;
        if (rx == null) rx = ry;
        if (ry == null) ry = rx;
        const r = [2]f32{ @min(rx orelse 0, w / 2), @min(ry orelse 0, h / 2) };
        if (r[0] <= 0 or r[1] <= 0) return try std.fmt.allocPrint(arena, "M{d} {d}h{d}v{d}h{d}z", .{ x, y, w, h, -w });
        return try std.fmt.allocPrint(arena, "M{d} {d}h{d}a{d} {d} 0 0 1 {d} {d}v{d}a{d} {d} 0 0 1 {d} {d}h{d}a{d} {d} 0 0 1 {d} {d}v{d}a{d} {d} 0 0 1 {d} {d}z", .{
            x + r[0],        y,            w - 2 * r[0],
            r[0],            r[1],         r[0],
            r[1],            h - 2 * r[1], r[0],
            r[1],            -r[0],        r[1],
            -(w - 2 * r[0]), r[0],         r[1],
            -r[0],           -r[1],        -(h - 2 * r[1]),
            r[0],            r[1],         r[0],
            -r[1],
        });
    }
    if (eql(u8, name, "circle") or eql(u8, name, "ellipse")) {
        const cx = attrLength(walker, s, a, "cx", size[0]);
        const cy = attrLength(walker, s, a, "cy", size[1]);
        const rx = if (eql(u8, name, "circle")) attrLength(walker, s, a, "r", @sqrt((size[0] * size[0] + size[1] * size[1]) / 2)) else attrLength(walker, s, a, "rx", size[0]);
        const ry = if (eql(u8, name, "circle")) rx else attrLength(walker, s, a, "ry", size[1]);
        if (rx <= 0 or ry <= 0) return "";
        return try std.fmt.allocPrint(arena, "M{d} {d}a{d} {d} 0 1 0 {d} 0a{d} {d} 0 1 0 {d} 0z", .{ cx - rx, cy, rx, ry, 2 * rx, rx, ry, -2 * rx });
    }
    if (eql(u8, name, "line")) {
        return try std.fmt.allocPrint(arena, "M{d} {d}L{d} {d}", .{ attrLength(walker, s, a, "x1", size[0]), attrLength(walker, s, a, "y1", size[1]), attrLength(walker, s, a, "x2", size[0]), attrLength(walker, s, a, "y2", size[1]) });
    }
    if (eql(u8, name, "polyline") or eql(u8, name, "polygon")) {
        const pts = attr(a, "points") orelse "";
        if (std.mem.trim(u8, pts, " \t\r\n").len == 0) return "";
        return try std.fmt.allocPrint(arena, "M{s}{s}", .{ pts, if (eql(u8, name, "polygon")) "z" else "" });
    }
    return null;
}

fn isIdentity(m: Transform) bool {
    return m.a == 1 and m.b == 0 and m.c == 0 and m.d == 1 and m.tx == 0 and m.ty == 0;
}

/// A `transform` attribute's list, as one transform; null when it does not parse.
pub fn parseTransform(v: []const u8) ?Transform {
    var t: Transform = .identity;
    var i: usize = 0;
    while (i < v.len) {
        while (i < v.len and (std.ascii.isWhitespace(v[i]) or v[i] == ',')) i += 1;
        if (i >= v.len) break;
        const open = std.mem.indexOfScalarPos(u8, v, i, '(') orelse return null;
        const close = std.mem.indexOfScalarPos(u8, v, open, ')') orelse return null;
        const name = std.mem.trim(u8, v[i..open], " \t\r\n");
        var args: [6]f32 = .{ 0, 0, 0, 0, 0, 0 };
        var n: usize = 0;
        var it = numbers(v[open + 1 .. close]);
        while (it.next()) |x| : (n += 1) {
            if (n >= 6) return null;
            args[n] = x;
        }
        const eql = std.mem.eql;
        const step: Transform = if (eql(u8, name, "translate"))
            .translate(args[0], if (n > 1) args[1] else 0)
        else if (eql(u8, name, "scale"))
            .scale(args[0], if (n > 1) args[1] else args[0])
        else if (eql(u8, name, "rotate"))
            Transform.rotate(std.math.degreesToRadians(args[0])).around(if (n > 2) args[1] else 0, if (n > 2) args[2] else 0)
        else if (eql(u8, name, "skewX"))
            .{ .c = @tan(std.math.degreesToRadians(args[0])) }
        else if (eql(u8, name, "skewY"))
            .{ .b = @tan(std.math.degreesToRadians(args[0])) }
        else if (eql(u8, name, "matrix") and n == 6)
            .{ .a = args[0], .b = args[1], .c = args[2], .d = args[3], .tx = args[4], .ty = args[5] }
        else
            return null;
        t = t.mul(step);
        i = close + 1;
    }
    return t;
}

/// Path data `d` moved by `m`; empty when it does not parse.
pub fn transformPath(arena: std.mem.Allocator, d: []const u8, m: Transform) error{OutOfMemory}![]const u8 {
    var path: Path = .{};
    svg.parse(arena, d, &path) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.InvalidPath => return "",
    };
    var out: std.ArrayList(u8) = .empty;
    var k: usize = 0;
    for (path.verbs.items) |verb| {
        const count: usize = switch (verb) {
            .move, .line => 1,
            .quad => 2,
            .cubic => 3,
            .close => 0,
        };
        try out.append(arena, switch (verb) {
            .move => 'M',
            .line => 'L',
            .quad => 'Q',
            .cubic => 'C',
            .close => 'Z',
        });
        for (path.points.items[k .. k + count], 0..) |p, j| {
            const q = m.apply(p[0], p[1]);
            try out.print(arena, "{s}{d} {d}", .{ if (j > 0) " " else "", q[0], q[1] });
        }
        k += count;
    }
    return out.items;
}

const Ends = struct { start: [2]f32, start_angle: f32, end: [2]f32, end_angle: f32 };

/// Where a path starts and ends, and which way it goes there.
fn pathEnds(path: *const Path) ?Ends {
    const pts = path.points.items;
    if (path.verbs.items.len < 2 or pts.len < 2) return null;
    var e: Ends = .{ .start = pts[0], .start_angle = 0, .end = pts[0], .end_angle = 0 };
    var k: usize = 0;
    var prev: [2]f32 = pts[0];
    var sub: [2]f32 = pts[0];
    var started = false;
    for (path.verbs.items) |verb| {
        switch (verb) {
            .move => {
                prev = pts[k];
                sub = prev;
                k += 1;
            },
            .close => {
                if (dist(prev, sub) > 0) {
                    e.end_angle = dir(prev, sub);
                    e.end = sub;
                }
                prev = sub;
            },
            .line, .quad, .cubic => {
                const count: usize = switch (verb) {
                    .line => 1,
                    .quad => 2,
                    else => 3,
                };
                const seg = pts[k .. k + count];
                const last = seg[count - 1];
                if (!started) {
                    e.start = prev;
                    const toward = for (seg) |p| {
                        if (dist(p, prev) > 1e-6) break p;
                    } else last;
                    e.start_angle = dir(prev, toward);
                    started = true;
                }
                var from = prev;
                var j = count;
                while (j > 0) {
                    j -= 1;
                    const p = if (j == 0) prev else seg[j - 1];
                    if (dist(p, last) > 1e-6) {
                        from = p;
                        break;
                    }
                }
                e.end_angle = dir(from, last);
                e.end = last;
                prev = last;
                k += count;
            },
        }
    }
    return if (started) e else null;
}

fn dist(a: [2]f32, b: [2]f32) f32 {
    return @abs(a[0] - b[0]) + @abs(a[1] - b[1]);
}

fn dir(a: [2]f32, b: [2]f32) f32 {
    return std.math.atan2(b[1] - a[1], b[0] - a[0]);
}

const testing = std.testing;

test "documents: groups pass paint down, shapes become path data" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const doc = try parse(arena.allocator(),
        \\<svg xmlns='http://www.w3.org/2000/svg' width='80' height='40'>
        \\<!-- dots --><g fill='#E2D8C7' fill-opacity='0.5'><rect x='4' y='7' width='1' height='1'/>
        \\<circle cx='10' cy='10' r='2'/></g>
        \\<path d='M0 12 Q40 4 80 12' fill='none' stroke='#000' stroke-opacity='0.25' stroke-width='2'/>
        \\</svg>
    );
    try testing.expectEqual([2]f32{ 80, 40 }, doc.size);
    try testing.expectEqual([4]f32{ 0, 0, 80, 40 }, doc.view);
    try testing.expectEqual(@as(usize, 3), doc.parts.len);
    try testing.expectEqualStrings("M4 7h1v1h-1z", doc.parts[0].d);
    try testing.expect(doc.parts[0].fill.?.eql8(Color.hex("#E2D8C7").withAlpha(0.5)));
    try testing.expectEqual(@as(?Color, null), doc.parts[0].stroke);
    try testing.expectEqual(@as(?Color, null), doc.parts[2].fill);
    try testing.expect(doc.parts[2].stroke.?.eql8(Color.black.withAlpha(0.25)));
    try testing.expectEqual(@as(f32, 2), doc.parts[2].style.width);
    for (doc.parts) |part| {
        var path: Path = .{};
        try svg.parse(arena.allocator(), part.d, &path);
    }
}

test "documents: transforms, sheets, style attributes, use, gradients and what is left out" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const doc = try parse(arena.allocator(),
        \\<svg id="m" width="100%" viewBox="0 0 100 50" xmlns:xlink="http://www.w3.org/1999/xlink">
        \\<style>#m .node rect{fill:#ECECFF;stroke:#9370DB;stroke-width:1px}#m .edge{stroke:hsl(0,0%,20%);stroke-dasharray:3}</style>
        \\<defs><linearGradient id="g"><stop offset="0" stop-color="red"/></linearGradient>
        \\<rect id="dot" width="2" height="2"/></defs>
        \\<g class="node" transform="translate(10, 20) scale(2)"><rect x="0" y="0" width="5" height="5" style="stroke-width: 2"/></g>
        \\<path class="edge" d="M0 0L10 0" fill="none"/>
        \\<rect width="4" height="4" fill="url(#g)" display="none"/>
        \\<use xlink:href="#dot" x="30" y="1" fill="url(#g)"/>
        \\<foreignObject><div>html</div></foreignObject><filter id="f"/>
        \\</svg>
    );
    try testing.expectEqual([2]f32{ 100, 50 }, doc.size);
    try testing.expectEqual(@as(usize, 3), doc.parts.len);
    const node = doc.parts[0];
    try testing.expectEqualStrings("M10 20L20 20L20 30L10 30Z", node.d);
    try testing.expect(node.fill.?.eql8(Color.hex("#ECECFF")));
    try testing.expect(node.stroke.?.eql8(Color.hex("#9370DB")));
    // The style attribute wins over the sheet, and the scale widens it.
    try testing.expectEqual(@as(f32, 4), node.style.width);
    const edge = doc.parts[1];
    try testing.expect(edge.stroke.?.eql8(Color.hex("#333333")));
    try testing.expectEqualSlices(f32, &.{ 3, 3 }, edge.style.dash);
    const dot = doc.parts[2];
    try testing.expectEqualStrings("M30 1L32 1L32 3L30 3Z", dot.d);
    try testing.expect(dot.fill.?.eql8(Color.hex("#ff0000")));
}

test "documents: markers turn with the line at its ends" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const doc = try parse(arena.allocator(),
        \\<svg width="100" height="100">
        \\<marker id="arrow" viewBox="0 0 10 10" refX="10" refY="5" markerWidth="10" markerHeight="10" markerUnits="userSpaceOnUse" orient="auto"><path d="M0 0L10 5L0 10z"/></marker>
        \\<path d="M10 10 L10 50" stroke="#000" marker-end="url(#arrow)"/>
        \\</svg>
    );
    try testing.expectEqual(@as(usize, 2), doc.parts.len);
    // Pointing down, its tip at the line's end.
    var path: Path = .{};
    try svg.parse(arena.allocator(), doc.parts[1].d, &path);
    const p = path.points.items;
    try testing.expectApproxEqAbs(@as(f32, 15), p[0][0], 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 40), p[0][1], 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 10), p[1][0], 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 50), p[1][1], 1e-4);
}

test "documents: text runs keep their place, font and fill for whoever has fonts" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const doc = try parse(arena.allocator(),
        \\<svg xmlns='http://www.w3.org/2000/svg' width='66' height='36' font-size="10">
        \\<text x='2' y='10' font-family='monospace' font-size='9' fill='#fff' fill-opacity='0.5'>3 7  1
        \\ &amp; &#x41;</text><text x='33' y='22' text-anchor='middle' font-weight='bold'/>
        \\<g transform="translate(5,5)"><text y="-1" style="text-anchor: middle; dominant-baseline: central"><tspan x="0" dy="1.1em">Hello</tspan><tspan font-weight="bold"> world </tspan></text></g>
        \\</svg>
    );
    try testing.expect(doc.hasText());
    try testing.expectEqual(@as(usize, 3), doc.parts.len);
    const t = doc.parts[0].text.?;
    try testing.expectEqualStrings("3 7 1 & A", t.content);
    try testing.expectEqual(@as(?f32, 2), t.x);
    try testing.expectEqual(@as(?f32, 10), t.y);
    try testing.expectEqualStrings("monospace", t.family);
    try testing.expectEqual(@as(f32, 9), t.size);
    try testing.expect(doc.parts[0].fill.?.eql8(Color.white.withAlpha(0.5)));

    const hello = doc.parts[1].text.?;
    try testing.expectEqualStrings("Hello", hello.content);
    try testing.expectEqual(@as(?f32, 0), hello.x);
    try testing.expectEqual(@as(?f32, -1), hello.y);
    try testing.expectApproxEqAbs(@as(f32, 11), hello.dy, 1e-4);
    try testing.expectEqual(Document.Text.Anchor.middle, hello.anchor);
    try testing.expectEqual(Document.Text.Baseline.central, hello.baseline);
    try testing.expectEqual(@as(f32, 5), hello.transform.tx);
    try testing.expect(hello.first);
    const world = doc.parts[2].text.?;
    try testing.expectEqualStrings(" world", world.content);
    try testing.expectEqual(@as(?f32, null), world.x);
    try testing.expectEqual(@as(u16, 700), world.weight);
    try testing.expect(!world.first);
}

test "transform lists compose left to right" {
    const t = parseTransform("translate(10 20) rotate(90) scale(2, 3)").?;
    const p = t.apply(1, 1);
    try testing.expectApproxEqAbs(@as(f32, 7), p[0], 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 22), p[1], 1e-4);
    try testing.expectEqual(@as(?Transform, null), parseTransform("wobble(3)"));
}

test "documents: a heavy bolder text and an odd dash list" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const doc = try parse(arena.allocator(), "<svg viewBox='0 0 9 9'><g font-weight='65500' stroke='#fff' stroke-dasharray='1 2 3 4 5 6 7 8 9'><text font-weight='bolder'>a</text><path d='M0 0h9'/></g></svg>");
    try testing.expect(doc.parts.len > 0);
}

test "documents: physical units and percentages size the image and its shapes" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const doc = try parse(arena.allocator(), "<svg width='2in' height='1in'><rect width='1in' height='50%'/><circle cx='50%' cy='1pc' r='12pt'/></svg>");
    try testing.expectEqual([2]f32{ 192, 96 }, doc.size);
    try testing.expectEqualStrings("M0 0h96v48h-96z", doc.parts[0].d);
    try testing.expectEqualStrings("M80 16a16 16 0 1 0 32 0a16 16 0 1 0 -32 0z", doc.parts[1].d);
}
