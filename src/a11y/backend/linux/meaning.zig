//! What a node is in AT-SPI's words: its role, its states, what it can be asked, and its text in
//! the characters AT-SPI counts.

const std = @import("std");
const text = @import("text");
const Tree = @import("../../Tree.zig");
const Node = Tree.Node;
const boundaries = text.boundaries;

const Allocator = std.mem.Allocator;

pub const Role = struct { u32, []const u8 };

/// The number and the name `atspi-constants.h` gives it.
pub fn role(n: *const Node) Role {
    const r = switch (n.role) {
        .window => return .{ 23, "frame" },
        .text_run => return .{ 116, "static" },
        .element => |r| r,
    };
    return switch (r) {
        .generic, .group, .tab_panel => .{ 39, "panel" },
        .button => if (n.toggled != null) .{ 62, "toggle button" } else .{ 43, "button" },
        .link => .{ 88, "link" },
        .checkbox => .{ 7, "check box" },
        .@"switch" => .{ 130, "switch" },
        .radio => .{ 44, "radio button" },
        .radio_group => .{ 99, "grouping" },
        .tab => .{ 37, "page tab" },
        .tab_list => .{ 38, "page tab list" },
        .menu => .{ 33, "menu" },
        .menu_bar => .{ 34, "menu bar" },
        .menu_item => .{ 35, "menu item" },
        .menu_item_checkbox => .{ 8, "check menu item" },
        .menu_item_radio => .{ 45, "radio menu item" },
        .list_box => .{ 98, "list box" },
        .option, .list_item => .{ 32, "list item" },
        .combo_box => .{ 11, "combo box" },
        .dialog => .{ 16, "dialog" },
        // As browsers give these two.
        .alert_dialog => .{ 2, "alert" },
        .alert => .{ 101, "notification" },
        .status => .{ 54, "status bar" },
        .tooltip => .{ 64, "tool tip" },
        .text_input, .search_input => if (n.secret) .{ 40, "password text" } else .{ 79, "entry" },
        .multiline_text_input => .{ 61, "text" },
        .spin_button => .{ 52, "spin button" },
        .slider => .{ 51, "slider" },
        .progress_indicator => .{ 42, "progress bar" },
        .scroll_view => .{ 49, "scroll pane" },
        .separator => .{ 50, "separator" },
        .toolbar => .{ 63, "tool bar" },
        .list => .{ 31, "list" },
        .table, .grid => .{ 55, "table" },
        .row => .{ 90, "table row" },
        .cell => .{ 56, "table cell" },
        .column_header => .{ 57, "table column header" },
        .tree => .{ 65, "tree" },
        .tree_item => .{ 91, "tree item" },
        .heading => .{ 83, "heading" },
        .image => .{ 27, "image" },
        .label => .{ 29, "label" },
    };
}

pub const State = enum(u6) {
    active = 1,
    checked = 4,
    editable = 7,
    enabled = 8,
    expandable = 9,
    expanded = 10,
    focusable = 11,
    focused = 12,
    modal = 16,
    multi_line = 17,
    pressed = 20,
    selectable = 22,
    selected = 23,
    sensitive = 24,
    showing = 25,
    single_line = 26,
    visible = 30,
    indeterminate = 32,
    required = 33,
    invalid_entry = 36,
    checkable = 41,
    read_only = 43,

    /// As its event names it.
    pub fn name(s: State) []const u8 {
        return switch (s) {
            .multi_line => "multi-line",
            .single_line => "single-line",
            .invalid_entry => "invalid-entry",
            .read_only => "read-only",
            else => @tagName(s),
        };
    }
};

pub const States = std.EnumSet(State);

/// The node a reader is to be on: the option that is gone through where the input keeps focus.
pub fn focusOf(tree: *const Tree) u64 {
    const n = tree.get(tree.focus) orelse return Tree.window_id;
    const at = n.active orelse return n.id;
    return if (tree.get(at) != null) at else n.id;
}

/// `active` is whether its window is the one being used.
pub fn states(tree: *const Tree, n: *const Node, active: bool) States {
    var s: States = .initMany(&.{ .visible, .showing });
    if (!n.disabled) s.setUnion(.initMany(&.{ .enabled, .sensitive }));
    if (n.role == .window) {
        s.setPresent(.active, active);
        return s;
    }
    s.setPresent(.focusable, n.can.focus);
    s.setPresent(.focused, active and focusOf(tree) == n.id);
    s.setPresent(.modal, n.modal);
    s.setPresent(.required, n.required);
    s.setPresent(.invalid_entry, n.invalid);
    s.setPresent(.read_only, n.read_only);
    s.setPresent(.editable, n.can.set_text);
    if (n.selection != null) s.insert(if (n.is(.multiline_text_input)) .multi_line else .single_line);
    if (n.selected) |on| {
        s.insert(.selectable);
        s.setPresent(.selected, on);
    }
    if (n.expanded) |on| {
        s.insert(.expandable);
        s.setPresent(.expanded, on);
    }
    if (n.is(.button)) {
        s.setPresent(.pressed, n.toggled == .on);
    } else if (n.toggled != null or n.is(.radio)) {
        s.insert(.checkable);
        s.setPresent(.checked, n.toggled == .on or (n.is(.radio) and n.selected == true));
        s.setPresent(.indeterminate, n.toggled == .mixed);
    }
    if (n.is(.progress_indicator) and n.range == null) s.insert(.indeterminate);
    return s;
}

pub const Interface = enum { Accessible, Application, Component, Action, Value, Text, EditableText };

pub fn has(n: *const Node, what: Interface) bool {
    return switch (what) {
        .Accessible, .Component => true,
        .Application => false,
        .Action => n.can.click or n.can.step,
        .Value => n.range != null,
        .Text => n.selection != null or n.value.len > 0,
        .EditableText => n.can.set_text,
    };
}

/// A node's text as AT-SPI has it, whose offsets count code points.
pub const Text = struct {
    s: []const u8,
    /// Which byte of the text shown it starts at: past the start only in a very long one, of
    /// which the tree has the part around the caret.
    base: u32 = 0,

    pub fn of(a: Allocator, tree: *const Tree, n: *const Node) error{OutOfMemory}!Text {
        if (n.value.len > 0 or n.selection == null) return .{ .s = n.value };
        var out: std.ArrayList(u8) = .empty;
        var base: ?u32 = null;
        for (n.children) |id| {
            const run = tree.get(id) orelse continue;
            if (run.role != .text_run) continue;
            const start = run.role.text_run.start;
            if (base == null) base = start;
            const at = start -| base.?;
            // What wrapping left out between two lines.
            if (at > out.items.len) try out.appendNTimes(a, ' ', at - out.items.len);
            out.shrinkRetainingCapacity(at);
            try out.appendSlice(a, run.value);
        }
        return .{ .s = out.items, .base = base orelse 0 };
    }

    pub fn count(t: Text) u32 {
        return t.charAt(@intCast(t.s.len));
    }

    /// How many characters are before a byte.
    pub fn charAt(t: Text, byte: u32) u32 {
        var n: u32 = 0;
        for (t.s[0..@min(byte, t.s.len)]) |b| n += @intFromBool(b & 0xC0 != 0x80);
        return n;
    }

    /// Where a character starts; the end for one past it, and for -1, which means it.
    pub fn byteAt(t: Text, char: i32) u32 {
        if (char < 0) return @intCast(t.s.len);
        var left = char;
        for (t.s, 0..) |b, i| if (b & 0xC0 != 0x80) {
            if (left == 0) return @intCast(i);
            left -= 1;
        };
        return @intCast(t.s.len);
    }

    /// The caret or the selection's other end, in characters.
    pub fn place(t: Text, tree: *const Tree, p: Tree.Place) u32 {
        return t.charAt((tree.byteAt(p) orelse t.base) -| t.base);
    }

    pub const Unit = enum(u32) { char, word, sentence, line, paragraph, _ };

    /// The bytes of the unit that byte `at` is in, up to where the next one starts.
    pub fn around(t: Text, tree: *const Tree, n: *const Node, unit: Unit, at: u32) [2]u32 {
        const end: u32 = @intCast(t.s.len);
        switch (unit) {
            .line => for (n.children) |id| {
                const run = tree.get(id) orelse continue;
                if (run.role != .text_run) continue;
                const from = run.role.text_run.start -| t.base;
                const to = from + @as(u32, @intCast(run.value.len));
                // The end of the text is on its last line.
                if (at >= from and (at < to or (to == end and at == end))) return .{ from, to };
            },
            .char => {
                if (at >= end) return .{ end, end };
                var i: u32 = 0;
                while (i < end) {
                    const next: u32 = @intCast(boundaries.nextChar(t.s, i));
                    if (next > at) return .{ i, next };
                    i = next;
                }
            },
            .word, .sentence, .paragraph => {},
            _ => return .{ 0, end },
        }
        var from: u32 = 0;
        var i: u32 = 0;
        while (i < end) {
            const next: u32 = @intCast(boundaries.nextChar(t.s, i));
            if (i > 0 and t.starts(unit, i)) {
                if (i > at) return .{ from, i };
                from = i;
            }
            i = next;
        }
        return .{ from, end };
    }

    fn starts(t: Text, unit: Unit, i: u32) bool {
        const before = t.s[i - 1];
        if (before == '\n') return true;
        if (unit != .word and unit != .sentence) return false;
        if (!std.ascii.isWhitespace(before) or std.ascii.isWhitespace(t.s[i])) return false;
        if (unit == .word) return true;
        const said = std.mem.trimEnd(u8, t.s[0..i], &std.ascii.whitespace);
        return said.len > 0 and std.mem.indexOfScalar(u8, ".!?", said[said.len - 1]) != null;
    }
};

test "a text's offsets count characters, and its units end where the next starts" {
    const t: Text = .{ .s = "Žluťoučký kůň. Ano!\nNe" };
    try std.testing.expectEqual(22, t.count());
    try std.testing.expectEqual(t.s.len, t.byteAt(-1));
    try std.testing.expectEqual(10, t.charAt(t.byteAt(10)));
    var tree: Tree = .init(std.testing.allocator);
    defer tree.deinit();
    const n: Node = .{ .id = 2, .role = .{ .element = .text_input } };
    const cases = [_]struct { Text.Unit, i32, []const u8 }{
        .{ .char, 1, "l" },
        .{ .char, 0, "Ž" },
        .{ .word, 3, "Žluťoučký " },
        .{ .word, 10, "kůň. " },
        .{ .word, 20, "Ne" },
        .{ .sentence, 12, "Žluťoučký kůň. " },
        .{ .sentence, 16, "Ano!\n" },
        .{ .paragraph, 4, "Žluťoučký kůň. Ano!\n" },
        .{ .paragraph, 21, "Ne" },
        .{ .char, 22, "" },
    };
    for (cases) |c| {
        const r = t.around(&tree, &n, c[0], t.byteAt(c[1]));
        try std.testing.expectEqualStrings(c[2], t.s[r[0]..r[1]]);
    }
}
