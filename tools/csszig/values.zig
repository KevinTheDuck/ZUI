//! CSS values parsed into nodes and written out as Zig expressions for ZUI's style values:
//! lengths with `calc()` (including `var(--d)` density and `var(--i)` stagger), colors with
//! `color-mix()`, gradients, SVG data URLs, shadows, easings, times, transforms and font
//! stacks. A value that has no ZUI form fails with `error.Unsupported` and a reason in
//! `Ctx.reason`.

const std = @import("std");
const svg = @import("scene").svg;
const Color = @import("core").Color;
const css = @import("css.zig");

pub const Node = union(enum) {
    /// A number with its unit: "" for a plain number, "%" for a percentage.
    num: struct { v: f32, unit: []const u8 },
    ident: []const u8,
    string: []const u8,
    /// With the '#'.
    hash: []const u8,
    func: struct { name: []const u8, args: []const []const Node },
    /// '/', '+', '-', '*'.
    op: u8,
};

/// Comma-separated groups of space-separated nodes.
pub const Value = []const []const Node;

pub const Error = error{ OutOfMemory, Unsupported };

pub const TokenKind = enum { color, len, ease, font, shadow, paint, density, index };

pub const Token = struct {
    kind: TokenKind,
    /// The Zig name, without `tok.`.
    name: []const u8,
};

pub const Ctx = struct {
    arena: std.mem.Allocator,
    tokens: *const std.StringHashMapUnmanaged(Token),
    /// `@keyframes` names and their Zig names, for `animation`.
    keyframes: ?*const std.StringHashMapUnmanaged([]const u8) = null,
    reason: []const u8 = "",

    pub fn fail(cx: *Ctx, comptime fmt: []const u8, args: anytype) Error {
        cx.reason = try std.fmt.allocPrint(cx.arena, fmt, args);
        return error.Unsupported;
    }

    pub fn print(cx: *Ctx, comptime fmt: []const u8, args: anytype) Error![]const u8 {
        return std.fmt.allocPrint(cx.arena, fmt, args);
    }

    /// The token a `var(--name)` node names, if it is one of `kind`.
    pub fn token(cx: *Ctx, n: Node, kind: TokenKind) ?Token {
        const name = varName(n) orelse return null;
        const t = cx.tokens.get(name) orelse return null;
        return if (t.kind == kind) t else null;
    }
};

/// The custom property a `var()` names, without its fallback.
pub fn varName(n: Node) ?[]const u8 {
    if (n != .func or !std.mem.eql(u8, n.func.name, "var")) return null;
    if (n.func.args.len == 0 or n.func.args[0].len != 1 or n.func.args[0][0] != .ident) return null;
    return n.func.args[0][0].ident;
}

// Parsing.

pub fn parse(arena: std.mem.Allocator, text: []const u8) Error!Value {
    var p: Parser = .{ .arena = arena, .s = text };
    return p.groups(0);
}

const Parser = struct {
    arena: std.mem.Allocator,
    s: []const u8,
    i: usize = 0,

    fn groups(p: *Parser, close: u8) Error!Value {
        var out: std.ArrayList([]const Node) = .empty;
        var cur: std.ArrayList(Node) = .empty;
        while (true) {
            while (p.i < p.s.len and std.ascii.isWhitespace(p.s[p.i])) p.i += 1;
            if (p.i >= p.s.len) {
                if (close != 0) return error.Unsupported;
                break;
            }
            const ch = p.s[p.i];
            if (ch == close) {
                p.i += 1;
                break;
            }
            if (ch == ',') {
                p.i += 1;
                try out.append(p.arena, try cur.toOwnedSlice(p.arena));
                continue;
            }
            try cur.append(p.arena, try p.node());
        }
        if (cur.items.len > 0 or out.items.len > 0) try out.append(p.arena, try cur.toOwnedSlice(p.arena));
        return out.toOwnedSlice(p.arena);
    }

    fn node(p: *Parser) Error!Node {
        const ch = p.s[p.i];
        if (ch == '"' or ch == '\'') {
            var j = p.i + 1;
            var has_escape = false;
            while (j < p.s.len) : (j += 1) {
                const c = p.s[j];
                if (c == '\\') {
                    has_escape = true;
                    j += 1;
                    if (j >= p.s.len) return error.Unsupported;
                    continue;
                }
                if (c == ch) break;
            }
            if (j >= p.s.len or p.s[j] != ch) return error.Unsupported;
            const raw = p.s[p.i + 1 .. j];
            p.i = j + 1;
            if (!has_escape) return .{ .string = raw };
            var unescaped: std.ArrayList(u8) = .empty;
            var k: usize = 0;
            while (k < raw.len) : (k += 1) {
                if (raw[k] == '\\' and k + 1 < raw.len) k += 1;
                try unescaped.append(p.arena, raw[k]);
            }
            return .{ .string = try unescaped.toOwnedSlice(p.arena) };
        }
        if (ch == '#') {
            const start = p.i;
            p.i += 1;
            while (p.i < p.s.len and std.ascii.isAlphanumeric(p.s[p.i])) p.i += 1;
            return .{ .hash = p.s[start..p.i] };
        }
        if (ch == '(') {
            p.i += 1;
            return .{ .func = .{ .name = "", .args = try p.groups(')') } };
        }
        const next = if (p.i + 1 < p.s.len) p.s[p.i + 1] else 0;
        const starts_number = std.ascii.isDigit(ch) or (ch == '.' and std.ascii.isDigit(next)) or
            ((ch == '-' or ch == '+') and (std.ascii.isDigit(next) or next == '.'));
        if (starts_number) return p.number();
        if (ch == '/' or ch == '*' or ch == '+' or (ch == '-' and !isNameStart(next))) {
            p.i += 1;
            return .{ .op = ch };
        }
        if (!isName(ch)) return error.Unsupported;
        const start = p.i;
        while (p.i < p.s.len and isName(p.s[p.i])) p.i += 1;
        const name = p.s[start..p.i];
        if (p.i < p.s.len and p.s[p.i] == '(') {
            p.i += 1;
            return .{ .func = .{ .name = name, .args = try p.groups(')') } };
        }
        return .{ .ident = name };
    }

    fn number(p: *Parser) Error!Node {
        const start = p.i;
        if (p.s[p.i] == '-' or p.s[p.i] == '+') p.i += 1;
        while (p.i < p.s.len and (std.ascii.isDigit(p.s[p.i]) or p.s[p.i] == '.')) p.i += 1;
        const v = std.fmt.parseFloat(f32, p.s[start..p.i]) catch return error.Unsupported;
        const unit_start = p.i;
        if (p.i < p.s.len and p.s[p.i] == '%') {
            p.i += 1;
        } else {
            while (p.i < p.s.len and std.ascii.isAlphabetic(p.s[p.i])) p.i += 1;
        }
        return .{ .num = .{ .v = v, .unit = p.s[unit_start..p.i] } };
    }
};

fn isNameStart(ch: u8) bool {
    return std.ascii.isAlphabetic(ch) or ch == '-' or ch == '_';
}

fn isName(ch: u8) bool {
    return std.ascii.isAlphanumeric(ch) or ch == '-' or ch == '_';
}

fn isIdent(n: Node, name: []const u8) bool {
    return n == .ident and std.ascii.eqlIgnoreCase(n.ident, name);
}

/// Shortest decimal form of a float.
pub fn num(cx: *Ctx, v: f32) Error![]const u8 {
    const r = @round(v * 10000) / 10000;
    return cx.print("{d}", .{r});
}

// Lengths, with `calc()`.

/// A `calc()` value: a sum of length parts, or a plain number.
pub const Lin = struct {
    px: f32 = 0,
    d: f32 = 0,
    em: f32 = 0,
    rem: f32 = 0,
    pct: f32 = 0,
    vw: f32 = 0,
    vh: f32 = 0,
    token: ?[]const u8 = null,
    ms: f32 = 0,
    per_index_ms: f32 = 0,
    /// A unitless number, and whether it is `var(--d)` (which turns px into density px) or
    /// `var(--i)` (which turns ms into a per-index delay).
    number: ?f32 = null,
    density: bool = false,
    index: bool = false,

    fn isLength(a: Lin) bool {
        return a.number == null and !a.density and !a.index;
    }
};

pub fn lin(cx: *Ctx, n: Node) Error!Lin {
    switch (n) {
        .num => |x| {
            const u = x.unit;
            if (u.len == 0) return .{ .number = x.v };
            if (eql(u, "px")) return .{ .px = x.v };
            if (eql(u, "em")) return .{ .em = x.v };
            if (eql(u, "rem")) return .{ .rem = x.v };
            if (eql(u, "%")) return .{ .pct = x.v };
            if (eql(u, "vw")) return .{ .vw = x.v };
            if (eql(u, "vh")) return .{ .vh = x.v };
            if (eql(u, "ms")) return .{ .ms = x.v };
            if (eql(u, "s")) return .{ .ms = x.v * 1000 };
            return cx.fail("unit '{s}'", .{u});
        },
        .func => |f| {
            if (eql(f.name, "calc") or f.name.len == 0) {
                if (f.args.len != 1) return cx.fail("calc() with commas", .{});
                return calcSum(cx, f.args[0]);
            }
            if (eql(f.name, "var")) {
                const name = varName(n) orelse return cx.fail("var() form", .{});
                const t = cx.tokens.get(name) orelse return cx.fail("unknown token {s}", .{name});
                return switch (t.kind) {
                    .len => .{ .token = t.name },
                    .density => .{ .number = 1, .density = true },
                    .index => .{ .number = 1, .index = true },
                    else => cx.fail("{s} is not a length", .{name}),
                };
            }
            return cx.fail("{s}() in a length", .{f.name});
        },
        else => return cx.fail("not a length", .{}),
    }
}

fn calcSum(cx: *Ctx, nodes: []const Node) Error!Lin {
    if (nodes.len == 0) return cx.fail("empty calc()", .{});
    var acc = try calcProduct(cx, nodes, 0);
    var i = acc.next;
    var sum = acc.value;
    while (i < nodes.len) {
        const op = nodes[i];
        if (op != .op or (op.op != '+' and op.op != '-')) return cx.fail("calc() operator", .{});
        acc = try calcProduct(cx, nodes, i + 1);
        sum = try add(cx, sum, acc.value, if (op.op == '-') -1 else 1);
        i = acc.next;
    }
    return sum;
}

fn calcProduct(cx: *Ctx, nodes: []const Node, start: usize) Error!struct { value: Lin, next: usize } {
    if (start >= nodes.len) return cx.fail("calc() ends in an operator", .{});
    var v = try lin(cx, nodes[start]);
    var i = start + 1;
    while (i + 1 < nodes.len and nodes[i] == .op and (nodes[i].op == '*' or nodes[i].op == '/')) {
        const rhs = try lin(cx, nodes[i + 1]);
        v = if (nodes[i].op == '*') try mul(cx, v, rhs) else blk: {
            const k = rhs.number orelse return cx.fail("division by a length", .{});
            if (k == 0) return cx.fail("division by zero", .{});
            if (rhs.density or rhs.index) return cx.fail("division by a token", .{});
            break :blk try mul(cx, v, .{ .number = 1 / k });
        };
        i += 2;
    }
    return .{ .value = v, .next = i };
}

fn add(cx: *Ctx, a: Lin, b: Lin, sign: f32) Error!Lin {
    if (a.number != null or b.number != null) {
        if (a.number != null and b.number != null and !a.density and !b.density and !a.index and !b.index)
            return .{ .number = a.number.? + sign * b.number.? };
        return cx.fail("number added to a length", .{});
    }
    if (a.token != null and b.token != null) return cx.fail("two tokens in one calc()", .{});
    if (b.token != null and sign < 0) return cx.fail("a token subtracted", .{});
    return .{
        .px = a.px + sign * b.px,
        .d = a.d + sign * b.d,
        .em = a.em + sign * b.em,
        .rem = a.rem + sign * b.rem,
        .pct = a.pct + sign * b.pct,
        .vw = a.vw + sign * b.vw,
        .vh = a.vh + sign * b.vh,
        .ms = a.ms + sign * b.ms,
        .per_index_ms = a.per_index_ms + sign * b.per_index_ms,
        .token = a.token orelse b.token,
    };
}

fn mul(cx: *Ctx, a: Lin, b: Lin) Error!Lin {
    const k, const l = if (a.number != null) .{ a, b } else if (b.number != null) .{ b, a } else return cx.fail("length times length", .{});
    if (l.number) |n2| {
        if (k.density or l.density or k.index or l.index) {
            if (k.density and l.number != null and !l.density and !l.index) return .{ .number = n2, .density = true };
            return cx.fail("token product", .{});
        }
        return .{ .number = k.number.? * n2 };
    }
    const f = k.number.?;
    if (l.token != null and (f != 1 or k.density or k.index)) return cx.fail("a token scaled", .{});
    if (k.density) {
        if (l.em != 0 or l.rem != 0 or l.pct != 0 or l.vw != 0 or l.vh != 0 or l.ms != 0) return cx.fail("density on non-px", .{});
        return .{ .d = l.px * f + l.d, .token = l.token };
    }
    if (k.index) {
        if (!(l.px == 0 and l.em == 0 and l.rem == 0 and l.pct == 0 and l.d == 0 and l.token == null)) return cx.fail("index on a length", .{});
        return .{ .per_index_ms = l.ms * f };
    }
    return .{ .px = l.px * f, .d = l.d * f, .em = l.em * f, .rem = l.rem * f, .pct = l.pct * f, .vw = l.vw * f, .vh = l.vh * f, .ms = l.ms * f, .per_index_ms = l.per_index_ms * f, .token = l.token };
}

fn eql(a: []const u8, b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// A `Len` expression; `auto` when allowed.
pub fn len(cx: *Ctx, n: Node) Error![]const u8 {
    if (isIdent(n, "auto")) return ".auto";
    const v = try lin(cx, n);
    if (v.number) |x| {
        if (x == 0 and !v.density and !v.index) return ".zero";
        return cx.fail("unitless length", .{});
    }
    if (v.ms != 0 or v.per_index_ms != 0) return cx.fail("time as a length", .{});
    return lenOf(cx, v);
}

pub fn lenOf(cx: *Ctx, v: Lin) Error![]const u8 {
    var parts: std.ArrayList([]const u8) = .empty;
    inline for (.{ "px", "d", "em", "rem", "pct", "vw", "vh" }) |f| {
        const x = @field(v, f);
        if (x != 0) try parts.append(cx.arena, try cx.print("." ++ f ++ " = {s}", .{try num(cx, x)}));
    }
    if (v.token) |t| try parts.append(cx.arena, try cx.print(".token = tok.{s}", .{t}));
    if (parts.items.len == 0) return ".zero";
    if (parts.items.len == 1) {
        const p = parts.items[0];
        const eq = std.mem.indexOf(u8, p, " = ").?;
        if (v.token != null) return cx.print(".token(tok.{s})", .{v.token.?});
        return cx.print("{s}({s})", .{ p[0..eq], p[eq + 3 ..] });
    }
    return cx.print(".{{ .calc = .{{ {s} }} }}", .{try std.mem.join(cx.arena, ", ", parts.items)});
}

/// A length in plain px (shadow offsets, border widths).
pub fn px(cx: *Ctx, n: Node) Error!f32 {
    const v = try lin(cx, n);
    if (v.number) |x| if (x == 0 and !v.density) return 0;
    if (v.number != null or v.token != null or v.d != 0 or v.em != 0 or v.rem != 0 or v.pct != 0 or v.vw != 0 or v.vh != 0 or v.ms != 0)
        return cx.fail("only px here", .{});
    return v.px;
}

pub fn ms(cx: *Ctx, n: Node) Error!f32 {
    const v = try lin(cx, n);
    if (v.number) |x| if (x == 0) return 0;
    if (!(v.isLength() and v.px == 0 and v.d == 0 and v.em == 0 and v.rem == 0 and v.pct == 0 and v.token == null and v.per_index_ms == 0)) return cx.fail("not a time", .{});
    return v.ms;
}

// Colors.

const named = [_]struct { []const u8, []const u8 }{
    .{ "white", "#ffffff" }, .{ "black", "#000000" }, .{ "red", "#ff0000" },
};

/// A concrete `Color` expression, as theme tokens hold.
pub fn color(cx: *Ctx, n: Node) Error![]const u8 {
    switch (n) {
        .hash => |h| {
            _ = parseHex(h) orelse return cx.fail("hex color {s}", .{h});
            return cx.print(".hex(\"{s}\")", .{h});
        },
        .ident => |id| {
            if (std.ascii.eqlIgnoreCase(id, "transparent")) return ".transparent";
            for (named) |c| if (std.ascii.eqlIgnoreCase(id, c[0])) return cx.print(".hex(\"{s}\")", .{c[1]});
            return cx.fail("color '{s}'", .{id});
        },
        .func => |f| {
            if (eql(f.name, "rgb") or eql(f.name, "rgba")) return rgb(cx, f.args);
            return cx.fail("{s}() as a color", .{f.name});
        },
        else => return cx.fail("not a color", .{}),
    }
}

fn parseHex(h: []const u8) ?void {
    if (h.len != 4 and h.len != 5 and h.len != 7 and h.len != 9) return null;
    for (h[1..]) |c| if (!std.ascii.isHex(c)) return null;
}

fn rgb(cx: *Ctx, args: Value) Error![]const u8 {
    var parts: [4]f32 = .{ 0, 0, 0, 1 };
    var n: usize = 0;
    for (args) |g| for (g) |x| {
        if (x == .op and x.op == '/') continue;
        if (n == 4 or x != .num) return cx.fail("rgb() arguments", .{});
        const pct = eql(x.num.unit, "%");
        if (x.num.unit.len != 0 and !pct) return cx.fail("rgb() unit", .{});
        parts[n] = if (n == 3) (if (pct) x.num.v / 100 else x.num.v) else (if (pct) x.num.v * 2.55 else x.num.v);
        n += 1;
    };
    if (n < 3) return cx.fail("rgb() arguments", .{});
    const r: u8 = @intFromFloat(std.math.clamp(@round(parts[0]), 0, 255));
    const g: u8 = @intFromFloat(std.math.clamp(@round(parts[1]), 0, 255));
    const b: u8 = @intFromFloat(std.math.clamp(@round(parts[2]), 0, 255));
    return cx.print(".rgba8({d}, {d}, {d}, {s})", .{ r, g, b, try num(cx, parts[3]) });
}

/// A `ColorRef` expression, as styles hold: tokens, `currentColor` and `color-mix()` too.
pub fn colorRef(cx: *Ctx, n: Node) Error![]const u8 {
    if (isIdent(n, "currentColor")) return ".current";
    if (isIdent(n, "transparent")) return ".transparent";
    if (cx.token(n, .color)) |t| return cx.print(".{{ .token = tok.{s} }}", .{t.name});
    if (varName(n)) |name| return cx.fail("{s} is not a color token", .{name});
    if (n == .func and eql(n.func.name, "color-mix")) return mix(cx, n.func.args);
    return cx.print(".of({s})", .{try color(cx, n)});
}

fn mix(cx: *Ctx, args: Value) Error![]const u8 {
    if (args.len != 3 or args[0].len != 2 or !isIdent(args[0][0], "in") or !isIdent(args[0][1], "srgb"))
        return cx.fail("color-mix() other than in srgb", .{});
    var refs: [2][]const u8 = undefined;
    var pcts: [2]?f32 = .{ null, null };
    for (args[1..], 0..) |g, i| {
        if (g.len == 0 or g.len > 2) return cx.fail("color-mix() argument", .{});
        refs[i] = try colorRef(cx, g[0]);
        if (g.len == 2) {
            if (g[1] != .num or !eql(g[1].num.unit, "%")) return cx.fail("color-mix() percentage", .{});
            pcts[i] = g[1].num.v;
        }
    }
    const a_pct = pcts[0] orelse if (pcts[1]) |b| 100 - b else 50;
    if (pcts[1]) |b| return cx.print(".{{ .mix = &.{{ .a = {s}, .a_pct = {s}, .b = {s}, .b_pct = {s} }} }}", .{ refs[0], try num(cx, a_pct), refs[1], try num(cx, b) });
    return cx.print(".mixed({s}, {s}, {s})", .{ refs[0], try num(cx, a_pct), refs[1] });
}

// Paints, shadows, easings, transforms, fonts.

fn isColorish(cx: *Ctx, n: Node) bool {
    return switch (n) {
        .hash => true,
        .ident => |id| std.ascii.eqlIgnoreCase(id, "transparent") or std.ascii.eqlIgnoreCase(id, "currentColor") or for (named) |c| {
            if (std.ascii.eqlIgnoreCase(id, c[0])) break true;
        } else false,
        .func => |f| eql(f.name, "rgb") or eql(f.name, "rgba") or eql(f.name, "color-mix") or cx.token(n, .color) != null,
        else => false,
    };
}

/// A `Paint` expression for one background layer.
pub fn paint(cx: *Ctx, layer: []const Node) Error![]const u8 {
    if (layer.len != 1) return cx.fail("background with position or size", .{});
    const n = layer[0];
    if (cx.token(n, .paint)) |t| return cx.print(".{{ .token = tok.{s} }}", .{t.name});
    if (n == .func) {
        const name = n.func.name;
        const repeating = std.mem.startsWith(u8, name, "repeating-");
        const base = if (repeating) name["repeating-".len..] else name;
        if (eql(base, "linear-gradient")) return linear(cx, n.func.args, repeating);
        if (eql(base, "radial-gradient")) return radial(cx, n.func.args, repeating);
        if (eql(name, "url")) return url(cx, n.func.args);
    }
    if (isColorish(cx, n)) return cx.print(".color({s})", .{try colorRef(cx, n)});
    return cx.fail("background layer", .{});
}

/// An SVG data URL, parsed here into the document ZUI draws.
fn url(cx: *Ctx, args: Value) Error![]const u8 {
    if (args.len != 1 or args[0].len != 1 or args[0][0] != .string) return cx.fail("url() without a quoted URL", .{});
    const u = args[0][0].string;
    const prefix = "data:image/svg+xml";
    if (!std.mem.startsWith(u8, u, prefix)) return cx.fail("url() image other than an SVG data URL", .{});
    const comma = std.mem.indexOfScalar(u8, u, ',') orelse return cx.fail("data URL without data", .{});
    const meta = u[prefix.len..comma];
    const data = u[comma + 1 ..];
    const text = if (std.mem.indexOf(u8, meta, ";base64") != null) blk: {
        const d = std.base64.standard.Decoder;
        const out = try cx.arena.alloc(u8, d.calcSizeForSlice(data) catch return cx.fail("data URL base64", .{}));
        d.decode(out, data) catch return cx.fail("data URL base64", .{});
        break :blk out;
    } else try percentDecode(cx.arena, data);
    const doc = svg.parseDocument(cx.arena, text) catch |err| return switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        error.InvalidSvg => cx.fail("SVG data URL that does not parse", .{}),
    };
    var parts: std.ArrayList([]const u8) = .empty;
    for (doc.parts) |part| {
        var fields: std.ArrayList([]const u8) = .empty;
        try fields.append(cx.arena, try cx.print(".d = \"{f}\"", .{std.zig.fmtString(part.d)}));
        if (part.fill) |c| try fields.append(cx.arena, try cx.print(".fill = {s}", .{try color8(cx, c)}));
        if (part.rule == .evenodd) try fields.append(cx.arena, ".rule = .evenodd");
        if (part.stroke) |c| {
            try fields.append(cx.arena, try cx.print(".stroke = {s}", .{try color8(cx, c)}));
            const st = part.style;
            var dash: std.ArrayList(u8) = .empty;
            if (st.dash.len > 0) {
                try dash.appendSlice(cx.arena, ", .dash = &.{ ");
                for (st.dash, 0..) |x, i| try dash.print(cx.arena, "{s}{d}", .{ if (i > 0) ", " else "", x });
                try dash.print(cx.arena, " }}, .dash_offset = {d}", .{st.dash_offset});
            }
            try fields.append(cx.arena, try cx.print(".style = .{{ .width = {d}, .cap = .{t}, .join = .{t}, .miter_limit = {d}{s} }}", .{ st.width, st.cap, st.join, st.miter_limit, dash.items }));
        }
        if (part.text) |t| {
            const m = t.transform;
            try fields.append(cx.arena, try cx.print(
                ".text = .{{ .x = {?d}, .y = {?d}, .dx = {d}, .dy = {d}, .content = \"{f}\", .family = \"{f}\", .size = {d}, .weight = {d}, .italic = {}, .anchor = .{t}, .baseline = .{t}, .transform = .{{ .a = {d}, .b = {d}, .c = {d}, .d = {d}, .tx = {d}, .ty = {d} }}, .first = {} }}",
                .{ t.x, t.y, t.dx, t.dy, std.zig.fmtString(t.content), std.zig.fmtString(t.family), t.size, t.weight, t.italic, t.anchor, t.baseline, m.a, m.b, m.c, m.d, m.tx, m.ty, t.first },
            ));
        }
        try parts.append(cx.arena, try cx.print(".{{ {s} }}", .{try std.mem.join(cx.arena, ", ", fields.items)}));
    }
    return cx.print(".{{ .svg = &zui.Svg{{ .size = .{{ {d}, {d} }}, .view = .{{ {d}, {d}, {d}, {d} }}, .parts = &.{{ {s} }} }} }}", .{
        doc.size[0],                                   doc.size[1], doc.view[0], doc.view[1], doc.view[2], doc.view[3],
        try std.mem.join(cx.arena, ", ", parts.items),
    });
}

fn color8(cx: *Ctx, c: Color) Error![]const u8 {
    const b = struct {
        fn f(v: f32) u8 {
            return @intFromFloat(@round(std.math.clamp(v, 0, 1) * 255));
        }
    }.f;
    return cx.print("zui.Color.rgba8({d}, {d}, {d}, {d})", .{ b(c.r), b(c.g), b(c.b), c.a });
}

fn percentDecode(arena: std.mem.Allocator, s: []const u8) error{OutOfMemory}![]const u8 {
    const out = try arena.alloc(u8, s.len);
    var n: usize = 0;
    var i: usize = 0;
    while (i < s.len) : (i += 1) {
        if (s[i] == '%' and i + 2 < s.len) {
            if (std.fmt.parseInt(u8, s[i + 1 .. i + 3], 16)) |v| {
                out[n] = v;
                n += 1;
                i += 2;
                continue;
            } else |_| {}
        }
        out[n] = s[i];
        n += 1;
    }
    return out[0..n];
}

fn stops(cx: *Ctx, groups: []const []const Node) Error![]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (groups) |g| {
        if (g.len == 0 or g.len > 3) return cx.fail("gradient stop", .{});
        const c = try colorRef(cx, g[0]);
        if (g.len == 1) {
            try out.append(cx.arena, try cx.print(".{{ .color = {s} }}", .{c}));
        } else for (g[1..]) |at| {
            try out.append(cx.arena, try cx.print(".{{ .color = {s}, .at = {s} }}", .{ c, try len(cx, at) }));
        }
    }
    return cx.print("&.{{ {s} }}", .{try std.mem.join(cx.arena, ", ", out.items)});
}

fn linear(cx: *Ctx, args: Value, repeating: bool) Error![]const u8 {
    if (args.len < 2) return cx.fail("gradient stops", .{});
    var deg: f32 = 180;
    var first: usize = 0;
    const head = args[0];
    if (head.len == 1 and head[0] == .num) {
        const u = head[0].num.unit;
        deg = if (eql(u, "deg")) head[0].num.v else if (eql(u, "turn")) head[0].num.v * 360 else return cx.fail("gradient angle unit", .{});
        first = 1;
    } else if (head.len >= 2 and isIdent(head[0], "to")) {
        deg = try sideAngle(cx, head[1..]);
        first = 1;
    }
    return cx.print(".{{ .linear = .{{ .deg = {s}, .stops = {s}{s} }} }}", .{ try num(cx, deg), try stops(cx, args[first..]), if (repeating) ", .repeating = true" else "" });
}

fn sideAngle(cx: *Ctx, sides: []const Node) Error!f32 {
    var x: f32 = 0;
    var y: f32 = 0;
    for (sides) |s| {
        if (isIdent(s, "top")) y = -1 else if (isIdent(s, "bottom")) y = 1 else if (isIdent(s, "left")) x = -1 else if (isIdent(s, "right")) x = 1 else return cx.fail("gradient side", .{});
    }
    if (x != 0 and y != 0) return cx.fail("gradient corner", .{});
    return if (y < 0) 0 else if (x > 0) 90 else if (y > 0) 180 else 270;
}

fn radial(cx: *Ctx, args: Value, repeating: bool) Error![]const u8 {
    if (args.len < 2) return cx.fail("gradient stops", .{});
    var first: usize = 0;
    var circle = false;
    var size: ?[2][]const u8 = null;
    var at: ?[2][]const u8 = null;
    const head = args[0];
    if (head.len > 0 and !isColorish(cx, head[0])) {
        first = 1;
        var i: usize = 0;
        var lens: std.ArrayList([]const u8) = .empty;
        while (i < head.len) : (i += 1) {
            const n = head[i];
            if (isIdent(n, "circle")) {
                circle = true;
            } else if (isIdent(n, "ellipse") or isIdent(n, "farthest-corner")) {} else if (isIdent(n, "at")) {
                if (head.len - i - 1 != 2) return cx.fail("gradient position", .{});
                at = .{ try position(cx, head[i + 1]), try position(cx, head[i + 2]) };
                break;
            } else if (n == .num or n == .func) {
                try lens.append(cx.arena, try len(cx, n));
            } else return cx.fail("gradient shape", .{});
        }
        if (lens.items.len == 1) size = .{ lens.items[0], lens.items[0] };
        if (lens.items.len == 2) size = .{ lens.items[0], lens.items[1] };
        if (lens.items.len > 2) return cx.fail("gradient size", .{});
    }
    var out: std.ArrayList(u8) = .empty;
    try out.print(cx.arena, ".{{ .radial = .{{ ", .{});
    if (circle) try out.print(cx.arena, ".circle = true, ", .{});
    if (size) |s| try out.print(cx.arena, ".size = .{{ {s}, {s} }}, ", .{ s[0], s[1] });
    if (at) |a| try out.print(cx.arena, ".at = .{{ {s}, {s} }}, ", .{ a[0], a[1] });
    try out.print(cx.arena, ".stops = {s}{s} }} }}", .{ try stops(cx, args[first..]), if (repeating) ", .repeating = true" else "" });
    return out.items;
}

pub fn position(cx: *Ctx, n: Node) Error![]const u8 {
    if (isIdent(n, "center")) return ".pct(50)";
    if (isIdent(n, "left") or isIdent(n, "top")) return ".pct(0)";
    if (isIdent(n, "right") or isIdent(n, "bottom")) return ".pct(100)";
    return len(cx, n);
}

/// A `[]const Shadow` expression.
pub fn shadows(cx: *Ctx, v: Value) Error![]const u8 {
    if (v.len == 1 and v[0].len == 1 and isIdent(v[0][0], "none")) return "&.{}";
    var out: std.ArrayList([]const u8) = .empty;
    for (v) |g| {
        var nums: [4]f32 = @splat(0);
        var count: usize = 0;
        var c: ?[]const u8 = null;
        var inset = false;
        for (g) |n| {
            if (isIdent(n, "inset")) {
                inset = true;
            } else if (n == .num) {
                if (count == 4) return cx.fail("shadow lengths", .{});
                nums[count] = try px(cx, n);
                count += 1;
            } else {
                c = try colorRef(cx, n);
            }
        }
        if (count < 2) return cx.fail("shadow offsets", .{});
        var s: std.ArrayList(u8) = .empty;
        try s.print(cx.arena, ".{{ ", .{});
        inline for (.{ "x", "y", "blur", "spread" }, 0..) |f, i| {
            if (nums[i] != 0) try s.print(cx.arena, "." ++ f ++ " = {s}, ", .{try num(cx, nums[i])});
        }
        try s.print(cx.arena, ".color = {s}", .{c orelse ".current"});
        if (inset) try s.print(cx.arena, ", .inset = true", .{});
        try s.print(cx.arena, " }}", .{});
        try out.append(cx.arena, s.items);
    }
    return cx.print("&.{{ {s} }}", .{try std.mem.join(cx.arena, ", ", out.items)});
}

/// An `Easing` expression.
pub fn easing(cx: *Ctx, n: Node) Error![]const u8 {
    if (n == .ident) {
        const map = [_]struct { []const u8, []const u8 }{
            .{ "linear", ".linear" },     .{ "ease", ".ease" },               .{ "ease-in", ".ease_in" },
            .{ "ease-out", ".ease_out" }, .{ "ease-in-out", ".ease_in_out" },
        };
        for (map) |m| if (eql(n.ident, m[0])) return m[1];
    }
    if (n == .func and eql(n.func.name, "cubic-bezier")) {
        var v: [4]f32 = undefined;
        if (n.func.args.len != 4) return cx.fail("cubic-bezier() arguments", .{});
        for (n.func.args, &v) |g, *x| {
            if (g.len != 1 or g[0] != .num or g[0].num.unit.len != 0) return cx.fail("cubic-bezier() arguments", .{});
            x.* = g[0].num.v;
        }
        return cx.print(".cubic({s}, {s}, {s}, {s})", .{ try num(cx, v[0]), try num(cx, v[1]), try num(cx, v[2]), try num(cx, v[3]) });
    }
    return cx.fail("easing", .{});
}

pub fn isEasing(n: Node) bool {
    return (n == .func and (eql(n.func.name, "cubic-bezier") or eql(n.func.name, "steps"))) or
        (n == .ident and (eql(n.ident, "linear") or std.mem.startsWith(u8, n.ident, "ease")));
}

/// An `EaseRef` expression.
pub fn easeRef(cx: *Ctx, n: Node) Error![]const u8 {
    if (cx.token(n, .ease)) |t| return cx.print(".{{ .token = tok.{s} }}", .{t.name});
    return cx.print(".{{ .easing = {s} }}", .{try easing(cx, n)});
}

/// A `Transform` expression: translate, scale and rotate functions, in any order, applied
/// as ZUI does (translate, scale, rotate).
/// `clip-path`: none, or inset(), circle(), ellipse() or polygon() in the border box.
pub fn clipPath(cx: *Ctx, v: Value) Error![]const u8 {
    if (v.len != 1 or v[0].len != 1) return cx.fail("clip-path", .{});
    const n = v[0][0];
    if (isIdent(n, "none")) return ".none";
    if (n != .func) return cx.fail("clip-path", .{});
    const f = n.func;
    if (eql(f.name, "polygon")) {
        var pts: std.ArrayList([]const u8) = .empty;
        for (f.args) |g| {
            var nodes = g;
            if (nodes.len > 0 and (isIdent(nodes[0], "nonzero") or isIdent(nodes[0], "evenodd"))) nodes = nodes[1..];
            if (nodes.len == 0 and pts.items.len == 0) continue;
            if (nodes.len != 2) return cx.fail("polygon point", .{});
            try pts.append(cx.arena, try cx.print(".{{ {s}, {s} }}", .{ try len(cx, nodes[0]), try len(cx, nodes[1]) }));
        }
        return cx.print(".{{ .polygon = &.{{ {s} }} }}", .{try std.mem.join(cx.arena, ", ", pts.items)});
    }
    if (f.args.len != 1) return cx.fail("{s}()", .{f.name});
    const a = f.args[0];
    // The part before `at` or `round`, and what follows it.
    var split = a.len;
    for (a, 0..) |x, i| if (isIdent(x, "at") or isIdent(x, "round")) {
        split = i;
        break;
    };
    const head = a[0..split];
    const tail = if (split < a.len) a[split + 1 ..] else a[0..0];
    if (eql(f.name, "inset")) {
        if (head.len == 0 or head.len > 4) return cx.fail("inset()", .{});
        const idx: [4]usize = switch (head.len) {
            1 => .{ 0, 0, 0, 0 },
            2 => .{ 0, 1, 0, 1 },
            3 => .{ 0, 1, 2, 1 },
            else => .{ 0, 1, 2, 3 },
        };
        var e: [4][]const u8 = undefined;
        for (idx, &e) |k, *o| o.* = try len(cx, head[k]);
        var radius: []const u8 = ".{}";
        if (tail.len > 0) {
            if (tail.len != 1) return cx.fail("inset() corners", .{});
            radius = try cx.print(".all({s})", .{try len(cx, tail[0])});
        }
        return cx.print(".{{ .inset = .{{ .edges = .sides({s}, {s}, {s}, {s}), .radius = {s} }} }}", .{ e[0], e[1], e[2], e[3], radius });
    }
    var at: []const u8 = ".{ .pct(50), .pct(50) }";
    if (tail.len > 0) {
        if (tail.len != 2) return cx.fail("{s}() position", .{f.name});
        at = try cx.print(".{{ {s}, {s} }}", .{ try position(cx, tail[0]), try position(cx, tail[1]) });
    }
    if (eql(f.name, "circle")) {
        if (head.len > 1) return cx.fail("circle()", .{});
        const r = if (head.len == 0 or isIdent(head[0], "closest-side")) "null" else try len(cx, head[0]);
        return cx.print(".{{ .circle = .{{ .r = {s}, .at = {s} }} }}", .{ r, at });
    }
    if (eql(f.name, "ellipse")) {
        if (head.len != 0 and head.len != 2) return cx.fail("ellipse()", .{});
        var r: [2][]const u8 = .{ "null", "null" };
        for (head, &r) |x, *o| if (!isIdent(x, "closest-side")) {
            o.* = try len(cx, x);
        };
        return cx.print(".{{ .ellipse = .{{ .r = .{{ {s}, {s} }}, .at = {s} }} }}", .{ r[0], r[1], at });
    }
    return cx.fail("{s}()", .{f.name});
}

pub fn transform(cx: *Ctx, nodes: []const Node) Error![]const u8 {
    if (nodes.len == 1 and isIdent(nodes[0], "none")) return ".identity";
    var x: []const u8 = ".zero";
    var y: []const u8 = ".zero";
    var sx: f32 = 1;
    var sy: f32 = 1;
    var deg: f32 = 0;
    var order: u8 = 0;
    for (nodes) |n| {
        if (n != .func) return cx.fail("transform", .{});
        const f = n.func;
        const a = f.args;
        if (a.len == 0 or a[0].len == 0) return cx.fail("{s}() without a value", .{f.name});
        if (a.len > 1 and a[1].len == 0) return cx.fail("{s}() with an empty value", .{f.name});
        if (eql(f.name, "translate") or eql(f.name, "translateX") or eql(f.name, "translateY") or eql(f.name, "translate3d")) {
            if (order > 0) return cx.fail("translate after scale or rotate", .{});
            if (eql(f.name, "translateY")) {
                y = try len(cx, a[0][0]);
            } else {
                x = try len(cx, a[0][0]);
                if (a.len > 1) y = try len(cx, a[1][0]);
            }
            // translate3d's z moves nothing in a flat scene.
        } else if (eql(f.name, "translateZ")) {
            // A compositing hint.
        } else if (eql(f.name, "scale") or eql(f.name, "scaleX") or eql(f.name, "scaleY")) {
            if (order > 1) return cx.fail("scale after rotate", .{});
            order = 1;
            const k = try plain(cx, a[0][0]);
            if (eql(f.name, "scaleY")) sy = k else {
                sx = k;
                sy = if (eql(f.name, "scaleX")) sy else if (a.len > 1) try plain(cx, a[1][0]) else k;
            }
        } else if (eql(f.name, "rotate")) {
            order = 2;
            const r = a[0][0];
            if (r != .num) return cx.fail("rotate angle", .{});
            deg = if (eql(r.num.unit, "deg")) r.num.v else if (eql(r.num.unit, "turn")) r.num.v * 360 else return cx.fail("rotate unit", .{});
        } else return cx.fail("{s}()", .{f.name});
    }
    return cx.print(".{{ .x = {s}, .y = {s}, .sx = {s}, .sy = {s}, .deg = {s} }}", .{ x, y, try num(cx, sx), try num(cx, sy), try num(cx, deg) });
}

pub fn plain(cx: *Ctx, n: Node) Error!f32 {
    if (n != .num or n.num.unit.len != 0) return cx.fail("expected a number", .{});
    return n.num.v;
}

/// A `[]const []const u8` font stack.
pub fn fontStack(cx: *Ctx, v: Value) Error![]const u8 {
    var out: std.ArrayList([]const u8) = .empty;
    for (v) |g| {
        if (g.len == 0) return cx.fail("font family", .{});
        var name: std.ArrayList(u8) = .empty;
        for (g, 0..) |n, i| {
            if (i > 0) try name.append(cx.arena, ' ');
            switch (n) {
                .string, .ident => |s| try name.appendSlice(cx.arena, s),
                else => return cx.fail("font family", .{}),
            }
        }
        try out.append(cx.arena, try cx.print("\"{f}\"", .{std.zig.fmtString(name.items)}));
    }
    return cx.print("&.{{ {s} }}", .{try std.mem.join(cx.arena, ", ", out.items)});
}

const testing = std.testing;

fn expectLen(want: []const u8, text: []const u8, tokens: *const std.StringHashMapUnmanaged(Token)) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var cx: Ctx = .{ .arena = arena.allocator(), .tokens = tokens };
    const v = try parse(arena.allocator(), text);
    try testing.expectEqualStrings(want, try len(&cx, v[0][0]));
}

test "lengths and calc()" {
    var tokens: std.StringHashMapUnmanaged(Token) = .empty;
    defer tokens.deinit(testing.allocator);
    try tokens.put(testing.allocator, "--d", .{ .kind = .density, .name = "d" });
    try tokens.put(testing.allocator, "--r-md", .{ .kind = .len, .name = "r_md" });
    try expectLen(".px(12)", "12px", &tokens);
    try expectLen(".em(-0.02)", "-0.02em", &tokens);
    try expectLen(".rem(1.5)", "1.5rem", &tokens);
    try expectLen(".{ .calc = .{ .px = 4, .rem = 1 } }", "calc(1rem + 4px)", &tokens);
    try expectLen(".zero", "0", &tokens);
    try expectLen(".d(36)", "calc(36px * var(--d))", &tokens);
    try expectLen(".token(tok.r_md)", "var(--r-md)", &tokens);
    try expectLen(".{ .calc = .{ .px = -24, .pct = 100 } }", "calc(100% - 24px)", &tokens);
    try expectLen(".{ .calc = .{ .px = 2, .token = tok.r_md } }", "calc(var(--r-md) + 2px)", &tokens);
    try expectLen(".{ .calc = .{ .px = 4, .d = 10 } }", "calc((10px * var(--d)) + 4px)", &tokens);
}

test "colors, paints and shadows" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var tokens: std.StringHashMapUnmanaged(Token) = .empty;
    try tokens.put(a, "--accent", .{ .kind = .color, .name = "accent" });
    try tokens.put(a, "--sheen", .{ .kind = .paint, .name = "sheen" });
    var cx: Ctx = .{ .arena = a, .tokens = &tokens };
    try testing.expectEqualStrings(".rgba8(255, 255, 255, 0.035)", try color(&cx, (try parse(a, "rgba(255, 255, 255, 0.035)"))[0][0]));
    try testing.expectEqualStrings(".mixed(.{ .token = tok.accent }, 22, .transparent)", try colorRef(&cx, (try parse(a, "color-mix(in srgb, var(--accent) 22%, transparent)"))[0][0]));
    try testing.expectEqualStrings(
        ".{ .linear = .{ .deg = 180, .stops = &.{ .{ .color = .of(.rgba8(255, 255, 255, 0.035)) }, .{ .color = .transparent, .at = .pct(42) } } } }",
        try paint(&cx, (try parse(a, "linear-gradient(180deg, rgba(255, 255, 255, 0.035), transparent 42%)"))[0]),
    );
    try testing.expectEqualStrings(
        ".{ .radial = .{ .circle = true, .stops = &.{ .{ .color = .of(.hex(\"#6db5ff\")), .at = .zero }, .{ .color = .transparent, .at = .pct(70) } } } }",
        try paint(&cx, (try parse(a, "radial-gradient(circle, #6db5ff 0%, transparent 70%)"))[0]),
    );
    try testing.expectEqualStrings(".{ .token = tok.sheen }", try paint(&cx, (try parse(a, "var(--sheen)"))[0]));
    try testing.expectEqualStrings(
        "&.{ .{ .y = 1, .color = .of(.rgba8(255, 255, 255, 0.04)), .inset = true }, .{ .y = 14, .blur = 34, .color = .of(.rgba8(0, 0, 0, 0.42)) } }",
        try shadows(&cx, try parse(a, "inset 0 1px 0 rgba(255, 255, 255, 0.04), 0 14px 34px rgba(0, 0, 0, 0.42)")),
    );
    try testing.expectEqualStrings("&.{ \"Outfit\", \"system-ui\", \"Segoe UI\" }", try fontStack(&cx, try parse(a, "'Outfit', system-ui, 'Segoe UI'")));
    try testing.expectError(error.Unsupported, paint(&cx, (try parse(a, "url(x)"))[0]));
    try testing.expectEqualStrings(
        \\.{ .svg = &zui.Svg{ .size = .{ 8, 4 }, .view = .{ 0, 0, 8, 4 }, .parts = &.{ .{ .d = "M1 2h1v1h-1z", .fill = zui.Color.rgba8(255, 0, 0, 0.5) }, .{ .d = "M0 2 Q4 0 8 2", .stroke = zui.Color.rgba8(0, 0, 0, 1), .style = .{ .width = 1, .cap = .butt, .join = .miter, .miter_limit = 4 } } } } }
    , try paint(&cx, (try parse(a, "url(\"data:image/svg+xml,%3Csvg xmlns='http://www.w3.org/2000/svg' width='8' height='4'%3E%3Crect x='1' y='2' width='1' height='1' fill='%23f00' fill-opacity='.5'/%3E%3Cpath d='M0 2 Q4 0 8 2' fill='none' stroke='%23000'/%3E%3C/svg%3E\")"))[0]));
    const quoted = try parse(a, "'O\\'Brien', \"A\\\"B\"");
    try testing.expectEqualStrings("O'Brien", quoted[0][0].string);
    try testing.expectEqualStrings("A\"B", quoted[1][0].string);
}
