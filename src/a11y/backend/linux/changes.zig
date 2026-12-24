//! What a reader is told when a window's tree becomes another: AT-SPI's events, in the order
//! they are to be sent.

const std = @import("std");
const Tree = @import("../../Tree.zig");
const meaning = @import("meaning.zig");
const Node = Tree.Node;
const State = meaning.State;
const Text = meaning.Text;

const Allocator = std.mem.Allocator;

pub const Event = struct {
    /// The node it is about.
    node: u64,
    what: What,
    detail: []const u8 = "",
    a: i32 = 0,
    b: i32 = 0,
    with: With = .none,

    /// The events' names, all in `org.a11y.atspi.Event.Object`.
    pub const What = enum { ChildrenChanged, PropertyChange, StateChanged, SelectionChanged, TextChanged, TextCaretMoved, TextSelectionChanged, Announcement };
    pub const With = union(enum) { none, text: []const u8, number: f64, node: u64 };
};

/// A tree, and whether its window is the one being used.
pub const Shown = struct { tree: *const Tree, active: bool };

/// Everything lives as long as `a` and both trees.
pub fn between(a: Allocator, old: Shown, new: Shown) error{OutOfMemory}![]const Event {
    var out: std.ArrayList(Event) = .empty;
    for (old.tree.nodes.items) |*n| {
        if (n.role == .text_run or new.tree.get(n.id) != null or new.tree.get(n.parent) == null) continue;
        try out.append(a, .{ .node = n.parent, .what = .ChildrenChanged, .detail = "remove", .a = indexOf(old.tree, n), .with = .{ .node = n.id } });
    }
    for (new.tree.nodes.items) |*n| {
        if (n.role == .text_run or old.tree.get(n.id) != null or old.tree.get(n.parent) == null) continue;
        try out.append(a, .{ .node = n.parent, .what = .ChildrenChanged, .detail = "add", .a = indexOf(new.tree, n), .with = .{ .node = n.id } });
    }
    var focused: ?u64 = null;
    for (new.tree.nodes.items) |*n| {
        if (n.role == .text_run) continue;
        const was = old.tree.get(n.id) orelse {
            if (n.live != .off) try announce(a, &out, new.tree, n, "");
            if (meaning.states(new.tree, n, new.active).contains(.focused)) focused = n.id;
            continue;
        };
        if (!std.mem.eql(u8, was.name, n.name)) try out.append(a, .{ .node = n.id, .what = .PropertyChange, .detail = "accessible-name", .with = .{ .text = n.name } });
        if (!std.mem.eql(u8, was.description, n.description)) try out.append(a, .{ .node = n.id, .what = .PropertyChange, .detail = "accessible-description", .with = .{ .text = n.description } });
        if (n.range) |r| if (was.range == null or was.range.?.value != r.value) try out.append(a, .{ .node = n.id, .what = .PropertyChange, .detail = "accessible-value", .with = .{ .number = r.value } });
        const before = meaning.states(old.tree, was, old.active);
        const now = meaning.states(new.tree, n, new.active);
        var each = before.xorWith(now).iterator();
        while (each.next()) |s| {
            // Last, when all else it may read is known.
            if (s == .focused and now.contains(s)) {
                focused = n.id;
                continue;
            }
            try out.append(a, .{ .node = n.id, .what = .StateChanged, .detail = s.name(), .a = @intFromBool(now.contains(s)) });
            if (s == .selected and now.contains(s)) try out.append(a, .{ .node = n.parent, .what = .SelectionChanged });
        }
        if (meaning.has(n, .Text) and meaning.has(was, .Text)) try edits(a, &out, old.tree, was, new.tree, n);
        if (n.live != .off) try announce(a, &out, new.tree, n, try words(a, old.tree, was));
    }
    if (focused) |id| try out.append(a, .{ .node = id, .what = .StateChanged, .detail = State.focused.name(), .a = 1 });
    return out.items;
}

/// Where it is among what its parent holds, or -1.
pub fn indexOf(tree: *const Tree, n: *const Node) i32 {
    const parent = tree.get(n.parent) orelse return -1;
    var i: i32 = 0;
    for (parent.children) |id| {
        if (id == n.id) return i;
        if (tree.get(id)) |c| i += @intFromBool(c.role != .text_run);
    }
    return -1;
}

fn edits(a: Allocator, out: *std.ArrayList(Event), old: *const Tree, was: *const Node, new: *const Tree, n: *const Node) error{OutOfMemory}!void {
    const from: Text = try .of(a, old, was);
    const to: Text = try .of(a, new, n);
    // Another part of a very long text is no edit.
    if (from.base == to.base and !std.mem.eql(u8, from.s, to.s)) {
        const least = @min(from.s.len, to.s.len);
        var head: usize = 0;
        while (head < least and from.s[head] == to.s[head]) head += 1;
        while (head > 0 and (cuts(from.s, head) or cuts(to.s, head))) head -= 1;
        var tail: usize = 0;
        while (tail < least - head and from.s[from.s.len - 1 - tail] == to.s[to.s.len - 1 - tail]) tail += 1;
        while (tail > 0 and (cuts(from.s, from.s.len - tail) or cuts(to.s, to.s.len - tail))) tail -= 1;
        const at: i32 = @intCast(to.charAt(@intCast(head)));
        for ([_]struct { []const u8, []const u8 }{ .{ "delete", from.s[head .. from.s.len - tail] }, .{ "insert", to.s[head .. to.s.len - tail] } }) |e| {
            if (e[1].len == 0) continue;
            const part: Text = .{ .s = e[1] };
            try out.append(a, .{ .node = n.id, .what = .TextChanged, .detail = e[0], .a = at, .b = @intCast(part.count()), .with = .{ .text = e[1] } });
        }
    }
    const sel = n.selection orelse return;
    const caret = to.place(new, sel.focus);
    const anchor = to.place(new, sel.anchor);
    const had = was.selection orelse return;
    const caret_was = from.place(old, had.focus);
    const anchor_was = from.place(old, had.anchor);
    if (caret != caret_was) try out.append(a, .{ .node = n.id, .what = .TextCaretMoved, .a = @intCast(caret) });
    const any = caret != anchor;
    if ((any or caret_was != anchor_was) and (caret != caret_was or anchor != anchor_was)) try out.append(a, .{ .node = n.id, .what = .TextSelectionChanged });
}

/// Whether byte `i` is inside a character.
fn cuts(s: []const u8, i: usize) bool {
    return i < s.len and s[i] & 0xC0 == 0x80;
}

fn announce(a: Allocator, out: *std.ArrayList(Event), tree: *const Tree, n: *const Node, was: []const u8) error{OutOfMemory}!void {
    const now = try words(a, tree, n);
    if (now.len == 0 or std.mem.eql(u8, was, now)) return;
    try out.append(a, .{ .node = n.id, .what = .Announcement, .a = if (n.live == .assertive) 2 else 1, .with = .{ .text = now } });
}

/// A live node's name, else the names of what is in it.
fn words(a: Allocator, tree: *const Tree, n: *const Node) error{OutOfMemory}![]const u8 {
    if (n.name.len > 0) return n.name;
    var out: std.ArrayList(u8) = .empty;
    for (n.children) |id| {
        const c = tree.get(id) orelse continue;
        // What can be done about it is not what it says.
        if (c.role == .text_run or c.can.click) continue;
        const s = try words(a, tree, c);
        if (s.len == 0) continue;
        if (out.items.len > 0) try out.append(a, ' ');
        try out.appendSlice(a, s);
    }
    return out.items;
}

const testing = std.testing;

/// A tree of these nodes, each naming its parent; the first is the window.
pub fn treeOf(nodes: []const Node) !Tree {
    var t: Tree = .init(testing.allocator);
    errdefer t.deinit();
    const a = t.arena.allocator();
    for (nodes) |n| {
        var kids: std.ArrayList(u64) = .empty;
        for (nodes) |c| if (c.parent == n.id) try kids.append(a, c.id);
        var own = n;
        own.children = kids.items;
        try t.nodes.append(a, own);
        try t.by_id.put(a, n.id, @intCast(t.nodes.items.len - 1));
    }
    return t;
}

fn expectEvents(want: []const u8, old: Shown, new: Shown) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var out: std.Io.Writer.Allocating = .init(arena.allocator());
    for (try between(arena.allocator(), old, new)) |e| {
        try out.writer.print("{d} {t} {s} {d} {d}", .{ e.node, e.what, e.detail, e.a, e.b });
        switch (e.with) {
            .none => {},
            .text => |s| try out.writer.print(" \"{s}\"", .{s}),
            inline .number, .node => |v| try out.writer.print(" {d}", .{v}),
        }
        try out.writer.writeByte('\n');
    }
    try testing.expectEqualStrings(want, out.written());
}

test "what comes, goes and changes is told once, and focus last" {
    const window: Node = .{ .id = 1, .role = .window };
    var old = try treeOf(&.{
        window,
        .{ .id = 2, .role = .{ .element = .checkbox }, .parent = 1, .name = "Wrap", .toggled = .off, .can = .{ .focus = true, .click = true } },
        .{ .id = 3, .role = .{ .element = .group }, .parent = 1 },
        .{ .id = 4, .role = .{ .element = .button }, .parent = 3, .name = "Gone" },
        .{ .id = 5, .role = .{ .element = .slider }, .parent = 1, .range = .{ .value = 1 } },
    });
    defer old.deinit();
    old.focus = 2;
    var new = try treeOf(&.{
        window,
        .{ .id = 2, .role = .{ .element = .checkbox }, .parent = 1, .name = "Wrap lines", .toggled = .on, .can = .{ .focus = true, .click = true } },
        .{ .id = 5, .role = .{ .element = .slider }, .parent = 1, .range = .{ .value = 2.5 }, .can = .{ .focus = true } },
        .{ .id = 6, .role = .{ .element = .status }, .parent = 1, .live = .polite },
        .{ .id = 7, .role = .{ .element = .label }, .parent = 6, .name = "Saved" },
        .{ .id = 8, .role = .{ .element = .button }, .parent = 6, .name = "Undo", .can = .{ .click = true } },
    });
    defer new.deinit();
    new.focus = 5;
    try expectEvents(
        \\1 ChildrenChanged remove 1 0 3
        \\1 ChildrenChanged add 2 0 6
        \\2 PropertyChange accessible-name 0 0 "Wrap lines"
        \\2 StateChanged checked 1 0
        \\2 StateChanged focused 0 0
        \\5 PropertyChange accessible-value 0 0 2.5
        \\5 StateChanged focusable 1 0
        \\6 Announcement  1 0 "Saved"
        \\5 StateChanged focused 1 0
        \\
    , .{ .tree = &old, .active = true }, .{ .tree = &new, .active = true });
    try expectEvents("", .{ .tree = &new, .active = true }, .{ .tree = &new, .active = true });
    // A window left has no focus in it, and has it again when it is come back to.
    try expectEvents("1 StateChanged active 0 0\n5 StateChanged focused 0 0\n", .{ .tree = &new, .active = true }, .{ .tree = &new, .active = false });
}

test "an edit is told as the characters taken out and put in" {
    const Field = struct {
        fn of(s: []const u8, anchor: u32, caret: u32) !Tree {
            var t = try treeOf(&.{
                .{ .id = 1, .role = .window },
                .{ .id = 2, .role = .{ .element = .text_input }, .parent = 1, .value = s, .can = .{ .set_text = true } },
                .{ .id = 3, .role = .{ .text_run = .{ .start = 0, .lengths = &.{}, .words = &.{} } }, .parent = 2, .value = s },
            });
            const a = t.arena.allocator();
            var lengths: std.ArrayList(u8) = .empty;
            var it = (try std.unicode.Utf8View.init(s)).iterator();
            while (it.nextCodepointSlice()) |c| try lengths.append(a, @intCast(c.len));
            t.nodes.items[2].role.text_run.lengths = lengths.items;
            t.nodes.items[1].selection = .{ .anchor = .{ .run = 3, .index = anchor }, .focus = .{ .run = 3, .index = caret } };
            return t;
        }
    };
    var one = try Field.of("kůň", 3, 3);
    defer one.deinit();
    var two = try Field.of("kúň!", 4, 4);
    defer two.deinit();
    var three = try Field.of("kúň!", 0, 4);
    defer three.deinit();
    // `ů` and `ú` begin with the same byte.
    try expectEvents(
        \\2 TextChanged delete 1 2 "ůň"
        \\2 TextChanged insert 1 3 "úň!"
        \\2 TextCaretMoved  4 0
        \\
    , .{ .tree = &one, .active = true }, .{ .tree = &two, .active = true });
    try expectEvents("2 TextSelectionChanged  0 0\n", .{ .tree = &two, .active = true }, .{ .tree = &three, .active = true });
}
