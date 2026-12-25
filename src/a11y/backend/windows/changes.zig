//! What readers are told when a window's tree becomes another, in the order they are told it.

const std = @import("std");
const Tree = @import("../../Tree.zig");
const Text = @import("../../Text.zig");
const meaning = @import("meaning.zig");
const Node = Tree.Node;

const Allocator = std.mem.Allocator;

pub const Event = struct {
    /// The node it is about, which the new tree has.
    node: u64,
    what: What,

    pub const What = union(enum) {
        /// What is in it is other than it was.
        children,
        property: struct { id: meaning.Property, was: meaning.Value, now: meaning.Value },
        selected,
        text,
        caret,
        /// It has something new to say.
        live,
        focus,
    };
};

/// A tree, and whether its window is the one being used.
pub const Shown = struct { tree: *const Tree, active: bool };

const watched = [_]meaning.Property{ .name, .help_text, .is_enabled, .item_status, .value, .range_value, .expand_state, .is_selected, .toggle_state, .is_data_valid_for_form };

/// Everything lives as long as `a` and both trees.
pub fn between(a: Allocator, old: Shown, new: Shown) error{OutOfMemory}![]const Event {
    var out: std.ArrayList(Event) = .empty;
    for (new.tree.nodes.items) |*n| {
        if (n.role == .text_run) continue;
        const was = old.tree.get(n.id) orelse {
            if (n.live != .off and (try new.tree.said(a, n)).len > 0) try out.append(a, .{ .node = n.id, .what = .live });
            continue;
        };
        if (!std.mem.eql(u64, try meaning.parts(a, old.tree, was), try meaning.parts(a, new.tree, n))) try out.append(a, .{ .node = n.id, .what = .children });
        for (watched) |id| {
            const before = try meaning.property(a, old.tree, was, old.active, id);
            const now = try meaning.property(a, new.tree, n, new.active, id);
            if (before.eql(now)) continue;
            // Its text tells it; some readers would say both.
            if (id == .range_value and n.value.len > 0 and !std.mem.eql(u8, was.value, n.value)) continue;
            try out.append(a, .{ .node = n.id, .what = .{ .property = .{ .id = id, .was = before, .now = now } } });
            if (id == .is_selected and now.eql(.{ .boolean = true })) try out.append(a, .{ .node = n.id, .what = .selected });
            if (id == .name and n.live != .off and now.text.len > 0) try out.append(a, .{ .node = n.id, .what = .live });
        }
        if (n.selection == null or was.selection == null) continue;
        const from: Text = try .of(a, old.tree, was);
        const to: Text = try .of(a, new.tree, n);
        // Another part of a very long text is no edit.
        if (from.base == to.base and !std.mem.eql(u8, from.s, to.s)) try out.append(a, .{ .node = n.id, .what = .text });
        if (!std.meta.eql(ends(old.tree, was), ends(new.tree, n))) try out.append(a, .{ .node = n.id, .what = .caret });
    }
    // Last, when all else a reader may ask of it is known.
    const id = new.tree.reading();
    if (new.active and id != Tree.window_id and (!old.active or old.tree.reading() != id)) try out.append(a, .{ .node = id, .what = .focus });
    return out.items;
}

fn ends(tree: *const Tree, n: *const Node) [2]?u32 {
    const s = n.selection orelse return .{ null, null };
    return .{ tree.byteAt(s.anchor), tree.byteAt(s.focus) };
}

const testing = std.testing;

fn expectEvents(want: []const u8, old: Shown, new: Shown) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var out: std.Io.Writer.Allocating = .init(arena.allocator());
    for (try between(arena.allocator(), old, new)) |e| {
        try out.writer.print("{d} {t}", .{ e.node, e.what });
        if (e.what == .property) {
            try out.writer.print(" {t}", .{e.what.property.id});
            switch (e.what.property.now) {
                .none => {},
                .text => |s| try out.writer.print(" \"{s}\"", .{s}),
                inline else => |v| try out.writer.print(" {any}", .{v}),
            }
        }
        try out.writer.writeByte('\n');
    }
    try testing.expectEqualStrings(want, out.written());
}

test "what changes is told once, and focus last" {
    const window: Node = .{ .id = 1, .role = .window };
    var old: Tree = try .of(&.{
        window,
        .{ .id = 2, .role = .{ .element = .checkbox }, .parent = 1, .name = "Wrap", .toggled = .off, .can = .{ .focus = true, .click = true } },
        .{ .id = 3, .role = .{ .element = .group }, .parent = 1 },
        .{ .id = 5, .role = .{ .element = .slider }, .parent = 1, .range = .{ .value = 1 } },
    });
    defer old.deinit();
    old.focus = 2;
    var new: Tree = try .of(&.{
        window,
        .{ .id = 2, .role = .{ .element = .checkbox }, .parent = 1, .name = "Wrap lines", .toggled = .on, .can = .{ .focus = true, .click = true } },
        .{ .id = 5, .role = .{ .element = .slider }, .parent = 1, .range = .{ .value = 2.5 }, .can = .{ .focus = true } },
        .{ .id = 6, .role = .{ .element = .status }, .parent = 1, .live = .polite },
        .{ .id = 7, .role = .{ .element = .label }, .parent = 6, .name = "Saved" },
    });
    defer new.deinit();
    new.focus = 5;
    try expectEvents(
        \\1 children
        \\2 property name "Wrap lines"
        \\2 property toggle_state 1
        \\5 property range_value 2.5
        \\6 live
        \\5 focus
        \\
    , .{ .tree = &old, .active = true }, .{ .tree = &new, .active = true });
    try expectEvents("", .{ .tree = &new, .active = true }, .{ .tree = &new, .active = true });
    var told: Tree = try .of(&.{ window, .{ .id = 5, .role = .{ .element = .slider }, .parent = 1, .value = "Loud", .range = .{ .value = 9 } } });
    defer told.deinit();
    var quiet: Tree = try .of(&.{ window, .{ .id = 5, .role = .{ .element = .slider }, .parent = 1, .value = "Quiet", .range = .{ .value = 1 } } });
    defer quiet.deinit();
    try expectEvents("5 property value \"Quiet\"\n", .{ .tree = &told, .active = true }, .{ .tree = &quiet, .active = true });
    try expectEvents("", .{ .tree = &new, .active = true }, .{ .tree = &new, .active = false });
    try expectEvents("5 focus\n", .{ .tree = &new, .active = false }, .{ .tree = &new, .active = true });
}
