//! The CSS an SVG document styles itself with: `<style>` sheets and `style` attributes.
//! Selectors of tags, classes and ids, joined by descendant and child combinators, in
//! specificity order, `!important` last. Rules it cannot match exactly (attribute selectors,
//! pseudo-classes, sibling combinators) and at-rules are left out.

const std = @import("std");
const stableSort = @import("core").stableSort;

pub const Decl = struct {
    name: []const u8,
    value: []const u8,
    important: bool = false,
};

pub const Rule = struct {
    selector: Selector,
    decls: []const Decl,
    specificity: u32,
    order: u32,
};

/// Compounds from the leftmost to the subject, and the combinator before each after the first.
pub const Selector = struct {
    compounds: []const Compound,
    child: []const bool,
};

pub const Compound = struct {
    tag: ?[]const u8 = null,
    id: ?[]const u8 = null,
    classes: []const []const u8 = &.{},
};

/// What a selector is matched against: an element and its ancestors.
pub const Subject = struct {
    tag: []const u8,
    id: []const u8 = "",
    /// The `class` attribute, classes apart by spaces.
    classes: []const u8 = "",
    parent: ?*const Subject = null,
};

pub const Sheet = struct {
    rules: []const Rule = &.{},

    /// The declarations of the rules that match `s`, in the order they apply.
    pub fn matching(sheet: Sheet, arena: std.mem.Allocator, s: *const Subject) error{OutOfMemory}![]const Decl {
        var hits: std.ArrayList(*const Rule) = .empty;
        for (sheet.rules) |*r| if (matches(r.selector, s)) try hits.append(arena, r);
        stableSort(*const Rule, hits.items, struct {
            fn lt(_: void, a: *const Rule, b: *const Rule) bool {
                return if (a.specificity != b.specificity) a.specificity < b.specificity else a.order < b.order;
            }
        }.lt);
        var out: std.ArrayList(Decl) = .empty;
        for (hits.items) |r| try out.appendSlice(arena, r.decls);
        return out.items;
    }
};

/// Parses a style sheet; rules it does not support are dropped.
pub fn parseSheet(arena: std.mem.Allocator, src: []const u8) error{OutOfMemory}!Sheet {
    const text = try stripComments(arena, src);
    var rules: std.ArrayList(Rule) = .empty;
    var i: usize = 0;
    var order: u32 = 0;
    while (i < text.len) {
        while (i < text.len and std.ascii.isWhitespace(text[i])) i += 1;
        if (i >= text.len) break;
        if (text[i] == '@') {
            // An at-rule: to its `;`, or past its block.
            const semi = std.mem.indexOfScalarPos(u8, text, i, ';') orelse text.len;
            const brace = std.mem.indexOfScalarPos(u8, text, i, '{') orelse text.len;
            i = if (semi < brace) semi + 1 else skipBlock(text, brace);
            continue;
        }
        const open = std.mem.indexOfScalarPos(u8, text, i, '{') orelse break;
        const close = std.mem.indexOfScalarPos(u8, text, open, '}') orelse text.len;
        const prelude = text[i..open];
        const body = text[open + 1 .. @min(close, text.len)];
        i = @min(close + 1, text.len);
        const decls = try parseDecls(arena, body);
        if (decls.len == 0) continue;
        var list = std.mem.splitScalar(u8, prelude, ',');
        while (list.next()) |raw| {
            const sel = try parseSelector(arena, std.mem.trim(u8, raw, " \t\r\n")) orelse continue;
            try rules.append(arena, .{ .selector = sel, .decls = decls, .specificity = specificity(sel), .order = order });
            order += 1;
        }
    }
    return .{ .rules = rules.items };
}

/// `name: value; …`, as a rule's body or a `style` attribute holds them.
pub fn parseDecls(arena: std.mem.Allocator, body: []const u8) error{OutOfMemory}![]const Decl {
    var out: std.ArrayList(Decl) = .empty;
    var it = std.mem.splitScalar(u8, body, ';');
    while (it.next()) |raw| {
        const colon = std.mem.indexOfScalar(u8, raw, ':') orelse continue;
        const name = std.mem.trim(u8, raw[0..colon], " \t\r\n");
        var value = std.mem.trim(u8, raw[colon + 1 ..], " \t\r\n");
        var important = false;
        if (std.mem.lastIndexOfScalar(u8, value, '!')) |bang| if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, value[bang + 1 ..], " "), "important")) {
            important = true;
            value = std.mem.trimEnd(u8, value[0..bang], " \t");
        };
        if (name.len == 0 or value.len == 0) continue;
        const lower = try arena.dupe(u8, name);
        _ = std.ascii.lowerString(lower, name);
        try out.append(arena, .{ .name = lower, .value = value, .important = important });
    }
    return out.items;
}

fn stripComments(arena: std.mem.Allocator, s: []const u8) error{OutOfMemory}![]const u8 {
    if (std.mem.indexOf(u8, s, "/*") == null) return s;
    var out: std.ArrayList(u8) = .empty;
    var i: usize = 0;
    while (std.mem.indexOfPos(u8, s, i, "/*")) |start| {
        try out.appendSlice(arena, s[i..start]);
        i = if (std.mem.indexOfPos(u8, s, start + 2, "*/")) |e| e + 2 else s.len;
    }
    try out.appendSlice(arena, s[i..]);
    return out.items;
}

/// Past the block opening at `open`, nested blocks and all.
fn skipBlock(s: []const u8, open: usize) usize {
    var depth: usize = 0;
    var i = open;
    while (i < s.len) : (i += 1) switch (s[i]) {
        '{' => depth += 1,
        '}' => {
            depth -= 1;
            if (depth == 0) return i + 1;
        },
        else => {},
    };
    return s.len;
}

fn parseSelector(arena: std.mem.Allocator, s: []const u8) error{OutOfMemory}!?Selector {
    if (s.len == 0) return null;
    var compounds: std.ArrayList(Compound) = .empty;
    var child: std.ArrayList(bool) = .empty;
    var i: usize = 0;
    var next_child = false;
    while (i < s.len) {
        if (std.ascii.isWhitespace(s[i])) {
            i += 1;
            continue;
        }
        if (s[i] == '>') {
            next_child = true;
            i += 1;
            continue;
        }
        if (s[i] == '+' or s[i] == '~' or s[i] == '[' or s[i] == ':') return null;
        var c: Compound = .{};
        var classes: std.ArrayList([]const u8) = .empty;
        while (i < s.len and !std.ascii.isWhitespace(s[i]) and s[i] != '>') {
            const kind = s[i];
            if (kind == '[' or kind == ':' or kind == '+' or kind == '~') return null;
            const at = if (kind == '.' or kind == '#') i + 1 else i;
            var end = at;
            while (end < s.len and (std.ascii.isAlphanumeric(s[end]) or s[end] == '-' or s[end] == '_' or s[end] == '*' or s[end] >= 0x80)) end += 1;
            if (end == at) return null;
            const name = s[at..end];
            switch (kind) {
                '.' => try classes.append(arena, name),
                '#' => c.id = name,
                else => if (!std.mem.eql(u8, name, "*")) {
                    c.tag = name;
                },
            }
            i = end;
        }
        c.classes = classes.items;
        if (compounds.items.len > 0) try child.append(arena, next_child);
        next_child = false;
        try compounds.append(arena, c);
    }
    if (compounds.items.len == 0) return null;
    return .{ .compounds = compounds.items, .child = child.items };
}

fn specificity(sel: Selector) u32 {
    var n: u32 = 0;
    for (sel.compounds) |c| {
        if (c.id != null) n +|= 10_000;
        n +|= std.math.lossyCast(u32, c.classes.len) *| 100;
        if (c.tag != null) n +|= 1;
    }
    return n;
}

fn hasClass(list: []const u8, name: []const u8) bool {
    var it = std.mem.tokenizeAny(u8, list, " \t\r\n");
    while (it.next()) |c| if (std.mem.eql(u8, c, name)) return true;
    return false;
}

fn compoundMatches(c: Compound, s: *const Subject) bool {
    if (c.tag) |t| if (!std.mem.eql(u8, t, s.tag)) return false;
    if (c.id) |id| if (!std.mem.eql(u8, id, s.id)) return false;
    for (c.classes) |cl| if (!hasClass(s.classes, cl)) return false;
    return true;
}

pub fn matches(sel: Selector, s: *const Subject) bool {
    const n = sel.compounds.len;
    if (!compoundMatches(sel.compounds[n - 1], s)) return false;
    // Backtracking over ancestors is bounded: a selector of many descendant parts over a
    // deep tree would otherwise take exponential time.
    var budget: u32 = 4096;
    return matchUp(sel, n - 1, s, &budget);
}

/// Whether the compounds before `k` match up the ancestors of `s`, which matched `k`.
fn matchUp(sel: Selector, k: usize, s: *const Subject, budget: *u32) bool {
    if (k == 0) return true;
    if (budget.* == 0) return false;
    budget.* -= 1;
    const want = sel.compounds[k - 1];
    if (sel.child[k - 1]) {
        const p = s.parent orelse return false;
        return compoundMatches(want, p) and matchUp(sel, k - 1, p, budget);
    }
    var p = s.parent;
    while (p) |a| : (p = a.parent) {
        if (budget.* == 0) return false;
        if (compoundMatches(want, a) and matchUp(sel, k - 1, a, budget)) return true;
    }
    return false;
}

const testing = std.testing;

test "rules match by tag, class, id and ancestry, in specificity order" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const sheet = try parseSheet(a,
        \\/* a comment */ @keyframes spin { from { x: 1 } to { x: 2 } }
        \\#m .node rect, #m .node circle { fill: #ECECFF; stroke: #9370DB }
        \\#m .node > rect { stroke-width: 2px }
        \\rect { fill: red !important; opacity: 0.5 }
        \\#m a:hover rect { fill: blue }
        \\#m [x] { fill: blue }
    );
    try testing.expectEqual(@as(usize, 4), sheet.rules.len);
    const root: Subject = .{ .tag = "svg", .id = "m" };
    const node: Subject = .{ .tag = "g", .classes = "node default", .parent = &root };
    const rect: Subject = .{ .tag = "rect", .parent = &node };
    const decls = try sheet.matching(a, &rect);
    // rect (1), then `#m .node rect` (10101), then `#m .node > rect` (10101, later).
    try testing.expectEqualStrings("fill", decls[0].name);
    try testing.expect(decls[0].important);
    try testing.expectEqualStrings("#ECECFF", decls[2].value);
    try testing.expectEqualStrings("2px", decls[4].value);

    const loose: Subject = .{ .tag = "rect", .parent = &root };
    try testing.expectEqual(@as(usize, 2), (try sheet.matching(a, &loose)).len);
}
