//! What a node is in UI Automation's words: its control type, its properties, and the patterns
//! that say what can be done with it. Plain data, so it is tested on every system.

const std = @import("std");
const Tree = @import("../../Tree.zig");
const Node = Tree.Node;

const Allocator = std.mem.Allocator;

/// Numbers of `UIAutomationClient.h`, as the next ones.
pub const Property = enum(i32) {
    control_type = 30003,
    localized_control_type = 30004,
    name = 30005,
    has_keyboard_focus = 30008,
    is_keyboard_focusable = 30009,
    is_enabled = 30010,
    help_text = 30013,
    is_control_element = 30016,
    is_content_element = 30017,
    is_password = 30019,
    is_offscreen = 30022,
    orientation = 30023,
    framework_id = 30024,
    is_required_for_form = 30025,
    item_status = 30026,
    value = 30045,
    range_value = 30047,
    expand_state = 30070,
    is_selected = 30079,
    toggle_state = 30086,
    is_data_valid_for_form = 30103,
    live_setting = 30135,
    position_in_set = 30152,
    size_of_set = 30153,
    level = 30154,
    heading_level = 30173,
    is_dialog = 30174,
    _,
};

pub const Pattern = enum(i32) {
    invoke = 10000,
    selection = 10001,
    value = 10002,
    range_value = 10003,
    expand_collapse = 10005,
    grid = 10006,
    grid_item = 10007,
    selection_item = 10010,
    table = 10012,
    table_item = 10013,
    text = 10014,
    toggle = 10015,
    scroll_item = 10017,
    text2 = 10024,
    _,
};

pub const ControlType = enum(i32) {
    button = 50000,
    check_box = 50002,
    combo_box = 50003,
    edit = 50004,
    hyperlink = 50005,
    image = 50006,
    list_item = 50007,
    list = 50008,
    menu = 50009,
    menu_bar = 50010,
    menu_item = 50011,
    progress_bar = 50012,
    radio_button = 50013,
    slider = 50015,
    spinner = 50016,
    status_bar = 50017,
    tab = 50018,
    tab_item = 50019,
    text = 50020,
    tool_bar = 50021,
    tool_tip = 50022,
    tree = 50023,
    tree_item = 50024,
    group = 50026,
    thumb = 50027,
    data_grid = 50028,
    data_item = 50029,
    window = 50032,
    pane = 50033,
    header_item = 50035,
    table = 50036,
    separator = 50038,
};

/// The control type, and what to call it where the system's own word for the type is not it.
pub fn controlType(n: *const Node) struct { ControlType, ?[]const u8 } {
    const r = switch (n.role) {
        .window => return .{ .window, null },
        .text_run => return .{ .text, null },
        .element => |r| r,
    };
    return switch (r) {
        .generic, .group, .radio_group => .{ .group, null },
        .tab_panel, .scroll_view => .{ .pane, null },
        .button => .{ .button, null },
        .link => .{ .hyperlink, null },
        .checkbox => .{ .check_box, null },
        .@"switch" => .{ .button, "switch" },
        .radio => .{ .radio_button, null },
        .tab => .{ .tab_item, null },
        .tab_list => .{ .tab, null },
        .menu => .{ .menu, null },
        .menu_bar => .{ .menu_bar, null },
        .menu_item, .menu_item_checkbox, .menu_item_radio => .{ .menu_item, null },
        .list_box, .list => .{ .list, null },
        .option, .list_item => .{ .list_item, null },
        .combo_box => .{ .combo_box, null },
        .dialog, .alert_dialog => .{ .pane, "dialog" },
        .alert => .{ .group, "alert" },
        .status => .{ .status_bar, null },
        .tooltip => .{ .tool_tip, null },
        .text_input, .multiline_text_input => .{ .edit, null },
        .search_input => .{ .edit, "search box" },
        .spin_button => .{ .spinner, null },
        .slider => .{ .slider, null },
        .progress_indicator => .{ .progress_bar, null },
        .separator => .{ if (n.range != null) .thumb else .separator, null },
        .toolbar => .{ .tool_bar, null },
        .table => .{ .table, null },
        .grid => .{ .data_grid, null },
        .row => .{ .data_item, "row" },
        .cell => .{ .data_item, "cell" },
        .column_header => .{ .header_item, "column header" },
        .tree => .{ .tree, null },
        .tree_item => .{ .tree_item, null },
        .heading => .{ .text, "heading" },
        .image => .{ .image, null },
        .label => .{ .text, null },
    };
}

pub const Value = union(enum) {
    /// Left to the system to say.
    none,
    boolean: bool,
    int: i32,
    double: f64,
    text: []const u8,

    pub fn eql(a: Value, b: Value) bool {
        if (std.meta.activeTag(a) != b) return false;
        return if (a == .text) std.mem.eql(u8, a.text, b.text) else std.meta.eql(a, b);
    }
};

/// `active` is whether its window is the one being used. What it returns lasts as `a` and the tree.
pub fn property(a: Allocator, tree: *const Tree, n: *const Node, active: bool, p: Property) error{OutOfMemory}!Value {
    if (n.role == .window) return switch (p) {
        .framework_id => .{ .text = "ZUI" },
        .has_keyboard_focus => .{ .boolean = active and tree.reading() == n.id },
        // The system knows the rest of the window itself: its title, its state, that it is one.
        else => .none,
    };
    return switch (p) {
        .control_type => .{ .int = @backingInt(controlType(n)[0]) },
        .localized_control_type => if (controlType(n)[1]) |s| .{ .text = s } else .none,
        // Readers land on whole rows and items, and say no more than the name.
        .name => .{ .text = if (n.live != .off or n.is(.row) or n.is(.list_item) or n.is(.option) or n.is(.tree_item)) try tree.said(a, n) else n.name },
        .has_keyboard_focus => .{ .boolean = active and tree.reading() == n.id },
        .is_keyboard_focusable => .{ .boolean = n.can.focus },
        .is_enabled => .{ .boolean = !n.disabled },
        .help_text => .{ .text = if (n.description.len > 0 or std.mem.eql(u8, n.placeholder, n.name)) n.description else n.placeholder },
        .is_control_element, .is_content_element => .{ .boolean = true },
        .is_password => .{ .boolean = n.secret },
        .is_offscreen => .{ .boolean = offscreen(tree, n) },
        .orientation => if (n.is(.slider) or n.is(.separator)) .{ .int = if (n.bounds.w >= n.bounds.h) 1 else 2 } else .none,
        .framework_id => .{ .text = "ZUI" },
        .is_required_for_form => .{ .boolean = n.required },
        .item_status => .{ .text = if (n.sorted) |d| (if (d == .up) "sorted ascending" else "sorted descending") else "" },
        .value => if (has(tree, n, .value)) .{ .text = n.value } else .none,
        .range_value => if (n.range) |r| .{ .double = r.value } else .none,
        .expand_state => if (n.expanded) |on| .{ .int = @intFromBool(on) } else .none,
        .is_selected => if (has(tree, n, .selection_item)) .{ .boolean = n.selected.? } else .none,
        .toggle_state => if (n.toggled) |t| if (has(tree, n, .selection_item)) .none else .{ .int = switch (t) {
            .off => 0,
            .on => 1,
            .mixed => 2,
        } } else .none,
        .is_data_valid_for_form => .{ .boolean = !n.invalid },
        .live_setting => .{ .int = switch (n.live) {
            .off => 0,
            .polite => 1,
            .assertive => 2,
        } },
        .position_in_set => if (placeOf(tree, n)) |s| .{ .int = @intCast(s[0]) } else .none,
        .size_of_set => if (placeOf(tree, n)) |s| .{ .int = @intCast(s[1]) } else .none,
        .level => if (n.level > 0 and !n.is(.heading)) .{ .int = n.level } else .none,
        // HeadingLevel1 follows HeadingLevel_None.
        .heading_level => if (n.is(.heading)) .{ .int = 80050 + @as(i32, std.math.clamp(n.level, 1, 9)) } else .none,
        .is_dialog => .{ .boolean = n.is(.dialog) or n.is(.alert_dialog) },
        _ => .none,
    };
}

pub fn has(tree: *const Tree, n: *const Node, p: Pattern) bool {
    if (n.role != .element) return false;
    return switch (p) {
        // What toggles, opens or is picked is asked by that name.
        .invoke => n.can.click and n.toggled == null and n.expanded == null and !has(tree, n, .selection_item),
        .toggle => n.toggled != null and (n.can.click or n.disabled) and !has(tree, n, .selection_item),
        .expand_collapse => n.expanded != null,
        .value => n.can.set_text or n.selection != null or n.value.len > 0,
        .range_value => n.range != null,
        .selection_item => n.selected != null and (n.selected.? or n.can.click or n.can.focus or n.disabled) and containerOf(tree, n) != null,
        .selection => holds(n),
        .scroll_item => true,
        .text, .text2 => n.selection != null,
        .grid, .table => n.is(.table) or n.is(.grid),
        .grid_item, .table_item => n.is(.cell) and tableOf(tree, n) != null,
        _ => false,
    };
}

/// Whether its value cannot be changed, by typing or otherwise.
pub fn fixed(n: *const Node) bool {
    return n.read_only or n.disabled or !(n.can.set_text or n.can.step or (n.can.click and n.expanded != null));
}

/// Whether one of what is in it is picked.
fn holds(n: *const Node) bool {
    return switch (n.role) {
        .element => |r| switch (r) {
            .list_box, .tab_list, .radio_group, .tree, .grid => true,
            else => false,
        },
        else => false,
    };
}

pub fn containerOf(tree: *const Tree, n: *const Node) ?*const Node {
    var at = tree.get(n.parent);
    while (at) |p| : (at = tree.get(p.parent)) if (holds(p)) return p;
    return null;
}

/// The picked nodes in `n`.
pub fn picked(a: Allocator, tree: *const Tree, n: *const Node) error{OutOfMemory}![]const u64 {
    var out: std.ArrayList(u64) = .empty;
    try gather(a, tree, n, &out, struct {
        fn wants(c: *const Node) bool {
            return c.selected == true;
        }
    }.wants);
    return out.items;
}

fn gather(a: Allocator, tree: *const Tree, n: *const Node, out: *std.ArrayList(u64), wants: *const fn (*const Node) bool) error{OutOfMemory}!void {
    for (n.children) |id| {
        const c = tree.get(id) orelse continue;
        if (wants(c)) try out.append(a, id) else try gather(a, tree, c, out, wants);
    }
}

/// Where it is in its set, from 1, and how many there are.
fn placeOf(tree: *const Tree, n: *const Node) ?[2]u32 {
    if (n.count > 0) return .{ n.position, n.count };
    switch (n.role) {
        .element => |r| switch (r) {
            .option, .tab, .radio, .list_item, .menu_item, .menu_item_checkbox, .menu_item_radio => {},
            else => return null,
        },
        else => return null,
    }
    const parent = tree.get(n.parent) orelse return null;
    var at: u32 = 0;
    var count: u32 = 0;
    for (parent.children) |id| {
        const c = tree.get(id) orelse continue;
        if (controlType(c)[0] != controlType(n)[0]) continue;
        count += 1;
        if (id == n.id) at = count;
    }
    return .{ at, count };
}

/// Whether none of it shows, scrolled out of what it is in or past the window.
fn offscreen(tree: *const Tree, n: *const Node) bool {
    var b = n.bounds;
    var at = tree.get(n.parent);
    while (at) |p| : (at = tree.get(p.parent)) {
        const cuts = switch (p.role) {
            .window => true,
            .text_run => false,
            .element => |r| switch (r) {
                .scroll_view, .list, .list_box, .tree, .table, .grid, .tab_list => true,
                else => false,
            },
        };
        if (!cuts) continue;
        const x = @max(b.x, p.bounds.x);
        const y = @max(b.y, p.bounds.y);
        b = .{ .x = x, .y = y, .w = @min(b.x + b.w, p.bounds.x + p.bounds.w) - x, .h = @min(b.y + b.h, p.bounds.y + p.bounds.h) - y };
        if (b.w <= 0 or b.h <= 0) return true;
    }
    return false;
}

/// The children readers go through: an input's lines are its text, not parts of it.
pub fn parts(a: Allocator, tree: *const Tree, n: *const Node) error{OutOfMemory}![]const u64 {
    var out: std.ArrayList(u64) = .empty;
    for (n.children) |id| if (tree.get(id)) |c| if (c.role != .text_run) try out.append(a, id);
    return out.items;
}

/// The deepest node at a point of the window; what was drawn last wins.
pub fn nodeAt(tree: *const Tree, n: *const Node, x: f32, y: f32) ?*const Node {
    var i = n.children.len;
    while (i > 0) {
        i -= 1;
        const c = tree.get(n.children[i]) orelse continue;
        if (c.role == .text_run) continue;
        if (nodeAt(tree, c, x, y)) |deep| return deep;
    }
    const b = n.bounds;
    return if (x >= b.x and y >= b.y and x < b.x + b.w and y < b.y + b.h and !offscreen(tree, n)) n else null;
}

pub fn tableOf(tree: *const Tree, n: *const Node) ?*const Node {
    var at = tree.get(n.parent);
    while (at) |p| : (at = tree.get(p.parent)) if (p.is(.table) or p.is(.grid)) return p;
    return null;
}

/// A table by its rows and columns. Rows that are not built have no nodes but are counted.
pub const Grid = struct {
    rows: []const u64,
    headers: []const u64,
    row_count: u32,
    column_count: u32,

    pub fn of(a: Allocator, tree: *const Tree, table: *const Node) error{OutOfMemory}!Grid {
        var rows: std.ArrayList(u64) = .empty;
        var headers: std.ArrayList(u64) = .empty;
        try gather(a, tree, table, &headers, struct {
            fn wants(c: *const Node) bool {
                return c.is(.column_header);
            }
        }.wants);
        try gather(a, tree, table, &rows, struct {
            fn wants(c: *const Node) bool {
                return c.is(.row);
            }
        }.wants);
        var g: Grid = .{ .rows = &.{}, .headers = headers.items, .row_count = 0, .column_count = @intCast(headers.items.len) };
        var kept: usize = 0;
        for (rows.items) |id| {
            const r = tree.get(id).?;
            const width = (try cells(a, tree, r)).len;
            // The headers' own row.
            if (width == 0 and headers.items.len > 0) continue;
            g.column_count = @max(g.column_count, @as(u32, @intCast(width)));
            g.row_count = @max(g.row_count, r.count);
            rows.items[kept] = id;
            kept += 1;
        }
        g.rows = rows.items[0..kept];
        g.row_count = @max(g.row_count, @as(u32, @intCast(kept)));
        return g;
    }

    pub fn cells(a: Allocator, tree: *const Tree, r: *const Node) error{OutOfMemory}![]const u64 {
        var out: std.ArrayList(u64) = .empty;
        try gather(a, tree, r, &out, struct {
            fn wants(c: *const Node) bool {
                return c.is(.cell);
            }
        }.wants);
        return out.items;
    }

    fn indexOfRow(g: Grid, tree: *const Tree, i: usize) u32 {
        const r = tree.get(g.rows[i]).?;
        return if (r.count > 0 and r.position > 0) r.position - 1 else @intCast(i);
    }

    pub fn item(g: Grid, a: Allocator, tree: *const Tree, row: u32, column: u32) error{OutOfMemory}!?u64 {
        for (g.rows, 0..) |id, i| if (g.indexOfRow(tree, i) == row) {
            const in = try cells(a, tree, tree.get(id).?);
            return if (column < in.len) in[column] else null;
        };
        return null;
    }

    /// The row and column of cell `id`, from 0.
    pub fn find(g: Grid, a: Allocator, tree: *const Tree, id: u64) error{OutOfMemory}!?[2]u32 {
        for (g.rows, 0..) |r, i| for (try cells(a, tree, tree.get(r).?), 0..) |c, column| if (c == id) return .{ g.indexOfRow(tree, i), @intCast(column) };
        return null;
    }
};

const testing = std.testing;

test "a node is told by its type, properties and patterns" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var t: Tree = try .of(&.{
        .{ .id = 1, .role = .window, .bounds = .{ .x = 0, .y = 0, .w = 100, .h = 100 } },
        .{ .id = 2, .role = .{ .element = .checkbox }, .parent = 1, .name = "Wrap", .toggled = .mixed, .can = .{ .focus = true, .click = true }, .bounds = .{ .x = 0, .y = 0, .w = 20, .h = 20 } },
        .{ .id = 3, .role = .{ .element = .list_box }, .parent = 1, .bounds = .{ .x = 0, .y = 20, .w = 100, .h = 20 } },
        .{ .id = 4, .role = .{ .element = .option }, .parent = 3, .name = "One", .selected = false, .can = .{ .click = true }, .bounds = .{ .x = 0, .y = 20, .w = 100, .h = 20 } },
        .{ .id = 5, .role = .{ .element = .option }, .parent = 3, .name = "Two", .selected = true, .can = .{ .click = true }, .bounds = .{ .x = 0, .y = 40, .w = 100, .h = 20 } },
        .{ .id = 6, .role = .{ .element = .heading }, .parent = 1, .name = "Title", .level = 2 },
        .{ .id = 7, .role = .{ .element = .status }, .parent = 1, .live = .polite },
        .{ .id = 8, .role = .{ .element = .label }, .parent = 7, .name = "Saved" },
        .{ .id = 9, .role = .{ .element = .radio_group }, .parent = 1 },
        .{ .id = 10, .role = .{ .element = .radio }, .parent = 9, .toggled = .on, .selected = true, .can = .{ .click = true } },
        .{ .id = 11, .role = .{ .element = .row }, .parent = 1 },
        .{ .id = 12, .role = .{ .element = .cell }, .parent = 11, .name = "a.zig" },
        .{ .id = 13, .role = .{ .element = .cell }, .parent = 11, .name = "4 KB" },
        .{ .id = 14, .role = .{ .element = .slider }, .parent = 1, .value = "100%", .range = .{ .value = 100, .min = 50, .max = 200 }, .can = .{ .focus = true, .step = true } },
        .{ .id = 15, .role = .{ .element = .combo_box }, .parent = 1, .value = "Light", .expanded = false, .can = .{ .focus = true, .click = true } },
        .{ .id = 16, .role = .{ .element = .progress_indicator }, .parent = 1, .value = "2 of 9", .range = .{ .value = 22 } },
    });
    defer t.deinit();
    t.focus = 2;
    const Case = struct { u64, Property, Value };
    for ([_]Case{
        .{ 1, .name, .none },
        .{ 1, .has_keyboard_focus, .{ .boolean = false } },
        .{ 2, .control_type, .{ .int = 50002 } },
        .{ 2, .name, .{ .text = "Wrap" } },
        .{ 2, .toggle_state, .{ .int = 2 } },
        .{ 2, .has_keyboard_focus, .{ .boolean = true } },
        .{ 2, .is_selected, .none },
        .{ 4, .position_in_set, .{ .int = 1 } },
        .{ 5, .position_in_set, .{ .int = 2 } },
        .{ 5, .size_of_set, .{ .int = 2 } },
        .{ 5, .is_selected, .{ .boolean = true } },
        .{ 4, .is_offscreen, .{ .boolean = false } },
        .{ 5, .is_offscreen, .{ .boolean = true } },
        .{ 6, .heading_level, .{ .int = 80052 } },
        .{ 7, .name, .{ .text = "Saved" } },
        .{ 11, .name, .{ .text = "a.zig 4 KB" } },
        .{ 10, .toggle_state, .none },
        .{ 10, .is_selected, .{ .boolean = true } },
    }) |c| {
        const got = try property(a, &t, t.get(c[0]).?, true, c[1]);
        testing.expect(got.eql(c[2])) catch |err| {
            std.debug.print("{d} {t}: {any}\n", .{ c[0], c[1], got });
            return err;
        };
    }
    // A slider is read by its text, and a value that is picked from a list can be changed.
    try testing.expect((try property(a, &t, t.get(14).?, true, .value)).eql(.{ .text = "100%" }));
    try testing.expect(!fixed(t.get(14).?) and !fixed(t.get(15).?) and fixed(t.get(16).?));
    try testing.expect(has(&t, t.get(2).?, .toggle) and !has(&t, t.get(2).?, .invoke));
    try testing.expect(has(&t, t.get(10).?, .selection_item) and !has(&t, t.get(10).?, .toggle));
    try testing.expect(has(&t, t.get(4).?, .selection_item) and !has(&t, t.get(4).?, .invoke));
    try testing.expectEqualSlices(u64, &.{5}, try picked(a, &t, t.get(3).?));
    try testing.expectEqual(4, nodeAt(&t, t.get(1).?, 5, 25).?.id);
    try testing.expectEqual(1, nodeAt(&t, t.get(1).?, 5, 45).?.id);
}

test "a table is read by row and column, though only some rows are built" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var t: Tree = try .of(&.{
        .{ .id = 1, .role = .window },
        .{ .id = 2, .role = .{ .element = .grid }, .parent = 1 },
        .{ .id = 3, .role = .{ .element = .row }, .parent = 2 },
        .{ .id = 4, .role = .{ .element = .column_header }, .parent = 3, .name = "Name" },
        .{ .id = 5, .role = .{ .element = .column_header }, .parent = 3, .name = "Size" },
        .{ .id = 6, .role = .{ .element = .group }, .parent = 2 },
        .{ .id = 7, .role = .{ .element = .row }, .parent = 6, .position = 41, .count = 900 },
        .{ .id = 8, .role = .{ .element = .cell }, .parent = 7 },
        .{ .id = 9, .role = .{ .element = .cell }, .parent = 7 },
    });
    defer t.deinit();
    const g: Grid = try .of(a, &t, t.get(2).?);
    try testing.expectEqual(900, g.row_count);
    try testing.expectEqual(2, g.column_count);
    try testing.expectEqualSlices(u64, &.{ 4, 5 }, g.headers);
    try testing.expectEqual(9, (try g.item(a, &t, 40, 1)).?);
    try testing.expectEqual(null, try g.item(a, &t, 0, 0));
    try testing.expectEqual([2]u32{ 40, 0 }, (try g.find(a, &t, 8)).?);
    try testing.expect(has(&t, t.get(9).?, .table_item));
}
