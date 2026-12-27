//! Turns stylesheets into a Zig file of ZUI styles:
//!
//! - every custom property becomes a typed token (`tok`), its kind read from its value;
//! - the root class's custom properties (`.app { --bg: … }`) are the base theme, and each root
//!   attribute rule (`.app[data-theme='light']`) an overlay, which `compose` applies in cascade
//!   order for the attributes given, then computes tokens defined from others (`max()`, `calc()`);
//! - each class, or compound of classes, becomes a `Style` in `cls`, its `:hover`,
//!   `:focus-visible`, `:focus-within`, `:active` and `:disabled` rules folded in as variants;
//! - each `@keyframes` becomes a `Keyframe` array in `kf`, which `animation` points into;
//! - everything else lands in the report, with where and why.

const std = @import("std");
const css = @import("css.zig");
const values = @import("values.zig");
const Node = values.Node;
const Value = values.Value;
const Ctx = values.Ctx;
const TokenKind = values.TokenKind;

const Gen = @This();

arena: std.mem.Allocator,
root: []const u8,
tokens: std.StringHashMapUnmanaged(values.Token) = .empty,
/// Token css names per kind, in index order.
order: std.EnumArray(TokenKind, std.ArrayList([]const u8)) = .initFill(.empty),
base: std.StringHashMapUnmanaged([]const u8) = .empty,
derived: std.ArrayList(Derived) = .empty,
variants: std.ArrayList(Variant) = .empty,
classes: std.StringArrayHashMapUnmanaged(Class) = .empty,
/// Rules for a class under root attributes (`.app[data-grid='on'] .bg-grid`), by class.
rooted: std.StringArrayHashMapUnmanaged(std.ArrayList(Rooted)) = .empty,
report: std.ArrayList(Entry) = .empty,
/// The Zig identifier given to each CSS name, by what it names (see `nameIn`).
ids: std.EnumArray(Space, std.StringArrayHashMapUnmanaged([]const u8)) = .initFill(.empty),
files: std.ArrayList([]const u8) = .empty,
/// `@keyframes` names and their Zig names, known before any rule is translated.
keyframe_names: std.StringHashMapUnmanaged([]const u8) = .empty,
/// Frames per `@keyframes`, by name; a later block of the same name replaces one before.
keyframes: std.StringArrayHashMapUnmanaged([]const Frame) = .empty,
translated: u32 = 0,
next_rooted: u32 = 0,

pub const Entry = struct {
    file: []const u8,
    line: u32,
    what: []const u8,
    reason: []const u8,
};

const Derived = struct { name: []const u8, value: Value };

const Frame = struct { at: f32, ease: ?[]const u8 = null, fields: Fields };

const Attr = struct { name: []const u8, value: []const u8 };

const Variant = struct {
    name: []const u8,
    attrs: []const Attr,
    order: u32,
    /// Css token name and Zig value.
    sets: std.ArrayList(struct { []const u8, []const u8 }) = .empty,
};

const Rooted = struct {
    attrs: []const Attr,
    order: u32,
    fields: Fields = .empty,
};

const State = enum { base, hover, focus_within, focus_visible, active, disabled };

/// Field paths ("padding.top") and their Zig values, in the order they were set.
const Fields = std.StringArrayHashMapUnmanaged([]const u8);

const Class = struct {
    states: std.EnumArray(State, Fields) = .initFill(.empty),
    /// Rules under `@media`, by condition as Zig fields (".max_width = 1280").
    media: std.StringArrayHashMapUnmanaged(Fields) = .empty,
    /// Rules under `@starting-style`.
    starting: Fields = .empty,
};

pub fn init(arena: std.mem.Allocator, root: []const u8) error{OutOfMemory}!Gen {
    var g: Gen = .{ .arena = arena, .root = root };
    // `--i` is a box's index among its siblings, set per element for staggered transitions.
    try g.tokens.put(arena, "--i", .{ .kind = .index, .name = "i" });
    return g;
}

fn note(g: *Gen, file: []const u8, line: u32, what: []const u8, reason: []const u8) error{OutOfMemory}!void {
    try g.report.append(g.arena, .{ .file = file, .line = line, .what = what, .reason = reason });
}

fn ctx(g: *Gen) Ctx {
    return .{ .arena = g.arena, .tokens = &g.tokens, .keyframes = &g.keyframe_names };
}

// Tokens.

/// Registers the custom properties of all sheets, before any rule is translated, so a rule
/// may use a token defined later.
pub fn collectTokens(g: *Gen, sheets: []const css.Sheet) error{OutOfMemory}!void {
    for (sheets) |sheet| for (sheet.keyframes) |k| {
        try g.keyframe_names.put(g.arena, k.name, try g.nameIn(.keyframes, k.name));
    };
    for (sheets) |sheet| for (sheet.rules) |rule| {
        if (rule.at != null) continue;
        for (rule.decls) |d| {
            if (!std.mem.startsWith(u8, d.name, "--") or g.tokens.contains(d.name)) continue;
            const v = values.parse(g.arena, d.value) catch continue;
            const kind = g.kindOf(d.name, v) orelse continue;
            try g.addToken(d.name, kind);
        }
    };
}

fn addToken(g: *Gen, name: []const u8, kind: TokenKind) error{OutOfMemory}!void {
    try g.tokens.put(g.arena, name, .{ .kind = kind, .name = try g.nameIn(.token, name[2..]) });
    if (kind != .density and kind != .index) try g.order.getPtr(kind).append(g.arena, name);
}

fn kindOf(g: *Gen, name: []const u8, v: Value) ?TokenKind {
    if (std.mem.eql(u8, name, "--d")) return .density;
    if (v.len == 0 or v[0].len == 0) return null;
    const n = v[0][0];
    if (v.len == 1 and v[0].len == 1) {
        switch (n) {
            .hash => return .color,
            .num => |x| return if (x.unit.len > 0) .len else null,
            .string => return .font,
            .ident => |id| {
                if (values.isEasing(n)) return .ease;
                if (std.mem.eql(u8, id, "transparent")) return .color;
                return .font;
            },
            .func => |f| {
                if (values.varName(n)) |other| return if (g.tokens.get(other)) |t| t.kind else null;
                if (std.mem.eql(u8, f.name, "rgb") or std.mem.eql(u8, f.name, "rgba") or std.mem.eql(u8, f.name, "color-mix")) return .color;
                if (std.mem.endsWith(u8, f.name, "-gradient")) return .paint;
                if (std.mem.eql(u8, f.name, "cubic-bezier")) return .ease;
                if (std.mem.eql(u8, f.name, "calc") or std.mem.eql(u8, f.name, "max") or std.mem.eql(u8, f.name, "min")) return .len;
                return null;
            },
            else => return null,
        }
    }
    // Several parts: a shadow has offsets; a font stack has names.
    for (v) |grp| for (grp) |x| if (x == .num) return .shadow;
    return .font;
}

/// A token's Zig value as its theme slot holds it.
fn tokenValue(g: *Gen, cx: *Ctx, kind: TokenKind, v: Value) values.Error![]const u8 {
    switch (kind) {
        .color => {
            if (v.len != 1 or v[0].len != 1) return cx.fail("color token", .{});
            if (values.varName(v[0][0])) |other| {
                const val = g.base.get(other) orelse return cx.fail("{s} has no value yet", .{other});
                return val;
            }
            return values.color(cx, v[0][0]);
        },
        .len => {
            if (v.len != 1 or v[0].len != 1) return cx.fail("length token", .{});
            return values.num(cx, try values.px(cx, v[0][0]));
        },
        .density => return values.num(cx, try values.plain(cx, try one(cx, v))),
        .ease => return values.easing(cx, try one(cx, v)),
        .font => return values.fontStack(cx, v),
        .shadow => return values.shadows(cx, v),
        .paint => {
            var layers: std.ArrayList([]const u8) = .empty;
            for (v) |layer| try layers.append(cx.arena, try values.paint(cx, layer));
            return cx.print("&.{{ {s} }}", .{try std.mem.join(cx.arena, ", ", layers.items)});
        },
        .index => return cx.fail("--i is set per element", .{}),
    }
}

fn setToken(g: *Gen, file: []const u8, d: css.Decl, variant: ?*Variant) error{OutOfMemory}!void {
    const t = g.tokens.get(d.name) orelse return g.note(file, d.line, d.name, "token of unknown kind");
    var cx = g.ctx();
    const v = values.parse(g.arena, d.value) catch return g.note(file, d.line, d.name, "value does not parse");
    if (t.kind == .len and isFormula(v)) {
        if (variant != null) return g.note(file, d.line, d.name, "formula token in a variant");
        try g.derived.append(g.arena, .{ .name = d.name, .value = v });
        return;
    }
    const z = g.tokenValue(&cx, t.kind, v) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Unsupported => return g.note(file, d.line, try std.fmt.allocPrint(g.arena, "{s}: {s}", .{ d.name, d.value }), cx.reason),
    };
    g.translated += 1;
    if (variant) |vr| {
        try vr.sets.append(g.arena, .{ d.name, z });
    } else if (!g.base.contains(d.name)) {
        try g.base.put(g.arena, d.name, z);
    }
}

fn isFormula(v: Value) bool {
    if (v.len != 1 or v[0].len != 1 or v[0][0] != .func) return false;
    const f = v[0][0].func.name;
    return std.mem.eql(u8, f, "max") or std.mem.eql(u8, f, "min") or std.mem.eql(u8, f, "calc") or std.mem.eql(u8, f, "var");
}

// Rules.

pub fn addSheet(g: *Gen, sheet: css.Sheet) error{OutOfMemory}!void {
    try g.files.append(g.arena, sheet.file);
    for (sheet.skipped) |s| try g.note(sheet.file, s.line, s.prelude, "at-rule not translated");
    for (sheet.keyframes) |k| try g.addKeyframes(sheet.file, k);
    for (sheet.rules) |rule| {
        var media: ?[]const u8 = null;
        if (rule.at) |at| {
            if (std.mem.eql(u8, at, "@starting-style")) {
                for (rule.selectors) |sel| try g.addRule(sheet.file, rule, sel, starting_style);
                continue;
            }
            media = try mediaCondition(g.arena, at) orelse {
                try g.note(sheet.file, rule.line, try std.mem.join(g.arena, ", ", rule.selectors), try std.fmt.allocPrint(g.arena, "inside {s}", .{at}));
                continue;
            };
        }
        for (rule.selectors) |sel| try g.addRule(sheet.file, rule, sel, media);
    }
}

fn addKeyframes(g: *Gen, file: []const u8, k: css.Keyframes) error{OutOfMemory}!void {
    var frames: std.ArrayList(Frame) = .empty;
    for (k.frames) |rule| for (rule.selectors) |sel| {
        const what = try std.fmt.allocPrint(g.arena, "@keyframes {s} {s}", .{ k.name, sel });
        const at = offset(sel) orelse {
            try g.note(file, rule.line, what, "keyframe offset");
            continue;
        };
        var f: Frame = .{ .at = at, .fields = .empty };
        for (rule.decls) |d| {
            var cx = g.ctx();
            if (std.mem.eql(u8, d.name, "animation-timing-function")) {
                f.ease = keyframeEase(&cx, d.value);
                if (f.ease == null) try g.note(file, d.line, what, "animation-timing-function") else g.translated += 1;
                continue;
            }
            var sets: std.ArrayList(Assign) = .empty;
            property(&cx, &sets, d.name, d.value) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.Unsupported => {
                    try g.note(file, d.line, try std.fmt.allocPrint(g.arena, "{s} {{ {s}: {s} }}", .{ what, d.name, d.value }), cx.reason);
                    continue;
                },
            };
            for (sets.items) |a| try f.fields.put(g.arena, a.path, a.value);
            g.translated += 1;
        }
        try frames.append(g.arena, f);
    };
    try g.keyframes.put(g.arena, k.name, frames.items);
}

fn keyframeEase(cx: *Ctx, text: []const u8) ?[]const u8 {
    const v = values.parse(cx.arena, text) catch return null;
    const n = one(cx, v) catch return null;
    return values.easeRef(cx, n) catch null;
}

/// A keyframe selector as an offset from 0 to 1: `from`, `to` or a percentage.
fn offset(sel: []const u8) ?f32 {
    const s = std.mem.trim(u8, sel, " \t\r\n");
    if (std.ascii.eqlIgnoreCase(s, "from")) return 0;
    if (std.ascii.eqlIgnoreCase(s, "to")) return 1;
    if (s.len < 2 or s[s.len - 1] != '%') return null;
    const pct = std.fmt.parseFloat(f32, s[0 .. s.len - 1]) catch return null;
    if (pct < 0 or pct > 100) return null;
    return pct / 100;
}

const Selector = union(enum) {
    root,
    variant: []const Attr,
    class: struct { name: []const u8, state: State },
    /// A class under the root with these attributes.
    rooted: struct { attrs: []const Attr, name: []const u8 },
    /// `.x ::-webkit-scrollbar` and its `-thumb` and `-track` parts: the scrollbars of the
    /// scroll containers in `.x`, which the class's inherited `scrollbar` gives them.
    scrollbar: struct { name: []const u8, part: []const u8 },
    other: []const u8,
};

fn classify(g: *Gen, sel: []const u8) error{OutOfMemory}!Selector {
    if (sel.len == 0 or sel[0] != '.') return .{ .other = "not a class selector" };
    if (std.mem.indexOfScalar(u8, sel, ' ')) |sp| {
        const head = sel[0..sp];
        const tail = std.mem.trim(u8, sel[sp + 1 ..], " ");
        const bar = "::-webkit-scrollbar";
        if (std.mem.startsWith(u8, tail, bar)) {
            const name = switch (try g.classify(head)) {
                .root => g.root,
                .class => |c| if (c.state == .base) c.name else return .{ .other = "scrollbar of a class in a state" },
                else => return .{ .other = "scrollbar of a selector other than a class" },
            };
            return .{ .scrollbar = .{ .name = name, .part = tail[bar.len..] } };
        }
        if (std.mem.indexOfAny(u8, tail, " >+~") == null) {
            const h = try g.classify(head);
            const t = try g.classify(tail);
            const attrs: ?[]const Attr = switch (h) {
                .variant => |a| a,
                .root => &.{},
                else => null,
            };
            if (attrs != null and t == .class and t.class.state == .base) return .{ .rooted = .{ .attrs = attrs.?, .name = t.class.name } };
        }
        return .{ .other = "descendant or sibling selector" };
    }
    var names: std.ArrayList([]const u8) = .empty;
    var attrs: std.ArrayList(Attr) = .empty;
    var state: State = .base;
    var i: usize = 0;
    while (i < sel.len) {
        const ch = sel[i];
        if (ch == '.') {
            const start = i + 1;
            i = start;
            while (i < sel.len and (std.ascii.isAlphanumeric(sel[i]) or sel[i] == '-' or sel[i] == '_')) i += 1;
            if (state != .base) return .{ .other = "class after a pseudo-class" };
            try names.append(g.arena, sel[start..i]);
        } else if (ch == '[') {
            const end = std.mem.indexOfScalarPos(u8, sel, i, ']') orelse return .{ .other = "attribute selector" };
            const body = sel[i + 1 .. end];
            const eq = std.mem.indexOfScalar(u8, body, '=') orelse return .{ .other = "attribute presence selector" };
            const name = body[0..eq];
            const value = std.mem.trim(u8, body[eq + 1 ..], "'\"");
            if (!std.mem.startsWith(u8, name, "data-")) return .{ .other = "attribute selector" };
            try attrs.append(g.arena, .{ .name = name["data-".len..], .value = value });
            i = end + 1;
        } else if (ch == ':') {
            if (i + 1 < sel.len and sel[i + 1] == ':') return .{ .other = "pseudo-element" };
            const start = i + 1;
            i = start;
            while (i < sel.len and (std.ascii.isAlphanumeric(sel[i]) or sel[i] == '-')) i += 1;
            const p = sel[start..i];
            if (state != .base) return .{ .other = "two pseudo-classes" };
            state = if (std.mem.eql(u8, p, "hover")) .hover else if (std.mem.eql(u8, p, "focus-visible")) .focus_visible else if (std.mem.eql(u8, p, "focus-within")) .focus_within else if (std.mem.eql(u8, p, "active")) .active else if (std.mem.eql(u8, p, "disabled")) .disabled else return .{ .other = try std.fmt.allocPrint(g.arena, ":{s}", .{p}) };
        } else if (std.ascii.isWhitespace(ch) or ch == '>' or ch == '+' or ch == '~') {
            return .{ .other = "descendant or sibling selector" };
        } else return .{ .other = "selector" };
    }
    if (attrs.items.len > 0) {
        if (names.items.len != 1 or !std.mem.eql(u8, names.items[0], g.root) or state != .base) return .{ .other = "attribute selector off the root class" };
        return .{ .variant = attrs.items };
    }
    if (names.items.len == 1 and std.mem.eql(u8, names.items[0], g.root) and state == .base) return .root;
    return .{ .class = .{ .name = try std.mem.join(g.arena, ".", names.items), .state = state } };
}

/// `@media` with width and height conditions joined by `and`, as `Style.Media` fields.
fn mediaCondition(arena: std.mem.Allocator, at: []const u8) error{OutOfMemory}!?[]const u8 {
    if (!std.mem.startsWith(u8, at, "@media")) return null;
    var out: std.ArrayList([]const u8) = .empty;
    var it = std.mem.splitSequence(u8, std.mem.trim(u8, at["@media".len..], " "), " and ");
    while (it.next()) |raw| {
        const part = std.mem.trim(u8, raw, " ");
        if (part.len < 2 or part[0] != '(' or part[part.len - 1] != ')') return null;
        const colon = std.mem.indexOfScalar(u8, part, ':') orelse return null;
        const feature = std.mem.trim(u8, part[1..colon], " ");
        const value = std.mem.trim(u8, part[colon + 1 .. part.len - 1], " ");
        if (!std.mem.endsWith(u8, value, "px")) return null;
        const px = std.fmt.parseFloat(f32, value[0 .. value.len - 2]) catch return null;
        const field = for ([_][]const u8{ "min-width", "max-width", "min-height", "max-height" }) |f| {
            if (std.mem.eql(u8, f, feature)) break f;
        } else return null;
        try out.append(arena, try std.fmt.allocPrint(arena, ".{s}_{s} = {d}", .{ field[0..3], field[4..], px }));
    }
    if (out.items.len == 0) return null;
    return try std.mem.join(arena, ", ", out.items);
}

/// The `media` `addRule` is given for a rule under `@starting-style`.
const starting_style = "@starting-style";

fn addRule(g: *Gen, file: []const u8, rule: css.Rule, sel: []const u8, media: ?[]const u8) error{OutOfMemory}!void {
    const kind = try g.classify(sel);
    if (media != null and kind != .root and !(kind == .class and kind.class.state == .base))
        return g.note(file, rule.line, sel, if (media.?.ptr == starting_style.ptr) "only plain class rules inside @starting-style" else "only plain class rules inside @media");
    switch (kind) {
        .other => |why| return g.note(file, rule.line, sel, why),
        .variant => |attrs| {
            const v = try g.variantOf(attrs);
            for (rule.decls) |d| {
                if (std.mem.startsWith(u8, d.name, "--")) {
                    try g.setToken(file, d, v);
                } else {
                    try g.note(file, d.line, try std.fmt.allocPrint(g.arena, "{s} {{ {s}: {s} }}", .{ sel, d.name, d.value }), "property in a theme variant");
                }
            }
        },
        .root, .class => {
            const name, const state = switch (kind) {
                .class => |c| .{ c.name, c.state },
                else => .{ g.root, State.base },
            };
            const entry = try g.classes.getOrPut(g.arena, name);
            if (!entry.found_existing) entry.value_ptr.* = .{};
            const fields = if (media) |m| blk: {
                if (m.ptr == starting_style.ptr) break :blk &entry.value_ptr.starting;
                const e = try entry.value_ptr.media.getOrPut(g.arena, m);
                if (!e.found_existing) e.value_ptr.* = .empty;
                break :blk e.value_ptr;
            } else entry.value_ptr.states.getPtr(state);
            try g.translate(file, sel, rule, fields);
        },
        .scrollbar => |sb| {
            const entry = try g.classes.getOrPut(g.arena, sb.name);
            if (!entry.found_existing) entry.value_ptr.* = .{};
            try g.scrollbar(file, sel, rule, sb.part, entry.value_ptr.states.getPtr(.base));
        },
        .rooted => |r| {
            const entry = try g.rooted.getOrPut(g.arena, r.name);
            if (!entry.found_existing) entry.value_ptr.* = .empty;
            const list = entry.value_ptr;
            const same = for (list.items) |*x| {
                if (sameAttrs(x.attrs, r.attrs)) break x;
            } else blk: {
                try list.append(g.arena, .{ .attrs = r.attrs, .order = g.next_rooted });
                g.next_rooted += 1;
                break :blk &list.items[list.items.len - 1];
            };
            try g.translate(file, sel, rule, &same.fields);
        },
    }
}

/// A scrollbar part's declarations as the class's `scrollbar` fields. The thumb's transparent
/// border insets it when its background is clipped to the padding box.
fn scrollbar(g: *Gen, file: []const u8, sel: []const u8, rule: css.Rule, part: []const u8, fields: *Fields) error{OutOfMemory}!void {
    const eql = std.mem.eql;
    var inset: ?[]const u8 = null;
    var padding_clip = false;
    for (rule.decls) |d| {
        var cx = g.ctx();
        const done: bool = blk: {
            const v = values.parse(g.arena, d.value) catch break :blk false;
            const single = v.len == 1 and v[0].len == 1;
            if (part.len == 0 and (eql(u8, d.name, "width") or eql(u8, d.name, "height")) and single) {
                const px = values.px(&cx, v[0][0]) catch break :blk false;
                try fields.put(g.arena, "scrollbar.size", try std.fmt.allocPrint(g.arena, "{d}", .{px}));
                break :blk true;
            }
            const color_part = eql(u8, part, "-thumb") or eql(u8, part, "-track");
            if (color_part and (eql(u8, d.name, "background") or eql(u8, d.name, "background-color")) and single) {
                const c = values.colorRef(&cx, v[0][0]) catch break :blk false;
                try fields.put(g.arena, if (eql(u8, part, "-thumb")) "scrollbar.thumb" else "scrollbar.track", c);
                break :blk true;
            }
            if (!eql(u8, part, "-thumb")) break :blk false;
            if (eql(u8, d.name, "border-radius") and single) {
                const px = values.px(&cx, v[0][0]) catch break :blk false;
                try fields.put(g.arena, "scrollbar.thumb_radius", try std.fmt.allocPrint(g.arena, "{d}", .{px}));
                break :blk true;
            }
            if (eql(u8, d.name, "border") and v.len == 1 and v[0].len == 3) {
                const n = v[0];
                if (n[2] != .ident or !eql(u8, n[2].ident, "transparent")) break :blk false;
                const px = values.px(&cx, n[0]) catch break :blk false;
                inset = try std.fmt.allocPrint(g.arena, "{d}", .{px});
                break :blk true;
            }
            if (eql(u8, d.name, "background-clip") and single and v[0][0] == .ident) {
                padding_clip = eql(u8, v[0][0].ident, "padding-box");
                break :blk true;
            }
            break :blk false;
        };
        if (done) {
            g.translated += 1;
        } else {
            try g.note(file, d.line, try std.fmt.allocPrint(g.arena, "{s} {{ {s}: {s} }}", .{ sel, d.name, d.value }), "scrollbar declaration");
        }
    }
    if (inset) |i| if (padding_clip) try fields.put(g.arena, "scrollbar.thumb_inset", i);
}

fn sameAttrs(a: []const Attr, b: []const Attr) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!std.mem.eql(u8, x.name, y.name) or !std.mem.eql(u8, x.value, y.value)) return false;
    return true;
}

fn translate(g: *Gen, file: []const u8, sel: []const u8, rule: css.Rule, fields: *Fields) error{OutOfMemory}!void {
    for (rule.decls) |d| {
        if (std.mem.startsWith(u8, d.name, "--")) {
            try g.setToken(file, d, null);
            continue;
        }
        var cx = g.ctx();
        var sets: std.ArrayList(Assign) = .empty;
        property(&cx, &sets, d.name, d.value) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.Unsupported => {
                try g.note(file, d.line, try std.fmt.allocPrint(g.arena, "{s} {{ {s}: {s} }}", .{ sel, d.name, d.value }), cx.reason);
                continue;
            },
        };
        for (sets.items) |a| try fields.put(g.arena, a.path, a.value);
        g.translated += 1;
    }
}

fn variantOf(g: *Gen, attrs: []const Attr) error{OutOfMemory}!*Variant {
    var name: std.ArrayList(u8) = .empty;
    for (attrs, 0..) |a, i| {
        if (i > 0) try name.append(g.arena, '_');
        try name.print(g.arena, "{s}-{s}", .{ a.name, a.value });
    }
    const id = try g.nameIn(.variant, name.items);
    for (g.variants.items) |*v| if (std.mem.eql(u8, v.name, id)) return v;
    try g.variants.append(g.arena, .{ .name = id, .attrs = attrs, .order = @intCast(g.variants.items.len) });
    return &g.variants.items[g.variants.items.len - 1];
}

// Properties.

const Assign = struct { path: []const u8, value: []const u8 };

const silent = [_][]const u8{
    "-webkit-font-smoothing",      "-moz-osx-font-smoothing", "-webkit-box-orient",
    "contain",                     "will-change",             "isolation",
    "-webkit-tap-highlight-color", "text-rendering",          "appearance",
    "-webkit-appearance",
};

/// `font-variant-numeric`'s keywords and the OpenType features they turn on.
const numeric_features = [_]struct { []const u8, []const u8 }{
    .{ "lining-nums", "lnum" },  .{ "oldstyle-nums", "onum" },      .{ "proportional-nums", "pnum" },
    .{ "tabular-nums", "tnum" }, .{ "diagonal-fractions", "frac" }, .{ "stacked-fractions", "afrc" },
    .{ "ordinal", "ordn" },      .{ "slashed-zero", "zero" },
};

fn set(cx: *Ctx, out: *std.ArrayList(Assign), path: []const u8, value: []const u8) values.Error!void {
    try out.append(cx.arena, .{ .path = path, .value = value });
}

fn one(cx: *Ctx, v: Value) values.Error!Node {
    if (v.len != 1 or v[0].len != 1) return cx.fail("expected one value", .{});
    return v[0][0];
}

fn keyword(cx: *Ctx, v: Value, comptime map: []const struct { []const u8, []const u8 }) values.Error![]const u8 {
    const n = try one(cx, v);
    if (n == .ident) for (map) |m| if (std.mem.eql(u8, n.ident, m[0])) return m[1];
    return cx.fail("keyword", .{});
}

fn sides(cx: *Ctx, out: *std.ArrayList(Assign), comptime prefix: []const u8, v: Value) values.Error!void {
    if (v.len != 1 or v[0].len == 0 or v[0].len > 4) return cx.fail("1 to 4 lengths", .{});
    const n = v[0];
    const idx: [4]usize = switch (n.len) {
        1 => .{ 0, 0, 0, 0 },
        2 => .{ 0, 1, 0, 1 },
        3 => .{ 0, 1, 2, 1 },
        else => .{ 0, 1, 2, 3 },
    };
    inline for (.{ "top", "right", "bottom", "left" }, idx) |side, k| try set(cx, out, prefix ++ "." ++ side, try values.len(cx, n[k]));
}

const align_map = [_]struct { []const u8, []const u8 }{
    .{ "flex-start", ".start" },  .{ "start", ".start" },    .{ "self-start", ".start" }, .{ "flex-end", ".end" },
    .{ "end", ".end" },           .{ "self-end", ".end" },   .{ "center", ".center" },    .{ "stretch", ".stretch" },
    .{ "baseline", ".baseline" }, .{ "normal", ".stretch" }, .{ "auto", ".auto" },
};
const justify_map = [_]struct { []const u8, []const u8 }{
    .{ "flex-start", ".start" },          .{ "start", ".start" },               .{ "flex-end", ".end" },
    .{ "end", ".end" },                   .{ "center", ".center" },             .{ "space-between", ".space_between" },
    .{ "space-around", ".space_around" }, .{ "space-evenly", ".space_evenly" }, .{ "stretch", ".stretch" },
    .{ "normal", ".stretch" },
};

fn property(cx: *Ctx, out: *std.ArrayList(Assign), name: []const u8, text: []const u8) values.Error!void {
    for (silent) |s| if (std.mem.eql(u8, name, s)) return;
    const v = try values.parse(cx.arena, text);
    if (v.len == 0) return cx.fail("empty value", .{});
    if (v.len == 1 and v[0].len == 1 and v[0][0] == .ident) {
        const id = v[0][0].ident;
        if (std.mem.eql(u8, id, "inherit") and (std.mem.eql(u8, name, "color") or std.mem.eql(u8, name, "font") or std.mem.eql(u8, name, "font-family"))) return;
    }
    const P = struct {
        fn is(a: []const u8, b: []const u8) bool {
            return std.mem.eql(u8, a, b);
        }
    };
    const is = P.is;

    if (is(name, "display")) return set(cx, out, "display", if (try one(cx, v) == .ident and is(v[0][0].ident, "-webkit-box")) ".block" else try keyword(cx, v, &.{
        .{ "block", ".block" }, .{ "inline-block", ".inline_block" }, .{ "flex", ".flex" }, .{ "inline-flex", ".inline_flex" },
        .{ "grid", ".grid" },   .{ "inline-grid", ".inline_grid" },   .{ "none", ".none" },
    }));
    if (is(name, "box-sizing")) return set(cx, out, "box_sizing", try keyword(cx, v, &.{
        .{ "border-box", ".border_box" }, .{ "content-box", ".content_box" },
    }));
    if (is(name, "position")) return set(cx, out, "position", try keyword(cx, v, &.{
        .{ "static", ".static" }, .{ "relative", ".relative" }, .{ "absolute", ".absolute" }, .{ "fixed", ".fixed" }, .{ "sticky", ".sticky" },
    }));
    inline for (.{ "top", "right", "bottom", "left" }) |side| {
        if (is(name, side)) return set(cx, out, "inset." ++ side, try values.len(cx, try one(cx, v)));
    }
    if (is(name, "inset")) return sides(cx, out, "inset", v);
    if (is(name, "z-index")) {
        const n = try one(cx, v);
        if (n == .ident and is(n.ident, "auto")) return;
        return set(cx, out, "z", try values.num(cx, try values.plain(cx, n)));
    }
    inline for (.{ "width", "height", "min-width", "min-height", "max-width", "max-height", "flex-basis" }) |p| {
        if (is(name, p)) {
            const n = try one(cx, v);
            if (n == .ident and is(n.ident, "none") and std.mem.startsWith(u8, p, "max")) return;
            if (n == .ident and is(n.ident, "min-content")) return set(cx, out, comptime under(p), ".min_content");
            if (n == .ident and is(n.ident, "max-content")) return set(cx, out, comptime under(p), ".max_content");
            if (n == .ident and is(n.ident, "fit-content")) return set(cx, out, comptime under(p), ".fit_content");
            if (n == .func and is(n.func.name, "fit-content")) return set(cx, out, comptime under(p), try cx.print(".fitTo({s})", .{try values.len(cx, try fitArg(cx, n))}));
            return set(cx, out, comptime under(p), try values.len(cx, n));
        }
    }
    if (is(name, "aspect-ratio")) {
        if (v.len != 1) return cx.fail("aspect-ratio", .{});
        var n = v[0];
        // `auto 16 / 9` keeps the content's own ratio where it has one; boxes here have none.
        if (n.len > 0 and n[0] == .ident and is(n[0].ident, "auto")) n = n[1..];
        if (n.len == 0) return;
        const w = try values.plain(cx, n[0]);
        const h = if (n.len == 3 and n[1] == .op and n[1].op == '/') try values.plain(cx, n[2]) else if (n.len == 1) 1 else return cx.fail("aspect-ratio", .{});
        if (w <= 0 or h <= 0) return cx.fail("aspect-ratio", .{});
        return set(cx, out, "aspect_ratio", try cx.print("{d}", .{w / h}));
    }
    inline for (.{ "padding", "margin" }) |p| {
        if (is(name, p)) return sides(cx, out, p, v);
        inline for (.{ "top", "right", "bottom", "left" }) |side| {
            if (is(name, p ++ "-" ++ side)) return set(cx, out, p ++ "." ++ side, try values.len(cx, try one(cx, v)));
        }
    }
    if (is(name, "gap")) {
        if (v.len != 1 or v[0].len == 0 or v[0].len > 2) return cx.fail("gap", .{});
        if (v[0].len == 1) return set(cx, out, "gap", try values.len(cx, v[0][0]));
        try set(cx, out, "row_gap", try values.len(cx, v[0][0]));
        return set(cx, out, "column_gap", try values.len(cx, v[0][1]));
    }
    if (is(name, "row-gap") or is(name, "column-gap")) return set(cx, out, if (is(name, "row-gap")) "row_gap" else "column_gap", try values.len(cx, try one(cx, v)));
    if (is(name, "flex")) return flex(cx, out, v);
    if (is(name, "flex-grow") or is(name, "flex-shrink")) return set(cx, out, if (is(name, "flex-grow")) "flex_grow" else "flex_shrink", try values.num(cx, try values.plain(cx, try one(cx, v))));
    if (is(name, "order")) return set(cx, out, "order", try values.num(cx, try values.plain(cx, try one(cx, v))));
    if (is(name, "flex-direction")) return set(cx, out, "flex_direction", try keyword(cx, v, &.{
        .{ "row", ".row" }, .{ "row-reverse", ".row_reverse" }, .{ "column", ".column" }, .{ "column-reverse", ".column_reverse" },
    }));
    if (is(name, "flex-wrap")) return set(cx, out, "flex_wrap", try keyword(cx, v, &.{ .{ "nowrap", ".nowrap" }, .{ "wrap", ".wrap" }, .{ "wrap-reverse", ".wrap_reverse" } }));
    if (is(name, "align-items") or is(name, "align-self") or is(name, "justify-items") or is(name, "justify-self"))
        return set(cx, out, try under2(cx, name), try keyword(cx, v, &align_map));
    if (is(name, "justify-content") or is(name, "align-content"))
        return set(cx, out, try under2(cx, name), try keyword(cx, v, &justify_map));
    if (is(name, "place-items")) {
        const k = try keyword(cx, v, &align_map);
        try set(cx, out, "align_items", k);
        return set(cx, out, "justify_items", k);
    }
    if (is(name, "place-self")) {
        const k = try keyword(cx, v, &align_map);
        try set(cx, out, "align_self", k);
        return set(cx, out, "justify_self", k);
    }
    if (is(name, "place-content")) {
        const k = try keyword(cx, v, &justify_map);
        try set(cx, out, "align_content", k);
        return set(cx, out, "justify_content", k);
    }
    inline for (.{ "grid-template-columns", "grid-template-rows", "grid-auto-columns", "grid-auto-rows" }) |p| {
        if (is(name, p)) return set(cx, out, comptime under(p), try tracks(cx, v));
    }
    if (is(name, "grid-column") or is(name, "grid-row")) return set(cx, out, try under2(cx, name), try place(cx, v));
    if (is(name, "grid-auto-flow")) return set(cx, out, "grid_auto_flow", try keyword(cx, v, &.{ .{ "row", ".row" }, .{ "column", ".column" } }));
    inline for (.{ "overflow", "overflow-x", "overflow-y" }) |p| {
        if (is(name, p)) return set(cx, out, comptime under(p), try keyword(cx, v, &.{
            .{ "visible", ".visible" }, .{ "hidden", ".hidden" }, .{ "clip", ".clip" }, .{ "auto", ".auto" }, .{ "scroll", ".scroll" }, .{ "overlay", ".auto" },
        }));
    }
    if (is(name, "background") or is(name, "background-image") or is(name, "background-color")) {
        if (v.len == 1 and v[0].len == 1 and v[0][0] == .ident and is(v[0][0].ident, "none")) return set(cx, out, "background", ".transparent");
        var layers: std.ArrayList([]const u8) = .empty;
        for (v) |layer| try layers.append(cx.arena, try values.paint(cx, layer));
        const layer0 = layers.items[0];
        return set(cx, out, "background", if (layers.items.len > 1)
            try cx.print(".{{ .layers = &.{{ {s} }} }}", .{try std.mem.join(cx.arena, ", ", layers.items)})
        else if (std.mem.startsWith(u8, layer0, ".color(")) layer0 else try cx.print(".{{ .one = {s} }}", .{layer0}));
    }
    if (is(name, "background-size") or is(name, "background-position")) {
        const size = is(name, "background-size");
        var layers: std.ArrayList([]const u8) = .empty;
        for (v) |layer| {
            if (layer.len == 0 or layer.len > 2) return cx.fail("{s} layer", .{name});
            const x = if (size) try values.len(cx, layer[0]) else try values.position(cx, layer[0]);
            const y = if (layer.len == 2)
                (if (size) try values.len(cx, layer[1]) else try values.position(cx, layer[1]))
            else if (size) ".auto" else ".pct(50)";
            try layers.append(cx.arena, try cx.print(".{{ {s}, {s} }}", .{ x, y }));
        }
        return set(cx, out, if (size) "background_size" else "background_position", try cx.print("&.{{ {s} }}", .{try std.mem.join(cx.arena, ", ", layers.items)}));
    }
    if (is(name, "border")) return border(cx, out, v, &.{ "top", "right", "bottom", "left" });
    inline for (.{ "top", "right", "bottom", "left" }) |side| {
        if (is(name, "border-" ++ side)) return border(cx, out, v, &.{side});
        if (is(name, "border-" ++ side ++ "-width")) return set(cx, out, "border.width." ++ side, try values.num(cx, try values.px(cx, try one(cx, v))));
        if (is(name, "border-" ++ side ++ "-color")) return set(cx, out, "border.color." ++ side, try values.colorRef(cx, try one(cx, v)));
    }
    if (is(name, "border-width")) {
        if (v.len != 1 or v[0].len == 0 or v[0].len > 4) return cx.fail("border-width", .{});
        const n = v[0];
        const idx: [4]usize = switch (n.len) {
            1 => .{ 0, 0, 0, 0 },
            2 => .{ 0, 1, 0, 1 },
            3 => .{ 0, 1, 2, 1 },
            else => .{ 0, 1, 2, 3 },
        };
        inline for (.{ "top", "right", "bottom", "left" }, idx) |side, k| try set(cx, out, "border.width." ++ side, try values.num(cx, try values.px(cx, n[k])));
        return;
    }
    if (is(name, "border-color")) {
        if (v.len != 1 or v[0].len == 0 or v[0].len > 4) return cx.fail("border-color", .{});
        const n = v[0];
        const idx: [4]usize = switch (n.len) {
            1 => .{ 0, 0, 0, 0 },
            2 => .{ 0, 1, 0, 1 },
            3 => .{ 0, 1, 2, 1 },
            else => .{ 0, 1, 2, 3 },
        };
        inline for (.{ "top", "right", "bottom", "left" }, idx) |side, k| try set(cx, out, "border.color." ++ side, try values.colorRef(cx, n[k]));
        return;
    }
    if (is(name, "border-style")) {
        if (v.len != 1 or v[0].len == 0 or v[0].len > 4) return cx.fail("border style", .{});
        const n = v[0];
        if (n.len == 1 and n[0] == .ident and is(n[0].ident, "none")) return border(cx, out, v, &.{ "top", "right", "bottom", "left" });
        const idx: [4]usize = switch (n.len) {
            1 => .{ 0, 0, 0, 0 },
            2 => .{ 0, 1, 0, 1 },
            3 => .{ 0, 1, 2, 1 },
            else => .{ 0, 1, 2, 3 },
        };
        inline for (.{ "top", "right", "bottom", "left" }, idx) |side, k| {
            const x = n[k];
            const st = if (x == .ident) borderStyle(x.ident) else null;
            try set(cx, out, "border.style." ++ side, st orelse return cx.fail("border style", .{}));
        }
        return;
    }
    inline for (.{ "top", "right", "bottom", "left" }) |side| {
        if (is(name, "border-" ++ side ++ "-style")) {
            const x = try one(cx, v);
            const st = if (x == .ident) borderStyle(x.ident) else null;
            return set(cx, out, "border.style." ++ side, st orelse return cx.fail("border style", .{}));
        }
    }
    if (is(name, "border-radius")) {
        if (v.len != 1 or v[0].len == 0 or v[0].len > 4) return cx.fail("border-radius", .{});
        for (v[0]) |n| if (n == .op) return cx.fail("elliptical radii", .{});
        const n = v[0];
        const idx: [4]usize = switch (n.len) {
            1 => .{ 0, 0, 0, 0 },
            2 => .{ 0, 1, 0, 1 },
            3 => .{ 0, 1, 2, 1 },
            else => .{ 0, 1, 2, 3 },
        };
        inline for (.{ "top_left", "top_right", "bottom_right", "bottom_left" }, idx) |corner, k| try set(cx, out, "radius." ++ corner, try values.len(cx, n[k]));
        return;
    }
    inline for (.{ "top-left", "top-right", "bottom-right", "bottom-left" }) |corner| {
        if (is(name, "border-" ++ corner ++ "-radius")) return set(cx, out, "radius." ++ comptime under(corner), try values.len(cx, try one(cx, v)));
    }
    if (is(name, "writing-mode")) {
        const n = try one(cx, v);
        if (n == .ident and is(n.ident, "vertical-lr")) return cx.fail("vertical-lr: lines stack right to left here", .{});
        return set(cx, out, "writing_mode", try keyword(cx, v, &.{
            .{ "horizontal-tb", ".horizontal_tb" }, .{ "vertical-rl", ".vertical_rl" }, .{ "sideways-rl", ".vertical_rl" }, .{ "sideways-lr", ".sideways_lr" },
        }));
    }
    if (is(name, "clip-path")) return set(cx, out, "clip_path", try values.clipPath(cx, v));
    if (is(name, "text-shadow")) return set(cx, out, "text_shadow", try values.shadows(cx, v));
    if (is(name, "box-shadow")) {
        if (v.len == 1 and v[0].len == 1) if (cx.token(v[0][0], .shadow)) |t| return set(cx, out, "shadow", try cx.print(".{{ .token = tok.{s} }}", .{t.name}));
        return set(cx, out, "shadow", try cx.print(".{{ .list = {s} }}", .{try values.shadows(cx, v)}));
    }
    if (is(name, "outline")) {
        const n = v[0];
        if (v.len != 1) return cx.fail("outline", .{});
        if (n.len == 1 and ((n[0] == .ident and is(n[0].ident, "none")) or (n[0] == .num and n[0].num.v == 0))) return set(cx, out, "outline.width", "0");
        for (n) |x| {
            if (x == .num) {
                try set(cx, out, "outline.width", try values.num(cx, try values.px(cx, x)));
            } else if (x == .ident and (is(x.ident, "solid") or is(x.ident, "auto"))) {} else {
                try set(cx, out, "outline.color", try values.colorRef(cx, x));
            }
        }
        return;
    }
    if (is(name, "outline-offset")) return set(cx, out, "outline.offset", try values.num(cx, try values.px(cx, try one(cx, v))));
    if (is(name, "outline-color")) return set(cx, out, "outline.color", try values.colorRef(cx, try one(cx, v)));
    if (is(name, "outline-width")) return set(cx, out, "outline.width", try values.num(cx, try values.px(cx, try one(cx, v))));
    if (is(name, "opacity")) {
        const n = try one(cx, v);
        const k = if (n == .num and is(n.num.unit, "%")) n.num.v / 100 else try values.plain(cx, n);
        return set(cx, out, "opacity", try values.num(cx, k));
    }
    if (is(name, "transform")) {
        if (v.len != 1) return cx.fail("transform", .{});
        return set(cx, out, "transform", try values.transform(cx, v[0]));
    }
    if (is(name, "transform-origin")) {
        if (v.len != 1 or v[0].len == 0 or v[0].len > 2) return cx.fail("transform origin", .{});
        const g = v[0];
        // One keyword of the vertical axis names y; x stays centered.
        const vertical = g.len == 1 and g[0] == .ident and (is(g[0].ident, "top") or is(g[0].ident, "bottom"));
        const x = if (vertical) ".pct(50)" else try values.position(cx, g[0]);
        const y = if (vertical) try values.position(cx, g[0]) else if (g.len == 2) try values.position(cx, g[1]) else ".pct(50)";
        return set(cx, out, "transform_origin", try cx.print(".{{ {s}, {s} }}", .{ x, y }));
    }
    if (is(name, "visibility")) return set(cx, out, "visibility", try keyword(cx, v, &.{ .{ "visible", ".visible" }, .{ "hidden", ".hidden" }, .{ "collapse", ".hidden" } }));
    if (is(name, "backdrop-filter") or is(name, "-webkit-backdrop-filter")) {
        const n = try one(cx, v);
        if (n == .ident and is(n.ident, "none")) return set(cx, out, "backdrop_blur", "0");
        if (n != .func or !is(n.func.name, "blur")) return cx.fail("backdrop filter other than blur()", .{});
        if (n.func.args.len != 1 or n.func.args[0].len != 1) return cx.fail("blur() takes one length", .{});
        return set(cx, out, "backdrop_blur", try values.num(cx, try values.px(cx, n.func.args[0][0])));
    }
    if (is(name, "stroke-dasharray")) {
        if (v.len == 1 and v[0].len == 1 and v[0][0] == .ident and is(v[0][0].ident, "none")) return set(cx, out, "stroke_dasharray", "&.{}");
        var parts: std.ArrayList([]const u8) = .empty;
        for (v) |g| for (g) |n| try parts.append(cx.arena, try values.num(cx, try dashLength(cx, n)));
        return set(cx, out, "stroke_dasharray", try cx.print("&.{{ {s} }}", .{try std.mem.join(cx.arena, ", ", parts.items)}));
    }
    if (is(name, "stroke-dashoffset")) return set(cx, out, "stroke_dashoffset", try values.num(cx, try dashLength(cx, try one(cx, v))));
    if (is(name, "transition")) return set(cx, out, "transition", try transition(cx, v));
    if (is(name, "animation")) return set(cx, out, "animation", try animation(cx, v));
    if (is(name, "animation-delay")) {
        const t = try values.lin(cx, try one(cx, v));
        if (t.number) |x| if (x != 0) return cx.fail("animation-delay", .{});
        try set(cx, out, "animation_delay.ms", try values.num(cx, t.ms));
        return set(cx, out, "animation_delay.per_index_ms", try values.num(cx, t.per_index_ms));
    }
    if (is(name, "transition-delay")) {
        const t = try values.lin(cx, try one(cx, v));
        if (t.number) |x| if (x != 0) return cx.fail("transition-delay", .{});
        try set(cx, out, "transition_delay.ms", try values.num(cx, t.ms));
        return set(cx, out, "transition_delay.per_index_ms", try values.num(cx, t.per_index_ms));
    }
    if (is(name, "font-family")) {
        if (v.len == 1 and v[0].len == 1) if (cx.token(v[0][0], .font)) |t| return set(cx, out, "font", try cx.print(".{{ .token = tok.{s} }}", .{t.name}));
        return set(cx, out, "font", try cx.print(".{{ .stack = {s} }}", .{try values.fontStack(cx, v)}));
    }
    if (is(name, "font-size")) return set(cx, out, "font_size", try values.len(cx, try one(cx, v)));
    if (is(name, "font-style")) return set(cx, out, "font_style", try keyword(cx, v, &.{
        .{ "normal", ".normal" }, .{ "italic", ".italic" }, .{ "oblique", ".oblique" },
    }));
    if (is(name, "font-weight")) {
        const n = try one(cx, v);
        if (n == .ident) return set(cx, out, "font_weight", if (is(n.ident, "normal")) "400" else if (is(n.ident, "bold")) "700" else return cx.fail("font weight", .{}));
        return set(cx, out, "font_weight", try values.num(cx, try values.plain(cx, n)));
    }
    if (is(name, "color")) return set(cx, out, "color", try values.colorRef(cx, try one(cx, v)));
    if (is(name, "line-height")) {
        const n = try one(cx, v);
        if (n == .ident and is(n.ident, "normal")) return set(cx, out, "line_height", ".normal");
        if (n == .num and n.num.unit.len == 0) return set(cx, out, "line_height", try cx.print(".{{ .factor = {s} }}", .{try values.num(cx, n.num.v)}));
        return set(cx, out, "line_height", try cx.print(".{{ .len = {s} }}", .{try values.len(cx, n)}));
    }
    if (is(name, "letter-spacing")) {
        const n = try one(cx, v);
        if (n == .ident and is(n.ident, "normal")) return set(cx, out, "letter_spacing", ".zero");
        return set(cx, out, "letter_spacing", try values.len(cx, n));
    }
    // Both write `font_features`: the later declaration wins, where CSS would combine them.
    if (is(name, "font-variant-numeric")) {
        if (v.len != 1) return cx.fail("expected one value", .{});
        if (v[0].len == 1 and v[0][0] == .ident and is(v[0][0].ident, "normal")) return set(cx, out, "font_features", "&.{}");
        var list: std.ArrayList(u8) = .empty;
        for (v[0]) |n| {
            if (n != .ident) return cx.fail("keyword", .{});
            const tag = for (numeric_features) |m| {
                if (is(n.ident, m[0])) break m[1];
            } else return cx.fail("keyword", .{});
            try list.print(cx.arena, ".on(\"{s}\"), ", .{tag});
        }
        return set(cx, out, "font_features", try cx.print("&.{{ {s}}}", .{list.items}));
    }
    if (is(name, "font-feature-settings")) {
        if (v.len == 1 and v[0].len == 1 and v[0][0] == .ident and is(v[0][0].ident, "normal")) return set(cx, out, "font_features", "&.{}");
        var list: std.ArrayList(u8) = .empty;
        for (v) |group| {
            if (group.len < 1 or group.len > 2 or group[0] != .string or group[0].string.len != 4) return cx.fail("a four-letter feature tag", .{});
            const value: u16 = if (group.len == 1) 1 else switch (group[1]) {
                .num => |x| if (x.unit.len == 0 and x.v >= 0 and x.v <= 65535) @intFromFloat(x.v) else return cx.fail("a feature value", .{}),
                .ident => |x| if (is(x, "on")) 1 else if (is(x, "off")) 0 else return cx.fail("a feature value", .{}),
                else => return cx.fail("a feature value", .{}),
            };
            try list.print(cx.arena, ".{{ .tag = \"{s}\".*, .value = {d} }}, ", .{ group[0].string, value });
        }
        return set(cx, out, "font_features", try cx.print("&.{{ {s}}}", .{list.items}));
    }
    if (is(name, "text-align")) return set(cx, out, "text_align", try keyword(cx, v, &.{
        .{ "start", ".start" }, .{ "left", ".left" }, .{ "center", ".center" }, .{ "right", ".right" }, .{ "end", ".end" },
    }));
    if (is(name, "direction")) return set(cx, out, "direction", try keyword(cx, v, &.{ .{ "ltr", ".ltr" }, .{ "rtl", ".rtl" } }));
    if (is(name, "white-space")) return set(cx, out, "white_space", try keyword(cx, v, &.{
        .{ "normal", ".normal" }, .{ "nowrap", ".nowrap" }, .{ "pre", ".pre" }, .{ "pre-wrap", ".pre_wrap" }, .{ "pre-line", ".pre_line" },
    }));
    if (is(name, "object-fit")) return set(cx, out, "object_fit", try keyword(cx, v, &.{ .{ "fill", ".fill" }, .{ "contain", ".contain" }, .{ "cover", ".cover" }, .{ "none", ".none" }, .{ "scale-down", ".scale_down" } }));
    if (is(name, "object-position")) {
        if (v.len != 1 or v[0].len == 0 or v[0].len > 2) return cx.fail("object-position", .{});
        const x = try values.position(cx, v[0][0]);
        const y = if (v[0].len == 2) try values.position(cx, v[0][1]) else ".pct(50)";
        return set(cx, out, "object_position", try cx.print(".{{ {s}, {s} }}", .{ x, y }));
    }
    if (is(name, "text-overflow")) return set(cx, out, "text_overflow", try keyword(cx, v, &.{ .{ "clip", ".clip" }, .{ "ellipsis", ".ellipsis" } }));
    if (is(name, "-webkit-line-clamp") or is(name, "line-clamp")) return set(cx, out, "line_clamp", try values.num(cx, try values.plain(cx, try one(cx, v))));
    if (is(name, "text-transform")) return set(cx, out, "text_transform", try keyword(cx, v, &.{
        .{ "none", ".none" }, .{ "uppercase", ".uppercase" }, .{ "lowercase", ".lowercase" }, .{ "capitalize", ".capitalize" },
    }));
    if (is(name, "text-decoration") or is(name, "text-decoration-line")) {
        if (v.len != 1 or v[0].len == 0) return cx.fail("text decoration", .{});
        var has_under = false;
        var has_through = false;
        var has_over = false;
        var is_none = false;
        for (v[0]) |n| {
            if (n != .ident) return cx.fail("text decoration", .{});
            if (is(n.ident, "none")) {
                is_none = true;
            } else if (is(n.ident, "underline")) {
                has_under = true;
            } else if (is(n.ident, "line-through")) {
                has_through = true;
            } else if (is(n.ident, "overline")) {
                has_over = true;
            } else {
                return cx.fail("text decoration", .{});
            }
        }
        if (is_none and (has_under or has_through or has_over or v[0].len > 1)) return cx.fail("text decoration", .{});
        if (is_none) return set(cx, out, "text_decoration", ".none");
        return set(cx, out, "text_decoration", try cx.print(".{{ .under = {}, .through = {}, .over = {} }}", .{ has_under, has_through, has_over }));
    }
    if (is(name, "cursor")) return set(cx, out, "cursor", try keyword(cx, v, &.{
        .{ "default", ".default" },      .{ "auto", ".default" },          .{ "pointer", ".pointer" },       .{ "text", ".text" },
        .{ "move", ".move" },            .{ "grab", ".grab" },             .{ "grabbing", ".grabbing" },     .{ "not-allowed", ".not_allowed" },
        .{ "crosshair", ".crosshair" },  .{ "col-resize", ".col_resize" }, .{ "row-resize", ".row_resize" }, .{ "ew-resize", ".col_resize" },
        .{ "ns-resize", ".row_resize" },
    }));
    if (is(name, "pointer-events")) return set(cx, out, "pointer_events", try keyword(cx, v, &.{ .{ "none", "false" }, .{ "auto", "true" } }));
    if (is(name, "user-select") or is(name, "-webkit-user-select")) return set(cx, out, "user_select", try keyword(cx, v, &.{ .{ "none", "false" }, .{ "auto", "true" }, .{ "text", "true" } }));
    return cx.fail("property not supported", .{});
}

/// "flex-basis" as "flex_basis", at comptime.
fn under(comptime s: []const u8) []const u8 {
    comptime {
        var out: [s.len]u8 = undefined;
        for (s, 0..) |c, i| out[i] = if (c == '-') '_' else c;
        const final = out;
        return &final;
    }
}

fn under2(cx: *Ctx, s: []const u8) values.Error![]const u8 {
    const out = try cx.arena.dupe(u8, s);
    for (out) |*c| if (c.* == '-') {
        c.* = '_';
    };
    return out;
}

fn flex(cx: *Ctx, out: *std.ArrayList(Assign), v: Value) values.Error!void {
    if (v.len != 1) return cx.fail("flex", .{});
    const n = v[0];
    var grow: f32 = 0;
    var shrink: f32 = 1;
    var basis: []const u8 = ".auto";
    if (n.len == 1 and n[0] == .ident) {
        if (std.mem.eql(u8, n[0].ident, "none")) {
            shrink = 0;
        } else if (std.mem.eql(u8, n[0].ident, "auto")) {
            grow = 1;
        } else return cx.fail("flex keyword", .{});
    } else {
        var nums: usize = 0;
        for (n) |x| {
            if (x == .num and x.num.unit.len == 0 and nums < 2) {
                if (nums == 0) grow = x.num.v else shrink = x.num.v;
                nums += 1;
                // A lone number means `N 1 0%`.
                basis = ".pct(0)";
            } else {
                basis = try values.len(cx, x);
            }
        }
    }
    try set(cx, out, "flex_grow", try values.num(cx, grow));
    try set(cx, out, "flex_shrink", try values.num(cx, shrink));
    try set(cx, out, "flex_basis", basis);
}

fn borderStyle(ident: []const u8) ?[]const u8 {
    const styles = [_][2][]const u8{ .{ "solid", ".solid" }, .{ "dashed", ".dashed" }, .{ "dotted", ".dotted" }, .{ "double", ".double" } };
    for (styles) |st| if (std.mem.eql(u8, ident, st[0])) return st[1];
    return null;
}

fn border(cx: *Ctx, out: *std.ArrayList(Assign), v: Value, comptime which: []const []const u8) values.Error!void {
    if (v.len != 1) return cx.fail("border", .{});
    var width: f32 = 3;
    var none = false;
    var color: ?[]const u8 = null;
    var style: ?[]const u8 = null;
    for (v[0]) |x| {
        if (x == .ident and (std.mem.eql(u8, x.ident, "none") or std.mem.eql(u8, x.ident, "hidden"))) {
            none = true;
        } else if (x == .num) {
            width = try values.px(cx, x);
        } else if (x == .ident and borderStyle(x.ident) != null) {
            style = borderStyle(x.ident);
        } else {
            color = try values.colorRef(cx, x);
        }
    }
    if (none) width = 0;
    const w = try values.num(cx, width);
    inline for (which) |side| {
        try set(cx, out, "border.width." ++ side, w);
        if (color) |c| try set(cx, out, "border.color." ++ side, c);
        if (style) |st| try set(cx, out, "border.style." ++ side, st);
    }
}

fn tracks(cx: *Ctx, v: Value) values.Error![]const u8 {
    if (v.len != 1) return cx.fail("grid tracks", .{});
    var out: std.ArrayList([]const u8) = .empty;
    if (v[0].len == 1 and v[0][0] == .ident and std.mem.eql(u8, v[0][0].ident, "none")) return "&.{}";
    for (v[0]) |n| {
        if (n == .func and std.mem.eql(u8, n.func.name, "repeat")) {
            const a = n.func.args;
            if (a.len != 2 or a[0].len != 1 or a[0][0] != .num) return cx.fail("repeat() with auto-fill or auto-fit", .{});
            const count = a[0][0].num.v;
            if (!(count >= 1 and count <= 1000) or count != @floor(count)) return cx.fail("repeat() count of 1 to 1000", .{});
            const times: usize = @intFromFloat(count);
            for (0..times) |_| for (a[1]) |t| try out.append(cx.arena, try track(cx, t));
        } else {
            try out.append(cx.arena, try track(cx, n));
        }
    }
    return cx.print("&.{{ {s} }}", .{try std.mem.join(cx.arena, ", ", out.items)});
}

fn sizing(cx: *Ctx, n: Node) values.Error![]const u8 {
    if (n == .num and std.mem.eql(u8, n.num.unit, "fr")) return cx.print(".{{ .fr = {s} }}", .{try values.num(cx, n.num.v)});
    if (n == .ident) {
        if (std.mem.eql(u8, n.ident, "auto")) return ".auto";
        if (std.mem.eql(u8, n.ident, "min-content")) return ".min_content";
        if (std.mem.eql(u8, n.ident, "max-content")) return ".max_content";
    }
    return cx.print(".{{ .len = {s} }}", .{try values.len(cx, n)});
}

fn fitArg(cx: *Ctx, n: Node) values.Error!values.Node {
    if (n.func.args.len != 1 or n.func.args[0].len != 1) return cx.fail("fit-content()", .{});
    return n.func.args[0][0];
}

fn track(cx: *Ctx, n: Node) values.Error![]const u8 {
    if (n == .func and std.mem.eql(u8, n.func.name, "fit-content")) return cx.print(".{{ .fit_content = {s} }}", .{try values.len(cx, try fitArg(cx, n))});
    if (n == .func and std.mem.eql(u8, n.func.name, "minmax")) {
        const a = n.func.args;
        if (a.len != 2 or a[0].len != 1 or a[1].len != 1) return cx.fail("minmax()", .{});
        return cx.print(".{{ .minmax = .{{ .min = {s}, .max = {s} }} }}", .{ try sizing(cx, a[0][0]), try sizing(cx, a[1][0]) });
    }
    return sizing(cx, n);
}

fn place(cx: *Ctx, v: Value) values.Error![]const u8 {
    if (v.len != 1) return cx.fail("grid placement", .{});
    const n = v[0];
    var start: f32 = 0;
    var end: f32 = 0;
    var span: f32 = 1;
    var after_slash = false;
    var i: usize = 0;
    while (i < n.len) : (i += 1) {
        const x = n[i];
        if (x == .op and x.op == '/') {
            after_slash = true;
        } else if (x == .ident and std.mem.eql(u8, x.ident, "span") and i + 1 < n.len) {
            span = try values.plain(cx, n[i + 1]);
            i += 1;
        } else if (x == .ident and std.mem.eql(u8, x.ident, "auto")) {} else {
            const k = try values.plain(cx, x);
            if (after_slash) end = k else start = k;
        }
    }
    return cx.print(".{{ .start = {d}, .end = {d}, .span = {d} }}", .{ start, end, span });
}

fn transition(cx: *Ctx, v: Value) values.Error![]const u8 {
    if (v.len == 1 and v[0].len == 1 and v[0][0] == .ident and std.mem.eql(u8, v[0][0].ident, "none")) return "&.{}";
    // Each property, as the `Transition.Props` it sets.
    const props = [_]struct { []const u8, []const u8 }{
        .{ "background", ".{ .background = true }" },
        .{ "background-color", ".{ .background = true }" },
        .{ "border-color", ".{ .border = true }" },
        .{ "border", ".{ .border = true }" },
        .{ "color", ".{ .color = true }" },
        .{ "opacity", ".{ .opacity = true }" },
        .{ "visibility", ".{ .visibility = true }" },
        .{ "transform", ".{ .transform = true }" },
        .{ "box-shadow", ".{ .shadow = true }" },
        .{ "width", ".{ .width = true }" },
        .{ "height", ".{ .height = true }" },
        .{ "max-height", ".{ .height = true }" },
        .{ "left", ".{ .inset = true }" },
        .{ "top", ".{ .inset = true }" },
        .{ "right", ".{ .inset = true }" },
        .{ "bottom", ".{ .inset = true }" },
        .{ "inset", ".{ .inset = true }" },
        .{ "padding", ".{ .padding = true }" },
        .{ "margin", ".{ .margin = true }" },
        .{ "gap", ".{ .gap = true }" },
        .{ "border-radius", ".{ .radius = true }" },
        .{ "all", "all" },
        .{ "padding-top", ".{ .padding = true }" },
        .{ "padding-right", ".{ .padding = true }" },
        .{ "padding-bottom", ".{ .padding = true }" },
        .{ "padding-left", ".{ .padding = true }" },
        .{ "margin-top", ".{ .margin = true }" },
        .{ "margin-right", ".{ .margin = true }" },
        .{ "margin-bottom", ".{ .margin = true }" },
        .{ "margin-left", ".{ .margin = true }" },
        .{ "min-width", ".{ .width = true }" },
        .{ "max-width", ".{ .width = true }" },
        .{ "min-height", ".{ .height = true }" },
        .{ "row-gap", ".{ .gap = true }" },
        .{ "column-gap", ".{ .gap = true }" },
        .{ "stroke-dashoffset", ".{ .dash_offset = true }" },
        .{ "flex-grow", ".{ .flex_grow = true }" },
        .{ "flex-shrink", ".{ .flex_shrink = true }" },
        .{ "flex", ".{ .flex_grow = true, .flex_shrink = true }" },
        .{ "display", ".{ .display = true }" },
    };
    var out: std.ArrayList([]const u8) = .empty;
    var dropped: std.ArrayList([]const u8) = .empty;
    for (v) |g| {
        var prop: ?[]const u8 = null;
        var times: [2]?values.Lin = .{ null, null };
        var ease: ?[]const u8 = null;
        var discrete = false;
        for (g) |n| {
            if (n == .ident and std.mem.eql(u8, n.ident, "allow-discrete")) {
                discrete = true;
            } else if (n == .ident and std.mem.eql(u8, n.ident, "normal")) {} else if (values.isEasing(n) or cx.token(n, .ease) != null) {
                ease = try values.easeRef(cx, n);
            } else if (n == .ident and prop == null) {
                prop = n.ident;
            } else {
                const t = try values.lin(cx, n);
                if (times[0] == null) times[0] = t else times[1] = t;
            }
        }
        const p = prop orelse "all";
        // `display` moves only with `allow-discrete`, as in CSS.
        if (std.mem.eql(u8, p, "display") and !discrete) {
            try dropped.append(cx.arena, p);
            continue;
        }
        const field = for (props) |m| {
            if (std.mem.eql(u8, m[0], p)) break m[1];
        } else {
            try dropped.append(cx.arena, p);
            continue;
        };
        const dur = times[0] orelse return cx.fail("transition without a duration", .{});
        const delay = times[1] orelse values.Lin{};
        var s: std.ArrayList(u8) = .empty;
        const all = if (discrete) ".all_discrete" else ".all";
        try s.print(cx.arena, ".{{ .props = {s}", .{if (std.mem.eql(u8, field, "all")) all else field});
        try s.print(cx.arena, ", .ms = {s}", .{try values.num(cx, dur.ms)});
        if (delay.ms != 0) try s.print(cx.arena, ", .delay_ms = {s}", .{try values.num(cx, delay.ms)});
        if (delay.per_index_ms != 0) try s.print(cx.arena, ", .delay_per_index_ms = {s}", .{try values.num(cx, delay.per_index_ms)});
        if (ease) |e| try s.print(cx.arena, ", .ease = {s}", .{e});
        try s.print(cx.arena, " }}", .{});
        try out.append(cx.arena, s.items);
    }
    if (dropped.items.len > 0 and out.items.len == 0) return cx.fail("transition of {s}", .{try std.mem.join(cx.arena, ", ", dropped.items)});
    return cx.print("&.{{ {s} }}", .{try std.mem.join(cx.arena, ", ", out.items)});
}

/// A dash length: a number, or px, which SVG takes as the same user units.
fn dashLength(cx: *Ctx, n: Node) values.Error!f32 {
    if (n != .num or !(n.num.unit.len == 0 or std.mem.eql(u8, n.num.unit, "px"))) return cx.fail("dash length", .{});
    return n.num.v;
}

/// The `animation` shorthand: per comma group a keyframes name, a duration and a delay, an
/// easing, an iteration count, a direction and a fill mode, in any order.
fn animation(cx: *Ctx, v: Value) values.Error![]const u8 {
    if (v.len == 1 and v[0].len == 1 and v[0][0] == .ident and std.mem.eql(u8, v[0][0].ident, "none")) return "&.{}";
    const directions = [_][]const u8{ "normal", "reverse", "alternate", "alternate-reverse" };
    const fills = [_][]const u8{ "none", "forwards", "backwards", "both" };
    var out: std.ArrayList([]const u8) = .empty;
    for (v) |g| {
        var name: ?[]const u8 = null;
        var times: [2]?values.Lin = .{ null, null };
        var ease: ?[]const u8 = null;
        var iterations: ?[]const u8 = null;
        var direction: ?[]const u8 = null;
        var fill: ?[]const u8 = null;
        for (g) |n| {
            if (values.isEasing(n) or cx.token(n, .ease) != null) {
                ease = try values.easeRef(cx, n);
            } else if (n == .ident) {
                const id = n.ident;
                if (std.mem.eql(u8, id, "infinite")) {
                    iterations = "st.Animation.infinite";
                } else if (std.mem.eql(u8, id, "running")) {} else if (std.mem.eql(u8, id, "paused")) {
                    return cx.fail("paused animation", .{});
                } else if (direction == null and inList(&directions, id)) {
                    direction = id;
                } else if (fill == null and inList(&fills, id)) {
                    fill = id;
                } else if (name == null) {
                    name = id;
                } else return cx.fail("animation keyword {s}", .{id});
            } else if (n == .num and n.num.unit.len == 0) {
                iterations = try values.num(cx, n.num.v);
            } else {
                const t = try values.lin(cx, n);
                if (times[0] == null) times[0] = t else times[1] = t;
            }
        }
        const kf = name orelse return cx.fail("animation without a name", .{});
        const zig = (if (cx.keyframes) |k| k.get(kf) else null) orelse return cx.fail("no @keyframes {s}", .{kf});
        const dur = times[0] orelse return cx.fail("animation without a duration", .{});
        const delay = times[1] orelse values.Lin{};
        var s: std.ArrayList(u8) = .empty;
        try s.print(cx.arena, ".{{ .keyframes = &kf.{s}, .ms = {s}", .{ zig, try values.num(cx, dur.ms) });
        if (delay.ms != 0) try s.print(cx.arena, ", .delay_ms = {s}", .{try values.num(cx, delay.ms)});
        if (delay.per_index_ms != 0) try s.print(cx.arena, ", .delay_per_index_ms = {s}", .{try values.num(cx, delay.per_index_ms)});
        if (ease) |e| try s.print(cx.arena, ", .ease = {s}", .{e});
        if (iterations) |i| try s.print(cx.arena, ", .iterations = {s}", .{i});
        if (direction) |d| if (!std.mem.eql(u8, d, "normal")) try s.print(cx.arena, ", .direction = .{s}", .{try under2(cx, d)});
        if (fill) |f| if (!std.mem.eql(u8, f, "none")) try s.print(cx.arena, ", .fill = .{s}", .{f});
        try s.print(cx.arena, " }}", .{});
        try out.append(cx.arena, s.items);
    }
    return cx.print("&.{{ {s} }}", .{try std.mem.join(cx.arena, ", ", out.items)});
}

fn inList(list: []const []const u8, s: []const u8) bool {
    for (list) |x| if (std.mem.eql(u8, x, s)) return true;
    return false;
}

/// A CSS name as a Zig identifier: hyphens and dots become underscores, and a name Zig would
/// not take (a keyword, a leading digit) is quoted.
pub fn zigName(arena: std.mem.Allocator, s: []const u8) error{OutOfMemory}![]const u8 {
    const out = try arena.dupe(u8, s);
    for (out) |*c| if (c.* == '-' or c.* == '.') {
        c.* = '_';
    };
    if (std.zig.isValidId(out)) return out;
    return quoted(arena, out);
}

fn quoted(arena: std.mem.Allocator, s: []const u8) error{OutOfMemory}![]const u8 {
    return std.fmt.allocPrint(arena, "@\"{f}\"", .{std.zig.fmtString(s)});
}

const Space = enum { class, token, keyframes, variant, attr };

/// The Zig identifier of the CSS name `s`: `zigName`'s, or the name as it is, quoted, when
/// another has taken that, as `.foo_bar` may `.foo-bar`'s.
fn nameIn(g: *Gen, space: Space, s: []const u8) error{OutOfMemory}![]const u8 {
    const ids = g.ids.getPtr(space);
    if (ids.get(s)) |got| return got;
    var out = try zigName(g.arena, s);
    var n: u32 = 2;
    while (taken(ids.values(), out)) : (n += 1) {
        // A name that is an identifier already is the one taken: number it.
        out = if (std.zig.isValidId(s)) try std.fmt.allocPrint(g.arena, "{s}_{d}", .{ s, n }) else try quoted(g.arena, s);
    }
    try ids.put(g.arena, s, out);
    return out;
}

fn taken(names: []const []const u8, name: []const u8) bool {
    for (names) |n| if (std.mem.eql(u8, n, name)) return true;
    return false;
}

// Output.

pub fn write(g: *Gen, w: *std.Io.Writer) (std.Io.Writer.Error || error{OutOfMemory})!void {
    try w.print("//! Generated by tools/csszig from {s}. Do not edit: change the CSS and generate again.\n\n", .{try std.mem.join(g.arena, ", ", g.files.items)});
    try w.writeAll(
        \\const zui = @import("zui");
        \\const st = zui.style;
        \\const Style = zui.Style;
        \\const Color = zui.Color;
        \\
        \\
    );

    // Tokens.
    try w.writeAll("/// The custom properties, as theme tokens.\npub const tok = struct {\n");
    const kinds = [_]struct { TokenKind, []const u8 }{
        .{ .color, "ColorToken" }, .{ .len, "LenToken" },       .{ .ease, "EaseToken" },
        .{ .font, "FontToken" },   .{ .shadow, "ShadowToken" }, .{ .paint, "PaintToken" },
    };
    for (kinds) |k| for (g.order.get(k[0]).items, 0..) |name, i| {
        try w.print("    pub const {s}: st.{s} = @enumFromInt({d});\n", .{ g.tokens.get(name).?.name, k[1], i });
    };
    try w.writeAll("};\n\n");

    // Base values.
    const fields = [_]struct { TokenKind, []const u8, []const u8 }{
        .{ .color, "colors", ".transparent" }, .{ .len, "lengths", "0" },       .{ .ease, "easings", ".linear" },
        .{ .font, "fonts", "&.{}" },           .{ .shadow, "shadows", "&.{}" }, .{ .paint, "paints", "&.{}" },
    };
    try w.writeAll("/// Token values from the root class, before any variant.\nconst base: st.Theme = .{\n");
    for (fields) |f| {
        try w.print("    .{s} = &.{{\n", .{f[1]});
        for (g.order.get(f[0]).items) |name| {
            const val = g.base.get(name) orelse f[2];
            try w.print("        {s}, // {s}\n", .{ val, name });
        }
        try w.writeAll("    },\n");
    }
    if (g.base.get("--d")) |d| try w.print("    .density = {s},\n", .{d});
    try w.writeAll("};\n\n");

    // Variants.
    try w.writeAll("/// The token values root attribute rules set.\npub const variants = struct {\n");
    for (g.variants.items) |v| {
        try w.print("    pub const {s}: st.Theme.Overlay = .{{\n", .{v.name});
        for (fields) |f| {
            var any = false;
            for (v.sets.items) |s| {
                const t = g.tokens.get(s[0]).?;
                if (t.kind != f[0]) continue;
                if (!any) try w.print("        .{s} = &.{{\n", .{f[1]});
                any = true;
                try w.print("            .{{ tok.{s}, {s} }},\n", .{ t.name, s[1] });
            }
            if (any) try w.writeAll("        },\n");
        }
        for (v.sets.items) |s| if (g.tokens.get(s[0]).?.kind == .density) try w.print("        .density = {s},\n", .{s[1]});
        try w.writeAll("    };\n");
    }
    try w.writeAll("};\n\n");

    try g.writeCompose(w);

    try w.writeAll("/// The `@keyframes`, by name.\npub const kf = struct {\n");
    var ki = g.keyframes.iterator();
    while (ki.next()) |e| {
        try w.print("    pub const {s} = [_]zui.Keyframe{{\n", .{g.keyframe_names.get(e.key_ptr.*).?});
        for (e.value_ptr.*) |f| {
            try w.print("        .{{ .at = {d}, .style = .{{\n", .{f.at});
            try writeFields(g.arena, w, f.fields, 3);
            try w.writeAll("        } ");
            if (f.ease) |x| try w.print(", .ease = {s} ", .{x});
            try w.writeAll("},\n");
        }
        try w.writeAll("    };\n");
    }
    try w.writeAll("};\n\n");

    // Classes.
    try w.writeAll("/// One style per class or compound of classes (`.btn.sm` is `btn_sm`).\npub const cls = struct {\n");
    var it = g.classes.iterator();
    while (it.next()) |e| {
        const class = e.value_ptr;
        var empty = true;
        for (std.enums.values(State)) |s| {
            if (class.states.get(s).count() > 0) empty = false;
        }
        if (class.media.count() > 0 or class.starting.count() > 0) empty = false;
        if (empty) continue;
        try w.print("    pub const {s}: Style = .{{\n        .name = \"{f}\",\n", .{ try g.nameIn(.class, e.key_ptr.*), std.zig.fmtString(e.key_ptr.*) });
        try writeFields(g.arena, w, class.states.get(.base), 2);
        for (std.enums.values(State)[1..]) |s| {
            const f = class.states.get(s);
            if (f.count() == 0) continue;
            try w.print("        .{s} = &.{{\n", .{@tagName(s)});
            try writeFields(g.arena, w, f, 3);
            try w.writeAll("        },\n");
        }
        if (class.starting.count() > 0) {
            try w.writeAll("        .starting = &.{\n");
            try writeFields(g.arena, w, class.starting, 3);
            try w.writeAll("        },\n");
        }
        if (class.media.count() > 0) {
            try w.writeAll("        .media = &.{\n");
            var mi = class.media.iterator();
            while (mi.next()) |m| {
                try w.print("            .{{ {s}, .style = &.{{\n", .{m.key_ptr.*});
                try writeFields(g.arena, w, m.value_ptr.*, 4);
                try w.writeAll("            } },\n");
            }
            try w.writeAll("        },\n");
        }
        try w.writeAll("    };\n");
    }
    try w.writeAll("};\n");
}

/// Writes fields given by paths as nested struct literals: "padding.top" and "padding.left"
/// become `.padding = .{ .top = …, .left = … }`.
fn writeFields(arena: std.mem.Allocator, w: *std.Io.Writer, fields: Fields, depth: usize) (std.Io.Writer.Error || error{OutOfMemory})!void {
    var heads: std.StringArrayHashMapUnmanaged(Fields) = .empty;
    var it = fields.iterator();
    while (it.next()) |e| {
        const path = e.key_ptr.*;
        const dot = std.mem.indexOfScalar(u8, path, '.');
        const head = if (dot) |d| path[0..d] else path;
        const entry = try heads.getOrPut(arena, head);
        if (!entry.found_existing) entry.value_ptr.* = .empty;
        if (dot) |d| try entry.value_ptr.put(arena, path[d + 1 ..], e.value_ptr.*) else try entry.value_ptr.put(arena, "", e.value_ptr.*);
    }
    var hi = heads.iterator();
    while (hi.next()) |e| {
        try w.splatByteAll(' ', depth * 4);
        const sub = e.value_ptr.*;
        if (sub.count() == 1 and sub.contains("")) {
            try w.print(".{s} = {s},\n", .{ e.key_ptr.*, sub.get("").? });
        } else {
            try w.print(".{s} = .{{\n", .{e.key_ptr.*});
            try writeFields(arena, w, sub, depth + 1);
            try w.splatByteAll(' ', depth * 4);
            try w.writeAll("},\n");
        }
    }
}

fn writeCompose(g: *Gen, w: *std.Io.Writer) (std.Io.Writer.Error || error{OutOfMemory})!void {
    // The attributes and their values.
    var attrs: std.StringArrayHashMapUnmanaged(std.StringArrayHashMapUnmanaged(void)) = .empty;
    for (g.variants.items) |v| for (v.attrs) |a| {
        const e = try attrs.getOrPut(g.arena, a.name);
        if (!e.found_existing) e.value_ptr.* = .empty;
        try e.value_ptr.put(g.arena, a.value, {});
    };
    for (g.rooted.values()) |list| for (list.items) |r| for (r.attrs) |a| {
        const e = try attrs.getOrPut(g.arena, a.name);
        if (!e.found_existing) e.value_ptr.* = .empty;
        try e.value_ptr.put(g.arena, a.value, {});
    };
    try w.writeAll("/// The values each root attribute (`data-…`) takes in the variants.\npub const attr = struct {\n");
    var ai = attrs.iterator();
    while (ai.next()) |e| {
        try w.print("    pub const {s} = enum {{", .{try g.nameIn(.attr, e.key_ptr.*)});
        for (e.value_ptr.keys(), 0..) |val, i| try w.print("{s} {s}", .{ if (i > 0) "," else "", try enumName(g.arena, val) });
        try w.writeAll(" };\n");
    }
    try w.writeAll("};\n\n/// The root's attributes; null for one it does not have.\npub const Attrs = struct {\n");
    ai = attrs.iterator();
    while (ai.next()) |e| {
        const n = try g.nameIn(.attr, e.key_ptr.*);
        try w.print("    {s}: ?attr.{s} = null,\n", .{ n, n });
    }
    try w.writeAll("};\n\n");

    const kinds = [_]struct { TokenKind, []const u8, []const u8 }{
        .{ .color, "colors", "Color" },               .{ .len, "lengths", "f32" },
        .{ .ease, "easings", "zui.Easing" },          .{ .font, "fonts", "[]const []const u8" },
        .{ .shadow, "shadows", "[]const st.Shadow" }, .{ .paint, "paints", "[]const st.Paint" },
    };
    try w.writeAll("/// A theme's token values, composed from the base and the variants that apply.\npub const Composed = struct {\n");
    for (kinds) |k| try w.print("    {s}: [{d}]{s} = base.{s}[0..{d}].*,\n", .{ k[1], g.order.get(k[0]).items.len, k[2], k[1], g.order.get(k[0]).items.len });
    try w.writeAll("    density: f32 = base.density,\n\n    pub fn theme(self: *const Composed) st.Theme {\n        return .{\n");
    for (kinds) |k| try w.print("            .{s} = &self.{s},\n", .{ k[1], k[1] });
    try w.writeAll("            .density = self.density,\n        };\n    }\n\n");
    try w.writeAll("    pub fn apply(self: *Composed, o: *const st.Theme.Overlay) void {\n");
    for (kinds) |k| try w.print("        for (o.{s}) |e| self.{s}[@intFromEnum(e[0])] = e[1];\n", .{ k[1], k[1] });
    try w.writeAll("        if (o.density) |d| self.density = d;\n    }\n};\n\n");

    try w.writeAll(
        \\fn is(v: anytype, x: anytype) bool {
        \\    return if (v) |y| y == x else false;
        \\}
        \\
        \\/// The theme for a root with these attributes: the variants whose selectors match, applied
        \\/// in cascade order (fewer attributes first, then source order), then the tokens defined
        \\/// from others.
        \\pub fn compose(a: Attrs) Composed {
        \\    var c: Composed = .{};
        \\
    );
    const sorted = try g.arena.dupe(Variant, g.variants.items);
    std.sort.insertion(Variant, sorted, {}, struct {
        fn lt(_: void, x: Variant, y: Variant) bool {
            return if (x.attrs.len != y.attrs.len) x.attrs.len < y.attrs.len else x.order < y.order;
        }
    }.lt);
    for (sorted) |v| {
        if (v.sets.items.len == 0) continue;
        try w.writeAll("    if (");
        for (v.attrs, 0..) |a, i| try w.print("{s}is(a.{s}, attr.{s}.{s})", .{ if (i > 0) " and " else "", try g.nameIn(.attr, a.name), try g.nameIn(.attr, a.name), try enumName(g.arena, a.value) });
        try w.print(") c.apply(&variants.{s});\n", .{v.name});
    }
    var cx = g.ctx();
    for (g.derived.items) |d| {
        const t = g.tokens.get(d.name).?;
        const expr = formula(&cx, d.value[0][0]) catch {
            try g.note("", 0, d.name, cx.reason);
            continue;
        };
        try w.print("    c.lengths[@intFromEnum(tok.{s})] = {s};\n", .{ t.name, expr });
    }
    try w.writeAll("    return c;\n}\n\n/// The theme of a root without attributes.\npub const default = compose(.{});\n\n");

    try w.writeAll("/// Styles from rules for a class under root attributes (`.app[data-grid='on'] .bg-grid`),\n/// merged for a root with `a`; add them after the class's own style.\npub const rooted = struct {\n");
    var ri = g.rooted.iterator();
    while (ri.next()) |e| {
        const list = try g.arena.dupe(Rooted, e.value_ptr.items);
        std.sort.insertion(Rooted, list, {}, struct {
            fn lt(_: void, x: Rooted, y: Rooted) bool {
                return if (x.attrs.len != y.attrs.len) x.attrs.len < y.attrs.len else x.order < y.order;
            }
        }.lt);
        var any = false;
        for (list) |r| if (r.fields.count() > 0) {
            any = true;
        };
        if (!any) continue;
        try w.print("    pub fn {s}(a: Attrs) Style {{\n        var s: Style = .{{}};\n", .{try g.nameIn(.class, e.key_ptr.*)});
        var used = false;
        for (list) |r| {
            if (r.fields.count() == 0) continue;
            if (r.attrs.len == 0) {
                try w.writeAll("        {\n");
            } else {
                used = true;
                try w.writeAll("        if (");
                for (r.attrs, 0..) |at, i| try w.print("{s}is(a.{s}, attr.{s}.{s})", .{ if (i > 0) " and " else "", try g.nameIn(.attr, at.name), try g.nameIn(.attr, at.name), try enumName(g.arena, at.value) });
                try w.writeAll(") {\n");
            }
            try w.writeAll("            s.merge(comptime &Style{\n");
            try writeFields(g.arena, w, r.fields, 4);
            try w.writeAll("            });\n        }\n");
        }
        if (!used) try w.writeAll("        _ = a;\n");
        try w.writeAll("        return s;\n    }\n");
    }
    try w.writeAll("};\n\n");
}

fn enumName(arena: std.mem.Allocator, s: []const u8) error{OutOfMemory}![]const u8 {
    if (std.zig.isValidId(s)) return s;
    return quoted(arena, s);
}

/// A length token defined from others, as a Zig expression over the composed lengths.
fn formula(cx: *Ctx, n: Node) values.Error![]const u8 {
    switch (n) {
        .num => return values.num(cx, try values.px(cx, n)),
        .func => |f| {
            if (std.mem.eql(u8, f.name, "max") or std.mem.eql(u8, f.name, "min")) {
                if (f.args.len != 2 or f.args[0].len != 1 or f.args[1].len != 1) return cx.fail("max()/min() arguments", .{});
                return cx.print("@{s}({s}, {s})", .{ f.name, try formula(cx, f.args[0][0]), try formula(cx, f.args[1][0]) });
            }
            if (values.varName(n)) |name| {
                const t = cx.token(n, .len) orelse return cx.fail("{s} is not a length token", .{name});
                return cx.print("c.lengths[@intFromEnum(tok.{s})]", .{t.name});
            }
            if (std.mem.eql(u8, f.name, "calc") or f.name.len == 0) {
                if (f.args.len == 0) return cx.fail("empty calc()", .{});
                var out: std.ArrayList(u8) = .empty;
                try out.append(cx.arena, '(');
                for (f.args[0]) |x| {
                    if (x == .op) try out.print(cx.arena, " {c} ", .{x.op}) else try out.appendSlice(cx.arena, try formula(cx, x));
                }
                try out.append(cx.arena, ')');
                return out.items;
            }
            return cx.fail("{s}() in a token", .{f.name});
        },
        else => return cx.fail("token formula", .{}),
    }
}

pub fn writeReport(g: *Gen, w: *std.Io.Writer) std.Io.Writer.Error!void {
    try w.print("{d} declarations translated, {d} things not:\n\n", .{ g.translated, g.report.items.len });
    for (g.report.items) |e| {
        if (e.file.len > 0) try w.print("{s}:{d}: ", .{ e.file, e.line });
        try w.print("{s} -- {s}\n", .{ e.what, e.reason });
    }
}

test "media conditions" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    try std.testing.expectEqualStrings(".max_width = 1280", (try mediaCondition(a, "@media (max-width: 1280px)")).?);
    try std.testing.expectEqualStrings(".min_width = 600, .max_height = 900", (try mediaCondition(a, "@media (min-width: 600px) and (max-height: 900px)")).?);
    try std.testing.expectEqual(null, try mediaCondition(a, "@media (prefers-reduced-motion: reduce)"));
    try std.testing.expectEqual(null, try mediaCondition(a, "@supports (display: grid)"));
}

test "scrollbar parts become the class's scrollbar" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var g: Gen = try .init(arena.allocator(), "app");
    const sheet = try css.parse(arena.allocator(), "t.css",
        \\.app ::-webkit-scrollbar { width: 10px; height: 10px; }
        \\.app ::-webkit-scrollbar-thumb { background: #333; border-radius: 10px; border: 3px solid transparent; background-clip: padding-box; }
        \\.app ::-webkit-scrollbar-track { background: transparent; }
    );
    try g.addSheet(sheet);
    const f = g.classes.get("app").?.states.get(.base);
    try std.testing.expectEqualStrings("10", f.get("scrollbar.size").?);
    try std.testing.expectEqualStrings("3", f.get("scrollbar.thumb_inset").?);
    try std.testing.expectEqualStrings("10", f.get("scrollbar.thumb_radius").?);
    try std.testing.expectEqual(@as(usize, 0), g.report.items.len);
}

test "font-style, text-decoration, and rem translate cleanly" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var g: Gen = try .init(arena.allocator(), "app");
    const sheet = try css.parse(arena.allocator(), "u.css",
        \\.card { font-style: italic; text-decoration: underline line-through; padding-top: 1.5rem; }
        \\.plain { font-style: oblique; text-decoration: none; }
    );
    try g.addSheet(sheet);
    const card = g.classes.get("card").?.states.get(.base);
    try std.testing.expectEqualStrings(".italic", card.get("font_style").?);
    try std.testing.expectEqualStrings(".{ .under = true, .through = true, .over = false }", card.get("text_decoration").?);
    try std.testing.expectEqualStrings(".rem(1.5)", card.get("padding.top").?);
    const plain = g.classes.get("plain").?.states.get(.base);
    try std.testing.expectEqualStrings(".oblique", plain.get("font_style").?);
    try std.testing.expectEqualStrings(".none", plain.get("text_decoration").?);
    try std.testing.expectEqual(@as(usize, 0), g.report.items.len);
}

test "per-side border colors and border-color shorthand translate cleanly" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var g: Gen = try .init(arena.allocator(), "app");
    const sheet = try css.parse(arena.allocator(), "b.css",
        \\.edges { border-width: 2px; border-color: #111 #222; border-bottom-color: #333; }
        \\.top { border-top: 1px solid #444; }
    );
    try g.addSheet(sheet);
    const edges = g.classes.get("edges").?.states.get(.base);
    try std.testing.expectEqualStrings(".of(.hex(\"#111\"))", edges.get("border.color.top").?);
    try std.testing.expectEqualStrings(".of(.hex(\"#222\"))", edges.get("border.color.right").?);
    try std.testing.expectEqualStrings(".of(.hex(\"#333\"))", edges.get("border.color.bottom").?);
    try std.testing.expectEqualStrings(".of(.hex(\"#222\"))", edges.get("border.color.left").?);
    const top = g.classes.get("top").?.states.get(.base);
    try std.testing.expectEqualStrings("1", top.get("border.width.top").?);
    try std.testing.expectEqualStrings(".of(.hex(\"#444\"))", top.get("border.color.top").?);
    try std.testing.expectEqual(@as(?[]const u8, null), top.get("border.color.left"));
    try std.testing.expectEqual(@as(usize, 0), g.report.items.len);
}

test "keyframes and the animation shorthand translate, names known across sheets" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var g: Gen = try .init(a, "app");
    const uses = try css.parse(a, "a.css",
        \\.enter { animation: rise 0.42s ease-out both; }
        \\.spin { animation: spin-it 700ms linear infinite; }
        \\.strip { animation: rise 0.3s 2 alternate-reverse backwards; animation-delay: calc(var(--i) * 32ms); }
        \\.still { animation: none; }
    );
    const defs = try css.parse(a, "k.css",
        \\@keyframes rise { from { opacity: 0; transform: translateY(8px) } to { opacity: 1; transform: none } }
        \\@keyframes spin-it { 0%, 50% { opacity: 1; animation-timing-function: ease-in } to { transform: rotate(360deg) } }
    );
    try g.collectTokens(&.{ uses, defs });
    try g.addSheet(uses);
    try g.addSheet(defs);
    try std.testing.expectEqual(@as(usize, 0), g.report.items.len);
    const enter = g.classes.get("enter").?.states.get(.base);
    try std.testing.expectEqualStrings("&.{ .{ .keyframes = &kf.rise, .ms = 420, .ease = .{ .easing = .ease_out }, .fill = .both } }", enter.get("animation").?);
    try std.testing.expectEqualStrings("&.{ .{ .keyframes = &kf.spin_it, .ms = 700, .ease = .{ .easing = .linear }, .iterations = st.Animation.infinite } }", g.classes.get("spin").?.states.get(.base).get("animation").?);
    const strip = g.classes.get("strip").?.states.get(.base);
    try std.testing.expectEqualStrings("&.{ .{ .keyframes = &kf.rise, .ms = 300, .iterations = 2, .direction = .alternate_reverse, .fill = .backwards } }", strip.get("animation").?);
    try std.testing.expectEqualStrings("32", strip.get("animation_delay.per_index_ms").?);
    try std.testing.expectEqualStrings("&.{}", g.classes.get("still").?.states.get(.base).get("animation").?);

    const spin = g.keyframes.get("spin-it").?;
    try std.testing.expectEqual(@as(usize, 3), spin.len);
    try std.testing.expectEqual(@as(f32, 0.5), spin[1].at);
    try std.testing.expect(spin[0].ease != null);

    var buf: std.Io.Writer.Allocating = .init(a);
    try g.write(&buf.writer);
    try std.testing.expect(std.mem.indexOf(u8, buf.written(), "pub const rise = [_]zui.Keyframe{") != null);
}

test "stroke dashes translate, and their offset transitions" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var g: Gen = try .init(arena.allocator(), "app");
    const sheet = try css.parse(arena.allocator(), "d.css",
        \\.check { stroke-dasharray: 24; stroke-dashoffset: 0 }
        \\.ring { stroke-dasharray: 4 2px; transition: stroke-dashoffset 0.8s ease }
    );
    try g.addSheet(sheet);
    try std.testing.expectEqual(@as(usize, 0), g.report.items.len);
    const check = g.classes.get("check").?.states.get(.base);
    try std.testing.expectEqualStrings("&.{ 24 }", check.get("stroke_dasharray").?);
    try std.testing.expectEqualStrings("0", check.get("stroke_dashoffset").?);
    const ring = g.classes.get("ring").?.states.get(.base);
    try std.testing.expectEqualStrings("&.{ 4, 2 }", ring.get("stroke_dasharray").?);
    try std.testing.expectEqualStrings("&.{ .{ .props = .{ .dash_offset = true }, .ms = 800, .ease = .{ .easing = .ease } } }", ring.get("transition").?);
}

test "flex-grow and flex transition" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var g: Gen = try .init(arena.allocator(), "app");
    const sheet = try css.parse(arena.allocator(), "f.css",
        \\.strip { transition: flex-grow 0.55s ease, box-shadow 0.25s }
        \\.both { transition: flex 0.3s }
    );
    try g.addSheet(sheet);
    try std.testing.expectEqual(@as(usize, 0), g.report.items.len);
    const strip = g.classes.get("strip").?.states.get(.base);
    try std.testing.expectEqualStrings("&.{ .{ .props = .{ .flex_grow = true }, .ms = 550, .ease = .{ .easing = .ease } }, .{ .props = .{ .shadow = true }, .ms = 250 } }", strip.get("transition").?);
    const both = g.classes.get("both").?.states.get(.base);
    try std.testing.expectEqualStrings("&.{ .{ .props = .{ .flex_grow = true, .flex_shrink = true }, .ms = 300 } }", both.get("transition").?);
}

test "translate3d moves by its x and y; translateZ is only a hint" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var g: Gen = try .init(arena.allocator(), "app");
    const sheet = try css.parse(arena.allocator(), "t.css",
        \\.name { transform: translate3d(-50%, 0, 0) scale(0.62) rotate(180deg) }
        \\.hint { transform: translateZ(0) }
    );
    try g.addSheet(sheet);
    try std.testing.expectEqual(@as(usize, 0), g.report.items.len);
    try std.testing.expectEqualStrings(".{ .x = .pct(-50), .y = .zero, .sx = 0.62, .sy = 0.62, .deg = 180 }", g.classes.get("name").?.states.get(.base).get("transform").?);
    try std.testing.expectEqualStrings(".{ .x = .zero, .y = .zero, .sx = 1, .sy = 1, .deg = 0 }", g.classes.get("hint").?.states.get(.base).get("transform").?);
}

test "visibility, its transition, and transform-origin translate" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var g: Gen = try .init(arena.allocator(), "app");
    const sheet = try css.parse(arena.allocator(), "f.css",
        \\.menu { visibility: hidden; transform-origin: right top; transition: opacity 0.2s, visibility 0.2s }
        \\.tip { transform-origin: bottom }
        \\.at { transform-origin: 10px 25% }
    );
    try g.addSheet(sheet);
    try std.testing.expectEqual(@as(usize, 0), g.report.items.len);
    const menu = g.classes.get("menu").?.states.get(.base);
    try std.testing.expectEqualStrings(".hidden", menu.get("visibility").?);
    try std.testing.expectEqualStrings(".{ .pct(100), .pct(0) }", menu.get("transform_origin").?);
    try std.testing.expectEqualStrings("&.{ .{ .props = .{ .opacity = true }, .ms = 200 }, .{ .props = .{ .visibility = true }, .ms = 200 } }", menu.get("transition").?);
    try std.testing.expectEqualStrings(".{ .pct(50), .pct(100) }", g.classes.get("tip").?.states.get(.base).get("transform_origin").?);
    try std.testing.expectEqualStrings(".{ .px(10), .pct(25) }", g.classes.get("at").?.states.get(.base).get("transform_origin").?);
}

test "the CSS extras translate: sizes from content, ratios, border styles, text shadows, clip paths and starting styles" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var g: Gen = try .init(arena.allocator(), "app");
    const sheet = try css.parse(arena.allocator(), "x.css",
        \\.a { width: fit-content; max-width: fit-content(240px); min-height: min-content; aspect-ratio: 16 / 9 }
        \\.b { grid-template-columns: fit-content(100px) 1fr; aspect-ratio: auto 2; position: sticky }
        \\.c { border: 1px dashed red; border-style: solid dotted; border-left-style: double }
        \\.d { text-shadow: 0 1px 8px rgba(0, 0, 0, .18), 1px 1px red }
        \\.e { clip-path: circle(40% at left 30%) }
        \\.f { clip-path: polygon(50% 0, 100% 100%, 0 100%) }
        \\.g { clip-path: inset(4px 8px round 6px) }
        \\.h { clip-path: ellipse(closest-side 20px) }
        \\.toast { opacity: 1; transition: opacity .2s; writing-mode: vertical-rl }
        \\@starting-style { .toast { opacity: 0 } }
    );
    try g.addSheet(sheet);
    for (g.report.items) |r| std.debug.print("{s}: {s}\n", .{ r.what, r.reason });
    try std.testing.expectEqual(@as(usize, 0), g.report.items.len);
    const base = struct {
        fn of(gen: *Gen, name: []const u8) Fields {
            return gen.classes.get(name).?.states.get(.base);
        }
    }.of;
    try std.testing.expectEqualStrings(".fit_content", base(&g, "a").get("width").?);
    try std.testing.expectEqualStrings(".fitTo(.px(240))", base(&g, "a").get("max_width").?);
    try std.testing.expectEqualStrings(".min_content", base(&g, "a").get("min_height").?);
    try std.testing.expectEqualStrings("1.7777778", base(&g, "a").get("aspect_ratio").?);
    try std.testing.expectEqualStrings("&.{ .{ .fit_content = .px(100) }, .{ .fr = 1 } }", base(&g, "b").get("grid_template_columns").?);
    try std.testing.expectEqualStrings("2", base(&g, "b").get("aspect_ratio").?);
    try std.testing.expectEqualStrings(".dotted", base(&g, "c").get("border.style.right").?);
    try std.testing.expectEqualStrings(".solid", base(&g, "c").get("border.style.top").?);
    try std.testing.expectEqualStrings(".double", base(&g, "c").get("border.style.left").?);
    try std.testing.expect(std.mem.indexOf(u8, base(&g, "d").get("text_shadow").?, ".blur = 8") != null);
    try std.testing.expectEqualStrings(".{ .circle = .{ .r = .pct(40), .at = .{ .pct(0), .pct(30) } } }", base(&g, "e").get("clip_path").?);
    try std.testing.expectEqualStrings(".{ .polygon = &.{ .{ .pct(50), .zero }, .{ .pct(100), .pct(100) }, .{ .zero, .pct(100) } } }", base(&g, "f").get("clip_path").?);
    try std.testing.expectEqualStrings(".{ .inset = .{ .edges = .sides(.px(4), .px(8), .px(4), .px(8)), .radius = .all(.px(6)) } }", base(&g, "g").get("clip_path").?);
    try std.testing.expectEqualStrings(".{ .ellipse = .{ .r = .{ null, .px(20) }, .at = .{ .pct(50), .pct(50) } } }", base(&g, "h").get("clip_path").?);
    try std.testing.expectEqualStrings("0", g.classes.get("toast").?.starting.get("opacity").?);
    try std.testing.expectEqualStrings(".vertical_rl", base(&g, "toast").get("writing_mode").?);

    var buf: std.Io.Writer.Allocating = .init(arena.allocator());
    try g.write(&buf.writer);
    try std.testing.expect(std.mem.indexOf(u8, buf.written(), ".starting = &.{") != null);
}

test "box-sizing translates" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var g: Gen = try .init(arena.allocator(), "app");
    const sheet = try css.parse(arena.allocator(), "f.css",
        \\.a { box-sizing: content-box }
        \\.b { box-sizing: border-box }
    );
    try g.addSheet(sheet);
    try std.testing.expectEqual(@as(usize, 0), g.report.items.len);
    try std.testing.expectEqualStrings(".content_box", g.classes.get("a").?.states.get(.base).get("box_sizing").?);
    try std.testing.expectEqualStrings(".border_box", g.classes.get("b").?.states.get(.base).get("box_sizing").?);
}

test "display transitions only with allow-discrete" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var g: Gen = try .init(arena.allocator(), "app");
    const sheet = try css.parse(arena.allocator(), "f.css",
        \\.pop { transition: opacity 0.2s, display 0.2s allow-discrete }
        \\.all { transition: all 0.1s allow-discrete }
        \\.plain { transition: opacity 0.2s, display 0.2s }
    );
    try g.addSheet(sheet);
    try std.testing.expectEqualStrings("&.{ .{ .props = .{ .opacity = true }, .ms = 200 }, .{ .props = .{ .display = true }, .ms = 200 } }", g.classes.get("pop").?.states.get(.base).get("transition").?);
    try std.testing.expectEqualStrings("&.{ .{ .props = .all_discrete, .ms = 100 } }", g.classes.get("all").?.states.get(.base).get("transition").?);
    try std.testing.expectEqualStrings("&.{ .{ .props = .{ .opacity = true }, .ms = 200 } }", g.classes.get("plain").?.states.get(.base).get("transition").?);
}

test "names that differ in CSS stay apart, and quotes in them are escaped" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var g: Gen = try .init(arena.allocator(), "app");
    try std.testing.expectEqualStrings("foo_bar", try g.nameIn(.class, "foo-bar"));
    try std.testing.expectEqualStrings("foo_bar_2", try g.nameIn(.class, "foo_bar"));
    try std.testing.expectEqualStrings("@\"foo.bar\"", try g.nameIn(.class, "foo.bar"));
    try std.testing.expectEqualStrings("foo_bar", try g.nameIn(.class, "foo-bar"));
    try std.testing.expectEqualStrings("foo_bar", try g.nameIn(.token, "foo_bar"));
    try std.testing.expectEqualStrings("@\"a\\\"b\"", try g.nameIn(.class, "a\"b"));
    const sheet = try css.parse(arena.allocator(), "q.css",
        \\@layer x { .a::before { content: "}"; } }
        \\.card { font-family: 'My "Own" Font', serif; }
    );
    try g.addSheet(sheet);
    try std.testing.expectEqual(@as(usize, 1), g.classes.count());
    try std.testing.expectEqualStrings(".{ .stack = &.{ \"My \\\"Own\\\" Font\", \"serif\" } }", g.classes.get("card").?.states.get(.base).get("font").?);
}
