//! SVG path data (`d`) into a `Path`: every command, absolute and relative, with smooth curves
//! reflected and arcs as cubic segments of at most a quarter turn. And small SVG documents
//! into a `Document`: their shapes as path data, each with its own fill and stroke.

const std = @import("std");
const Color = @import("core").Color;
const Path = @import("Path.zig");
const stroke = @import("stroke.zig");

pub const Error = error{ OutOfMemory, InvalidPath };

pub fn parse(gpa: std.mem.Allocator, d: []const u8, out: *Path) Error!void {
    var s: Scanner = .{ .s = d };
    var cmd: u8 = 0;
    var cur: [2]f32 = .{ 0, 0 };
    var start: [2]f32 = .{ 0, 0 };
    // The last control point, for S and T.
    var ctrl: [2]f32 = .{ 0, 0 };
    var prev: u8 = 0;
    while (true) {
        s.skip();
        if (s.i >= s.s.len) break;
        const ch = s.s[s.i];
        if (std.ascii.isAlphabetic(ch)) {
            cmd = ch;
            s.i += 1;
        } else if (cmd == 0) {
            return error.InvalidPath;
        }
        const rel = std.ascii.isLower(cmd);
        const o: [2]f32 = if (rel) cur else .{ 0, 0 };
        const up = std.ascii.toUpper(cmd);
        switch (up) {
            'M' => {
                cur = .{ o[0] + try s.num(), o[1] + try s.num() };
                start = cur;
                try out.moveTo(gpa, cur[0], cur[1]);
                // Pairs after a moveto are linetos.
                cmd = if (rel) 'l' else 'L';
            },
            'L' => {
                cur = .{ o[0] + try s.num(), o[1] + try s.num() };
                try out.lineTo(gpa, cur[0], cur[1]);
            },
            'H' => {
                cur[0] = o[0] + try s.num();
                try out.lineTo(gpa, cur[0], cur[1]);
            },
            'V' => {
                cur[1] = o[1] + try s.num();
                try out.lineTo(gpa, cur[0], cur[1]);
            },
            'C', 'S' => {
                const c1: [2]f32 = if (up == 'C')
                    .{ o[0] + try s.num(), o[1] + try s.num() }
                else if (prev == 'C' or prev == 'S')
                    .{ 2 * cur[0] - ctrl[0], 2 * cur[1] - ctrl[1] }
                else
                    cur;
                const c2: [2]f32 = .{ o[0] + try s.num(), o[1] + try s.num() };
                const p: [2]f32 = .{ o[0] + try s.num(), o[1] + try s.num() };
                try out.cubicTo(gpa, c1[0], c1[1], c2[0], c2[1], p[0], p[1]);
                ctrl = c2;
                cur = p;
            },
            'Q', 'T' => {
                const c: [2]f32 = if (up == 'Q')
                    .{ o[0] + try s.num(), o[1] + try s.num() }
                else if (prev == 'Q' or prev == 'T')
                    .{ 2 * cur[0] - ctrl[0], 2 * cur[1] - ctrl[1] }
                else
                    cur;
                const p: [2]f32 = .{ o[0] + try s.num(), o[1] + try s.num() };
                try out.quadTo(gpa, c[0], c[1], p[0], p[1]);
                ctrl = c;
                cur = p;
            },
            'A' => {
                const rx = try s.num();
                const ry = try s.num();
                const rot = try s.num();
                const large = try s.flag();
                const sweep = try s.flag();
                const p: [2]f32 = .{ o[0] + try s.num(), o[1] + try s.num() };
                try arc(gpa, out, cur, p, rx, ry, rot, large, sweep);
                cur = p;
            },
            'Z' => {
                try out.close(gpa);
                cur = start;
            },
            else => return error.InvalidPath,
        }
        prev = up;
    }
}

const Scanner = struct {
    s: []const u8,
    i: usize = 0,

    fn skip(sc: *Scanner) void {
        while (sc.i < sc.s.len and (std.ascii.isWhitespace(sc.s[sc.i]) or sc.s[sc.i] == ',')) sc.i += 1;
    }

    fn num(sc: *Scanner) Error!f32 {
        sc.skip();
        const start = sc.i;
        if (sc.i < sc.s.len and (sc.s[sc.i] == '-' or sc.s[sc.i] == '+')) sc.i += 1;
        var dot = false;
        while (sc.i < sc.s.len) : (sc.i += 1) {
            const c = sc.s[sc.i];
            if (c == '.') {
                // A second dot starts the next number: "1.5.5" is 1.5 and .5.
                if (dot) break;
                dot = true;
            } else if (c == 'e' or c == 'E') {
                sc.i += 1;
                if (sc.i < sc.s.len and (sc.s[sc.i] == '-' or sc.s[sc.i] == '+')) sc.i += 1;
            } else if (!std.ascii.isDigit(c)) break;
        }
        return std.fmt.parseFloat(f32, sc.s[start..sc.i]) catch error.InvalidPath;
    }

    /// Arc flags are one digit and need no separator: "a1 1 0 011 1".
    fn flag(sc: *Scanner) Error!bool {
        sc.skip();
        if (sc.i >= sc.s.len or (sc.s[sc.i] != '0' and sc.s[sc.i] != '1')) return error.InvalidPath;
        defer sc.i += 1;
        return sc.s[sc.i] == '1';
    }
};

/// An SVG image: shapes in a view box, drawn in order, scaled to the box it is drawn into
/// (centered and fitted, as `preserveAspectRatio` defaults to).
pub const Document = struct {
    /// Its intrinsic width and height.
    size: [2]f32,
    /// The view box: x, y, width, height.
    view: [4]f32,
    parts: []const Part,

    pub const Part = struct {
        /// SVG path data.
        d: []const u8,
        fill: ?Color = null,
        rule: Path.FillRule = .nonzero,
        stroke: ?Color = null,
        style: stroke.Style = .{},
        /// Text, which draws once its glyphs' outlines are made its `d`: the scene has no fonts,
        /// so whoever paints the image with fonts at hand does that (the element tree does).
        text: ?Text = null,
    };

    /// A `<text>` element: one line set at `x`, `y` on its baseline.
    pub const Text = struct {
        x: f32 = 0,
        y: f32 = 0,
        content: []const u8,
        /// A CSS font family list.
        family: []const u8 = "sans-serif",
        size: f32 = 16,
        weight: u16 = 400,
        anchor: Anchor = .start,

        pub const Anchor = enum { start, middle, end };
    };

    /// Whether it has text to make into outlines before it draws.
    pub fn hasText(doc: *const Document) bool {
        for (doc.parts) |part| if (part.text != null) return true;
        return false;
    }
};

pub const DocumentError = error{ OutOfMemory, InvalidSvg, UnsupportedSvg };

/// Presentation attributes, inherited from the enclosing elements.
const Paint = struct {
    fill: ?Color = .black,
    fill_opacity: f32 = 1,
    rule: Path.FillRule = .nonzero,
    stroke: ?Color = null,
    stroke_opacity: f32 = 1,
    opacity: f32 = 1,
    style: stroke.Style = .{},
};

/// Parses an SVG document of `svg`, `g` and the basic shapes (`path`, `rect`, `circle`,
/// `ellipse`, `line`, `polyline`, `polygon`) and `text` with presentation attributes. Group
/// `opacity` multiplies into each shape, which is exact while the shapes do not overlap.
/// Transforms, `style` attributes, gradients, `tspan`s and references are unsupported. Strings in the result
/// are allocated with `arena`.
pub fn parseDocument(arena: std.mem.Allocator, text: []const u8) DocumentError!Document {
    var doc: Document = .{ .size = .{ 300, 150 }, .view = .{ 0, 0, 300, 150 }, .parts = &.{} };
    var parts: std.ArrayList(Document.Part) = .empty;
    var stack: std.ArrayList(Paint) = .empty;
    var seen_root = false;
    var i: usize = 0;
    while (std.mem.indexOfScalarPos(u8, text, i, '<')) |lt| {
        if (std.mem.startsWith(u8, text[lt..], "<!--")) {
            const end = std.mem.indexOfPos(u8, text, lt, "-->") orelse return error.InvalidSvg;
            i = end + 3;
            continue;
        }
        const gt = std.mem.indexOfScalarPos(u8, text, lt, '>') orelse return error.InvalidSvg;
        i = gt + 1;
        const tag = text[lt + 1 .. gt];
        if (tag.len == 0 or tag[0] == '?' or tag[0] == '!') continue;
        if (tag[0] == '/') {
            _ = stack.pop();
            continue;
        }
        const closed = tag[tag.len - 1] == '/';
        var el: Element = .{ .s = if (closed) tag[0 .. tag.len - 1] else tag };
        const name = el.name();
        // A group's opacity carries into its shapes along with the inherited paint.
        var paint = if (stack.items.len > 0) stack.items[stack.items.len - 1] else Paint{};
        var attrs: std.ArrayList(Attr) = .empty;
        while (try el.next()) |a| try attrs.append(arena, a);
        try applyPaint(&paint, attrs.items);

        if (std.mem.eql(u8, name, "svg")) {
            if (seen_root) return error.UnsupportedSvg;
            seen_root = true;
            const w = attr(attrs.items, "width");
            const h = attr(attrs.items, "height");
            if (attr(attrs.items, "viewBox")) |vb| {
                var sc: Scanner = .{ .s = vb };
                for (&doc.view) |*x| x.* = sc.num() catch return error.InvalidSvg;
                doc.size = .{ doc.view[2], doc.view[3] };
            }
            if (w) |v| doc.size[0] = try length(v);
            if (h) |v| doc.size[1] = try length(v);
            if (attr(attrs.items, "viewBox") == null) doc.view = .{ 0, 0, doc.size[0], doc.size[1] };
        } else if (!seen_root) {
            return error.InvalidSvg;
        } else if (std.mem.eql(u8, name, "g")) {
            // A group's paint is what its shapes inherit.
        } else if (try shape(arena, name, attrs.items)) |d| {
            const fill = if (paint.fill) |c| c.withAlpha(c.a * paint.fill_opacity * paint.opacity) else null;
            const line = if (paint.stroke) |c| c.withAlpha(c.a * paint.stroke_opacity * paint.opacity) else null;
            try parts.append(arena, .{
                .d = d,
                .fill = if (std.mem.eql(u8, name, "line")) null else fill,
                .rule = paint.rule,
                .stroke = if (paint.style.width > 0) line else null,
                .style = paint.style,
            });
        } else if (std.mem.eql(u8, name, "text")) {
            const raw = if (closed) "" else blk: {
                const lt2 = std.mem.indexOfScalarPos(u8, text, i, '<') orelse return error.InvalidSvg;
                if (!std.mem.startsWith(u8, text[lt2..], "</text")) return error.UnsupportedSvg;
                break :blk text[i..lt2];
            };
            const fill = if (paint.fill) |c| c.withAlpha(c.a * paint.fill_opacity * paint.opacity) else null;
            try parts.append(arena, .{ .d = "", .fill = fill, .rule = .nonzero, .text = .{
                .x = try number(attrs.items, "x"),
                .y = try number(attrs.items, "y"),
                .content = try textContent(arena, raw),
                .family = attr(attrs.items, "font-family") orelse "sans-serif",
                .size = if (attr(attrs.items, "font-size")) |v| try length(v) else 16,
                .weight = if (attr(attrs.items, "font-weight")) |v| try weight(v) else 400,
                .anchor = if (attr(attrs.items, "text-anchor")) |v| std.meta.stringToEnum(Document.Text.Anchor, v) orelse return error.InvalidSvg else .start,
            } });
        } else if (std.mem.eql(u8, name, "title") or std.mem.eql(u8, name, "desc")) {
            // Not drawn.
        } else return error.UnsupportedSvg;

        if (!closed) try stack.append(arena, paint);
    }
    if (!seen_root) return error.InvalidSvg;
    doc.parts = parts.items;
    return doc;
}

const Attr = struct { name: []const u8, value: []const u8 };

/// The attributes of an element's start tag.
const Element = struct {
    s: []const u8,
    i: usize = 0,

    fn name(el: *Element) []const u8 {
        while (el.i < el.s.len and !std.ascii.isWhitespace(el.s[el.i])) el.i += 1;
        return el.s[0..el.i];
    }

    fn next(el: *Element) DocumentError!?Attr {
        while (el.i < el.s.len and std.ascii.isWhitespace(el.s[el.i])) el.i += 1;
        if (el.i >= el.s.len) return null;
        const eq = std.mem.indexOfScalarPos(u8, el.s, el.i, '=') orelse return error.InvalidSvg;
        const n = std.mem.trim(u8, el.s[el.i..eq], " \t\r\n");
        var q = eq + 1;
        while (q < el.s.len and std.ascii.isWhitespace(el.s[q])) q += 1;
        if (q >= el.s.len or (el.s[q] != '"' and el.s[q] != '\'')) return error.InvalidSvg;
        const end = std.mem.indexOfScalarPos(u8, el.s, q + 1, el.s[q]) orelse return error.InvalidSvg;
        el.i = end + 1;
        return .{ .name = n, .value = el.s[q + 1 .. end] };
    }
};

fn attr(attrs: []const Attr, name: []const u8) ?[]const u8 {
    for (attrs) |a| if (std.mem.eql(u8, a.name, name)) return a.value;
    return null;
}

fn length(v: []const u8) DocumentError!f32 {
    const t = std.mem.trim(u8, v, " ");
    const n = if (std.mem.endsWith(u8, t, "px")) t[0 .. t.len - 2] else t;
    if (n.len > 0 and n[n.len - 1] == '%') return error.UnsupportedSvg;
    return std.fmt.parseFloat(f32, n) catch error.InvalidSvg;
}

fn weight(v: []const u8) DocumentError!u16 {
    const t = std.mem.trim(u8, v, " ");
    if (std.mem.eql(u8, t, "normal")) return 400;
    if (std.mem.eql(u8, t, "bold")) return 700;
    return std.fmt.parseInt(u16, t, 10) catch error.UnsupportedSvg;
}

/// Character data as SVG lays it out by default: entities decoded, newlines dropped, tabs as
/// spaces, runs of spaces as one, and none at either end.
fn textContent(arena: std.mem.Allocator, raw: []const u8) DocumentError![]const u8 {
    var out: std.ArrayList(u8) = .empty;
    var k: usize = 0;
    while (k < raw.len) {
        var ch = raw[k];
        k += 1;
        if (ch == '&') {
            const semi = std.mem.indexOfScalarPos(u8, raw, k, ';') orelse return error.InvalidSvg;
            const name = raw[k..semi];
            k = semi + 1;
            const cp: u21 = if (std.mem.eql(u8, name, "amp")) '&' else if (std.mem.eql(u8, name, "lt")) '<' else if (std.mem.eql(u8, name, "gt")) '>' else if (std.mem.eql(u8, name, "quot")) '"' else if (std.mem.eql(u8, name, "apos")) '\'' else if (name.len > 1 and name[0] == '#')
                (if (name[1] == 'x') std.fmt.parseInt(u21, name[2..], 16) else std.fmt.parseInt(u21, name[1..], 10)) catch return error.InvalidSvg
            else
                return error.UnsupportedSvg;
            var buf: [4]u8 = undefined;
            const n = std.unicode.utf8Encode(cp, &buf) catch return error.InvalidSvg;
            try out.appendSlice(arena, buf[0..n]);
            continue;
        }
        if (ch == '\n' or ch == '\r') continue;
        if (ch == '\t') ch = ' ';
        if (ch == ' ' and (out.items.len == 0 or out.items[out.items.len - 1] == ' ')) continue;
        try out.append(arena, ch);
    }
    if (out.items.len > 0 and out.items[out.items.len - 1] == ' ') out.items.len -= 1;
    return out.items;
}

fn number(attrs: []const Attr, name: []const u8) DocumentError!f32 {
    return length(attr(attrs, name) orelse return 0);
}

fn color(v: []const u8) DocumentError!?Color {
    const t = std.mem.trim(u8, v, " ");
    if (std.mem.eql(u8, t, "none")) return null;
    if (std.mem.eql(u8, t, "black")) return .black;
    if (std.mem.eql(u8, t, "white")) return .white;
    return Color.parse(t) catch error.UnsupportedSvg;
}

fn applyPaint(p: *Paint, attrs: []const Attr) DocumentError!void {
    for (attrs) |a| {
        const n = a.name;
        if (std.mem.eql(u8, n, "fill")) {
            p.fill = try color(a.value);
        } else if (std.mem.eql(u8, n, "fill-opacity")) {
            p.fill_opacity = try length(a.value);
        } else if (std.mem.eql(u8, n, "fill-rule")) {
            p.rule = if (std.mem.eql(u8, a.value, "evenodd")) .evenodd else .nonzero;
        } else if (std.mem.eql(u8, n, "stroke")) {
            p.stroke = try color(a.value);
        } else if (std.mem.eql(u8, n, "stroke-opacity")) {
            p.stroke_opacity = try length(a.value);
        } else if (std.mem.eql(u8, n, "stroke-width")) {
            p.style.width = try length(a.value);
        } else if (std.mem.eql(u8, n, "stroke-miterlimit")) {
            p.style.miter_limit = try length(a.value);
        } else if (std.mem.eql(u8, n, "stroke-linecap")) {
            p.style.cap = std.meta.stringToEnum(stroke.Cap, a.value) orelse return error.InvalidSvg;
        } else if (std.mem.eql(u8, n, "stroke-linejoin")) {
            p.style.join = std.meta.stringToEnum(stroke.Join, a.value) orelse return error.UnsupportedSvg;
        } else if (std.mem.eql(u8, n, "opacity")) {
            p.opacity *= try length(a.value);
        } else if (std.mem.eql(u8, n, "transform") or std.mem.eql(u8, n, "style") or
            std.mem.eql(u8, n, "stroke-dasharray") or std.mem.eql(u8, n, "clip-path") or
            std.mem.eql(u8, n, "mask") or std.mem.eql(u8, n, "filter"))
        {
            return error.UnsupportedSvg;
        }
    }
}

/// A basic shape's outline as path data, or null for an element that is not a shape.
fn shape(arena: std.mem.Allocator, name: []const u8, a: []const Attr) DocumentError!?[]const u8 {
    const eql = std.mem.eql;
    if (eql(u8, name, "path")) return attr(a, "d") orelse "";
    if (eql(u8, name, "rect")) {
        const x = try number(a, "x");
        const y = try number(a, "y");
        const w = try number(a, "width");
        const h = try number(a, "height");
        if (w <= 0 or h <= 0) return "";
        var rx = if (attr(a, "rx")) |v| try length(v) else null;
        var ry = if (attr(a, "ry")) |v| try length(v) else null;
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
        const cx = try number(a, "cx");
        const cy = try number(a, "cy");
        const rx = if (eql(u8, name, "circle")) try number(a, "r") else try number(a, "rx");
        const ry = if (eql(u8, name, "circle")) rx else try number(a, "ry");
        if (rx <= 0 or ry <= 0) return "";
        return try std.fmt.allocPrint(arena, "M{d} {d}a{d} {d} 0 1 0 {d} 0a{d} {d} 0 1 0 {d} 0z", .{ cx - rx, cy, rx, ry, 2 * rx, rx, ry, -2 * rx });
    }
    if (eql(u8, name, "line")) {
        return try std.fmt.allocPrint(arena, "M{d} {d}L{d} {d}", .{ try number(a, "x1"), try number(a, "y1"), try number(a, "x2"), try number(a, "y2") });
    }
    if (eql(u8, name, "polyline") or eql(u8, name, "polygon")) {
        const pts = attr(a, "points") orelse "";
        return try std.fmt.allocPrint(arena, "M{s}{s}", .{ pts, if (eql(u8, name, "polygon")) "z" else "" });
    }
    return null;
}

/// An elliptical arc from `p0` to `p1` (SVG's endpoint form), as cubics.
fn arc(gpa: std.mem.Allocator, out: *Path, p0: [2]f32, p1: [2]f32, rx_in: f32, ry_in: f32, deg: f32, large: bool, sweep: bool) Error!void {
    if (p0[0] == p1[0] and p0[1] == p1[1]) return;
    var rx = @abs(rx_in);
    var ry = @abs(ry_in);
    if (rx == 0 or ry == 0) return out.lineTo(gpa, p1[0], p1[1]);
    const phi = std.math.degreesToRadians(deg);
    const cos = @cos(phi);
    const sin = @sin(phi);
    // SVG 2 appendix B.2.4: the center from the endpoints.
    const dx = (p0[0] - p1[0]) / 2;
    const dy = (p0[1] - p1[1]) / 2;
    const x1 = cos * dx + sin * dy;
    const y1 = -sin * dx + cos * dy;
    const lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry);
    if (lambda > 1) {
        rx *= @sqrt(lambda);
        ry *= @sqrt(lambda);
    }
    const num = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1;
    const den = rx * rx * y1 * y1 + ry * ry * x1 * x1;
    var k = @sqrt(@max(num / den, 0));
    if (large == sweep) k = -k;
    const cx1 = k * rx * y1 / ry;
    const cy1 = -k * ry * x1 / rx;
    const cx = cos * cx1 - sin * cy1 + (p0[0] + p1[0]) / 2;
    const cy = sin * cx1 + cos * cy1 + (p0[1] + p1[1]) / 2;
    const theta = angle(1, 0, (x1 - cx1) / rx, (y1 - cy1) / ry);
    var delta = angle((x1 - cx1) / rx, (y1 - cy1) / ry, (-x1 - cx1) / rx, (-y1 - cy1) / ry);
    if (!sweep and delta > 0) delta -= 2 * std.math.pi;
    if (sweep and delta < 0) delta += 2 * std.math.pi;

    const n: usize = @intFromFloat(@max(1, @ceil(@abs(delta) / (@as(f32, std.math.pi) / 2) - 1e-4)));
    const step = delta / @as(f32, @floatFromInt(n));
    const t = 4.0 / 3.0 * @tan(step / 4);
    var a = theta;
    for (0..n) |_| {
        const b = a + step;
        const e0: [2]f32 = .{ @cos(a), @sin(a) };
        const e1: [2]f32 = .{ @cos(b), @sin(b) };
        const q1: [2]f32 = .{ e0[0] - t * e0[1], e0[1] + t * e0[0] };
        const q2: [2]f32 = .{ e1[0] + t * e1[1], e1[1] - t * e1[0] };
        const c1 = map(q1, rx, ry, cos, sin, cx, cy);
        const c2 = map(q2, rx, ry, cos, sin, cx, cy);
        const end = map(e1, rx, ry, cos, sin, cx, cy);
        try out.cubicTo(gpa, c1[0], c1[1], c2[0], c2[1], end[0], end[1]);
        a = b;
    }
}

fn map(u: [2]f32, rx: f32, ry: f32, cos: f32, sin: f32, cx: f32, cy: f32) [2]f32 {
    const x = u[0] * rx;
    const y = u[1] * ry;
    return .{ cos * x - sin * y + cx, sin * x + cos * y + cy };
}

fn angle(ux: f32, uy: f32, vx: f32, vy: f32) f32 {
    return std.math.atan2(ux * vy - uy * vx, ux * vx + uy * vy);
}

const testing = std.testing;

test "commands, relative forms and number packing" {
    var p: Path = .{};
    defer p.deinit(testing.allocator);
    try parse(testing.allocator, "M3 4h18v16H3zM9 4v16M16 9.5 13.5 12l2.5 2.5M1.5.5.5 1", &p);
    try testing.expectEqualSlices(Path.Verb, &.{ .move, .line, .line, .line, .close, .move, .line, .move, .line, .line, .move, .line }, p.verbs.items);
    try testing.expectEqual([2]f32{ 21, 20 }, p.points.items[2]);
    try testing.expectEqual([2]f32{ 16, 14.5 }, p.points.items[8]);
    try testing.expectEqual([2]f32{ 1.5, 0.5 }, p.points.items[9]);
    try testing.expectEqual([2]f32{ 0.5, 1 }, p.points.items[10]);
}

test "a half-circle arc ends where it should and bulges the right way" {
    var p: Path = .{};
    defer p.deinit(testing.allocator);
    // From (0,0) to (10,0), radius 5, sweeping clockwise on screen: through (5,-5).
    try parse(testing.allocator, "M0 0a5 5 0 0 1 10 0", &p);
    try testing.expectEqual(@as(usize, 3), p.verbs.items.len);
    const end = p.points.items[p.points.items.len - 1];
    try testing.expectApproxEqAbs(@as(f32, 10), end[0], 1e-4);
    try testing.expectApproxEqAbs(@as(f32, 0), end[1], 1e-4);
    // The joint between the two quarter arcs is the top of the circle.
    try testing.expectApproxEqAbs(@as(f32, 5), p.points.items[3][0], 1e-4);
    try testing.expectApproxEqAbs(@as(f32, -5), p.points.items[3][1], 1e-4);
}

test "documents: groups pass paint down, shapes become path data" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parseDocument(arena.allocator(),
        \\<svg xmlns='http://www.w3.org/2000/svg' width='80' height='40'>
        \\<!-- dots --><g fill='#E2D8C7' fill-opacity='0.5'><rect x='4' y='7' width='1' height='1'/>
        \\<circle cx='10' cy='10' r='2'/></g>
        \\<path d='M0 12 Q40 4 80 12' fill='none' stroke='#000' stroke-opacity='0.25' stroke-width='2'/>
        \\</svg>
    );
    try std.testing.expectEqual([2]f32{ 80, 40 }, doc.size);
    try std.testing.expectEqual([4]f32{ 0, 0, 80, 40 }, doc.view);
    try std.testing.expectEqual(@as(usize, 3), doc.parts.len);
    try std.testing.expectEqualStrings("M4 7h1v1h-1z", doc.parts[0].d);
    try std.testing.expect(doc.parts[0].fill.?.eql8(Color.hex("#E2D8C7").withAlpha(0.5)));
    try std.testing.expectEqual(@as(?Color, null), doc.parts[0].stroke);
    try std.testing.expectEqual(@as(?Color, null), doc.parts[2].fill);
    try std.testing.expect(doc.parts[2].stroke.?.eql8(Color.black.withAlpha(0.25)));
    try std.testing.expectEqual(@as(f32, 2), doc.parts[2].style.width);
    // Each part's data parses.
    for (doc.parts) |part| {
        var path: Path = .{};
        try parse(arena.allocator(), part.d, &path);
    }
    try std.testing.expectError(error.UnsupportedSvg, parseDocument(arena.allocator(), "<svg><g transform='scale(2)'/></svg>"));
}

test "documents: text keeps its place, font and fill for whoever has fonts" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const doc = try parseDocument(arena.allocator(),
        \\<svg xmlns='http://www.w3.org/2000/svg' width='66' height='36'>
        \\<text x='2' y='10' font-family='monospace' font-size='9' fill='#fff' fill-opacity='0.5'>3 7  1
        \\ &amp; &#x41;</text><text x='33' y='22' text-anchor='middle' font-weight='bold'/>
        \\</svg>
    );
    try std.testing.expect(doc.hasText());
    try std.testing.expectEqual(@as(usize, 2), doc.parts.len);
    const t = doc.parts[0].text.?;
    try std.testing.expectEqualStrings("3 7 1 & A", t.content);
    try std.testing.expectEqual(@as(f32, 2), t.x);
    try std.testing.expectEqual(@as(f32, 10), t.y);
    try std.testing.expectEqualStrings("monospace", t.family);
    try std.testing.expectEqual(@as(f32, 9), t.size);
    try std.testing.expect(doc.parts[0].fill.?.eql8(Color.white.withAlpha(0.5)));
    const u = doc.parts[1].text.?;
    try std.testing.expectEqual(Document.Text.Anchor.middle, u.anchor);
    try std.testing.expectEqual(@as(u16, 700), u.weight);
    try std.testing.expectEqualStrings("", u.content);
    try std.testing.expectError(error.UnsupportedSvg, parseDocument(arena.allocator(), "<svg><text>a<tspan>b</tspan></text></svg>"));
}
