//! What a node is in ARIA's words: a role, attributes, and the text in it. Plain data, so it is
//! tested on every system.

const std = @import("std");
const Tree = @import("../../Tree.zig");
const Grid = @import("../../Grid.zig");
const Node = Tree.Node;

const Allocator = std.mem.Allocator;

/// `tree.js` has their names in this order.
pub const Attribute = enum(u32) {
    role,
    label,
    description,
    placeholder,
    checked,
    pressed,
    selected,
    expanded,
    sort,
    valuenow,
    valuemin,
    valuemax,
    valuetext,
    disabled,
    readonly,
    required,
    invalid,
    multiline,
    modal,
    live,
    level,
    posinset,
    setsize,
    rowindex,
    rowcount,
    orientation,
    /// Nodes, by their ids.
    active,
    controls,
    /// Takes focus.
    focusable,
    /// Holds what may be scrolled out of it.
    cuts,
};

pub const Look = struct {
    attributes: std.EnumArray(Attribute, ?[]const u8) = .initFill(null),
    /// Its text, in pieces that end where `ends` says: one before each of its children and one
    /// after them, as far as there are any.
    text: []const u8 = "",
    ends: []const u32 = &.{},

    fn set(self: *Look, a: Attribute, to: []const u8) void {
        self.attributes.set(a, to);
    }

    fn flag(self: *Look, a: Attribute, on: ?bool) void {
        if (on) |x| self.set(a, if (x) "true" else "false");
    }
};

pub fn roleOf(tree: *const Tree, n: *const Node) ?[]const u8 {
    if (n.role != .element) return null;
    return switch (n.role.element) {
        .generic, .label => null,
        .scroll_view => if (rowsIn(tree, n)) "rowgroup" else if (n.name.len > 0) "group" else null,
        .group => if (rowsIn(tree, n)) "rowgroup" else "group",
        .button => "button",
        .link => "link",
        .checkbox => "checkbox",
        .toggle_switch => "switch",
        .radio => "radio",
        .radio_group => "radiogroup",
        .tab => "tab",
        .tab_list => "tablist",
        .tab_panel => "tabpanel",
        .menu => "menu",
        .menu_bar => "menubar",
        .menu_item => "menuitem",
        .menu_item_checkbox => "menuitemcheckbox",
        .menu_item_radio => "menuitemradio",
        .list_box => "listbox",
        .option => "option",
        .combo_box => "combobox",
        .dialog => "dialog",
        .alert_dialog => "alertdialog",
        .alert => "alert",
        .status => "status",
        .tooltip => "tooltip",
        .text_input, .multiline_text_input => "textbox",
        .search_input => "searchbox",
        .spin_button => "spinbutton",
        .slider => "slider",
        .progress_indicator => "progressbar",
        .separator => "separator",
        .toolbar => "toolbar",
        .list => "list",
        .list_item => "listitem",
        .table => "table",
        .grid => "grid",
        .row => "row",
        .cell => if (Grid.tableOf(tree, n)) |t| (if (t.is(.grid)) "gridcell" else "cell") else "cell",
        .column_header => "columnheader",
        .tree => "tree",
        .tree_item => "treeitem",
        .heading => "heading",
        .image => "img",
    };
}

/// Whether it is between a table and its rows.
fn rowsIn(tree: *const Tree, n: *const Node) bool {
    if (Grid.tableOf(tree, n) == null) return false;
    for (n.children) |id| if (tree.get(id)) |c| if (c.is(.row)) return true;
    return false;
}

/// What it returns lasts as `a` and the tree.
pub fn look(a: Allocator, tree: *const Tree, n: *const Node) error{OutOfMemory}!Look {
    var l: Look = .{};
    if (n.role != .element) return l;
    const role = n.role.element;
    if (roleOf(tree, n)) |s| l.set(.role, s);
    if (role.namedByContent() and role != .combo_box or role == .label) {
        try pieces(a, tree, n, &l);
    } else if (n.name.len > 0) l.set(.label, n.name);
    if (n.description.len > 0) l.set(.description, n.description);
    if (n.placeholder.len > 0 and !std.mem.eql(u8, n.placeholder, n.name)) l.set(.placeholder, n.placeholder);

    if (role == .radio) {
        l.flag(.checked, n.selected);
    } else {
        if (n.toggled) |t| if (role == .cell) {
            l.flag(.selected, t == .on);
        } else l.set(if (role == .button) .pressed else .checked, switch (t) {
            .off => "false",
            .on => "true",
            .mixed => "mixed",
        });
        l.flag(.selected, n.selected);
    }
    l.flag(.expanded, n.expanded);
    if (n.sorted) |d| l.set(.sort, if (d == .up) "ascending" else "descending");
    if (n.range) |r| {
        l.set(.valuenow, try std.fmt.allocPrint(a, "{d}", .{r.value}));
        l.set(.valuemin, try std.fmt.allocPrint(a, "{d}", .{r.min}));
        l.set(.valuemax, try std.fmt.allocPrint(a, "{d}", .{r.max}));
        if (n.value.len > 0) l.set(.valuetext, n.value);
    } else if (role == .progress_indicator) {
        if (n.value.len > 0) l.set(.valuetext, n.value);
    } else if (n.value.len > 0) {
        l.text = n.value;
        l.ends = try a.dupe(u32, &.{@intCast(n.value.len)});
    }
    if (n.disabled) l.set(.disabled, "true");
    if (n.read_only) l.set(.readonly, "true");
    if (n.required) l.set(.required, "true");
    if (n.invalid) l.set(.invalid, "true");
    if (role == .multiline_text_input) l.set(.multiline, "true");
    if (n.modal) l.set(.modal, "true");
    // What changes is said by itself, but for an alert: that is said as it comes.
    if (role == .status) l.set(.live, "off");
    if (n.level > 0) l.set(.level, try std.fmt.allocPrint(a, "{d}", .{n.level}));
    if (role == .row) {
        if (n.count > 0 and n.position > 0) if (Grid.tableOf(tree, n)) |t| l.set(.rowindex, try std.fmt.allocPrint(a, "{d}", .{n.position + @intFromBool(rowsOf(tree, t).headed)}));
    } else if (n.count > 0) {
        if (n.position > 0) l.set(.posinset, try std.fmt.allocPrint(a, "{d}", .{n.position}));
        l.set(.setsize, try std.fmt.allocPrint(a, "{d}", .{n.count}));
    }
    if (Grid.isTable(n)) {
        const rows = rowsOf(tree, n);
        if (rows.count > 0) l.set(.rowcount, try std.fmt.allocPrint(a, "{d}", .{rows.count + @intFromBool(rows.headed)}));
    }
    if (role == .slider or role == .separator) l.set(.orientation, if (lies(n)) "horizontal" else "vertical");
    if (n.active) |at| if (tree.get(at)) |to| {
        l.set(.active, try std.fmt.allocPrint(a, "{d}", .{at}));
        if (listOf(tree, to)) |list| if (list.id != n.id) l.set(.controls, try std.fmt.allocPrint(a, "{d}", .{list.id}));
    };
    if (n.can.focus) l.set(.focusable, "true");
    switch (role) {
        .scroll_view, .list, .list_box, .tree, .table, .grid, .tab_list => l.set(.cuts, "true"),
        else => {},
    }
    return l;
}

/// Whether a node looks the same in two trees, with nothing around it that would tell.
pub fn same(old: *const Tree, was: *const Node, new: *const Tree, n: *const Node) bool {
    inline for (@typeInfo(Node).@"struct".field_names) |name| {
        if (comptime std.mem.eql(u8, name, "bounds") or std.mem.eql(u8, name, "scroll") or std.mem.eql(u8, name, "selection") or std.mem.eql(u8, name, "children") or std.mem.eql(u8, name, "role")) continue;
        const x = @field(was, name);
        const y = @field(n, name);
        if (@TypeOf(x) == []const u8) {
            if (!std.mem.eql(u8, x, y)) return false;
        } else if (!std.meta.eql(x, y)) return false;
    }
    if (n.role != .element or was.role != .element or was.role.element != n.role.element) return false;
    if (lies(was) != lies(n)) return false;
    // These depend on what is in them.
    if (Grid.isTable(n) or n.active != null) return false;
    if (n.is(.group) or n.is(.scroll_view)) return rowsIn(old, was) == rowsIn(new, n);
    return n.children.len == 0 or !(n.role.element.namedByContent() or n.is(.label));
}

fn lies(n: *const Node) bool {
    return n.bounds.w >= n.bounds.h;
}

const Rows = struct { count: u32 = 0, headed: bool = false };

/// How many rows a table that builds what shows has, and whether its headers have one besides.
fn rowsOf(tree: *const Tree, table: *const Node) Rows {
    var r: Rows = .{};
    _ = findRow(tree, table, &r);
    return r;
}

fn findRow(tree: *const Tree, n: *const Node, r: *Rows) bool {
    for (n.children) |id| {
        const c = tree.get(id) orelse continue;
        if (c.is(.column_header)) r.headed = true;
        if (c.is(.row) and c.count > 0) {
            r.count = c.count;
            return true;
        }
        if (!c.is(.cell) and findRow(tree, c, r)) return true;
    }
    return false;
}

fn listOf(tree: *const Tree, n: *const Node) ?*const Node {
    var at = tree.get(n.parent);
    while (at) |p| : (at = tree.get(p.parent)) if (p.is(.list_box) or p.is(.tree) or p.is(.grid) or p.is(.menu)) return p;
    return null;
}

/// Its name as text around its children, whose own names are in it.
fn pieces(a: Allocator, tree: *const Tree, n: *const Node, l: *Look) error{OutOfMemory}!void {
    var text: std.ArrayList(u8) = .empty;
    var ends: std.ArrayList(u32) = .empty;
    var rest = n.name;
    for (n.children) |id| {
        const c = tree.get(id) orelse continue;
        if (c.role == .text_run) continue;
        const said = try tree.said(a, c);
        if (std.mem.indexOf(u8, rest, said)) |at| {
            if (said.len > 0) {
                try text.appendSlice(a, rest[0..at]);
                rest = rest[at + said.len ..];
            }
        } else if (!n.is(.label)) {
            // Its name is not all that is in it.
            l.set(.label, n.name);
        }
        try ends.append(a, @intCast(text.items.len));
    }
    if (rest.len > 0) {
        // One whose names are not in it comes before them.
        if (rest.len == n.name.len and ends.items.len > 0) {
            try text.appendSlice(a, rest);
            for (ends.items) |*e| e.* = @intCast(rest.len);
        } else {
            try text.appendSlice(a, rest);
            try ends.append(a, @intCast(text.items.len));
        }
    }
    l.text = text.items;
    l.ends = ends.items;
}

/// The children readers go through: an input's lines are its text, not parts of it.
pub fn parts(a: Allocator, tree: *const Tree, n: *const Node) error{OutOfMemory}![]const u64 {
    var out: std.ArrayList(u64) = .empty;
    for (n.children) |id| if (tree.get(id)) |c| if (c.role != .text_run) try out.append(a, id);
    return out.items;
}

const testing = std.testing;

fn expectLook(want: []const u8, tree: *const Tree, id: u64) !void {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    var out: std.Io.Writer.Allocating = .init(arena.allocator());
    const l = try look(arena.allocator(), tree, tree.get(id).?);
    var it = @constCast(&l.attributes).iterator();
    while (it.next()) |e| if (e.value.*) |s| try out.writer.print("{t}={s} ", .{ e.key, s });
    var from: u32 = 0;
    for (l.ends) |to| {
        try out.writer.print("[{s}]", .{l.text[from..to]});
        from = to;
    }
    try testing.expectEqualStrings(want, std.mem.trimEnd(u8, out.written(), " "));
}

test "a node is told by its role, attributes and text" {
    var t: Tree = try .of(&.{
        .{ .id = 1, .role = .window },
        .{ .id = 2, .role = .{ .element = .checkbox }, .parent = 1, .name = "Wrap", .toggled = .mixed, .can = .{ .focus = true, .click = true } },
        .{ .id = 3, .role = .{ .element = .button }, .parent = 1, .name = "Bold", .toggled = .on, .disabled = true },
        .{ .id = 4, .role = .{ .element = .label }, .parent = 1, .name = "Read the guide first." },
        .{ .id = 5, .role = .{ .element = .link }, .parent = 4, .name = "the guide", .can = .{ .click = true } },
        .{ .id = 6, .role = .{ .element = .combo_box }, .parent = 1, .name = "City", .value = "Oslo", .expanded = true, .active = 8, .can = .{ .focus = true } },
        .{ .id = 7, .role = .{ .element = .list_box }, .parent = 1, .name = "City" },
        .{ .id = 8, .role = .{ .element = .option }, .parent = 7, .name = "Oslo", .selected = true, .position = 4, .count = 90 },
        .{ .id = 9, .role = .{ .element = .slider }, .parent = 1, .name = "Zoom", .value = "50%", .range = .{ .value = 50, .min = 10, .max = 200 }, .bounds = .{ .x = 0, .y = 0, .w = 9, .h = 90 } },
        .{ .id = 10, .role = .{ .element = .grid }, .parent = 1, .name = "Files" },
        .{ .id = 11, .role = .{ .element = .row }, .parent = 10 },
        .{ .id = 12, .role = .{ .element = .column_header }, .parent = 11, .name = "Name", .sorted = .down },
        .{ .id = 13, .role = .{ .element = .group }, .parent = 10 },
        .{ .id = 14, .role = .{ .element = .row }, .parent = 13, .position = 7, .count = 900, .selected = false, .can = .{ .click = true } },
        .{ .id = 15, .role = .{ .element = .cell }, .parent = 14, .name = "5 items Delete" },
        .{ .id = 16, .role = .{ .element = .button }, .parent = 15, .name = "Delete" },
        .{ .id = 17, .role = .{ .element = .status }, .parent = 1, .live = .polite },
        .{ .id = 18, .role = .{ .element = .scroll_view }, .parent = 1 },
        .{ .id = 19, .role = .{ .element = .tab }, .parent = 1, .name = "main.zig", .selected = true },
        .{ .id = 20, .role = .{ .element = .button }, .parent = 19, .name = "Close" },
        .{ .id = 21, .role = .{ .element = .cell }, .parent = 14, .name = "24 December", .toggled = .on },
    });
    defer t.deinit();
    try expectLook("role=checkbox checked=mixed focusable=true [Wrap]", &t, 2);
    try expectLook("role=button pressed=true disabled=true [Bold]", &t, 3);
    try expectLook("[Read ][ first.]", &t, 4);
    try expectLook("role=combobox label=City expanded=true active=8 controls=7 focusable=true [Oslo]", &t, 6);
    try expectLook("role=option selected=true posinset=4 setsize=90 [Oslo]", &t, 8);
    try expectLook("role=slider label=Zoom valuenow=50 valuemin=10 valuemax=200 valuetext=50% orientation=vertical", &t, 9);
    try expectLook("role=grid label=Files rowcount=901 cuts=true", &t, 10);
    try expectLook("role=columnheader sort=descending [Name]", &t, 12);
    try expectLook("role=rowgroup", &t, 13);
    try expectLook("role=row selected=false rowindex=8", &t, 14);
    try expectLook("role=gridcell [5 items ]", &t, 15);
    try expectLook("role=status live=off", &t, 17);
    try expectLook("cuts=true", &t, 18);
    try expectLook("role=tab label=main.zig selected=true [main.zig]", &t, 19);
    try expectLook("role=gridcell selected=true [24 December]", &t, 21);
}

test "a node is the same until something about it changes" {
    const window: Node = .{ .id = 1, .role = .window };
    const wrap: Node = .{ .id = 2, .role = .{ .element = .checkbox }, .parent = 1, .name = "Wrap", .toggled = .off };
    var old: Tree = try .of(&.{ window, wrap });
    defer old.deinit();
    var moved = wrap;
    moved.bounds.x = 40;
    moved.bounds.w = 10;
    var on = wrap;
    on.toggled = .on;
    var named = wrap;
    named.name = "Wrap lines";
    for ([_]Node{ wrap, moved, on, named }, [_]bool{ true, true, false, false }) |n, want| {
        var new: Tree = try .of(&.{ window, n });
        defer new.deinit();
        try testing.expectEqual(want, same(&old, old.get(2).?, &new, new.get(2).?));
    }
}
