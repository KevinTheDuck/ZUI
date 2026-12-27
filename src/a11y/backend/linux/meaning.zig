//! What a node is in AT-SPI's words: its role, its states and what it can be asked.

const std = @import("std");
const Grid = @import("../../Grid.zig");
const Tree = @import("../../Tree.zig");
const Node = Tree.Node;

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
        .toggle_switch => .{ 130, "switch" },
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

/// `active` is whether its window is the one being used.
pub fn states(tree: *const Tree, n: *const Node, active: bool) States {
    var s: States = .initMany(&.{ .visible, .showing });
    if (!n.disabled) s.setUnion(.initMany(&.{ .enabled, .sensitive }));
    if (n.role == .window) {
        s.setPresent(.active, active);
        return s;
    }
    s.setPresent(.focusable, n.can.focus);
    s.setPresent(.focused, active and tree.reading() == n.id);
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

pub const Interface = enum { Accessible, Application, Component, Action, Value, Text, EditableText, Table, TableCell };

pub fn has(tree: *const Tree, n: *const Node, what: Interface) bool {
    return switch (what) {
        .Accessible, .Component => true,
        .Application => false,
        .Action => n.can.click or n.can.step,
        .Value => n.range != null,
        // `Value` has the text of a number.
        .Text => n.selection != null or (n.value.len > 0 and n.range == null),
        .EditableText => n.can.set_text,
        .Table => Grid.isTable(n),
        .TableCell => n.is(.cell) and Grid.tableOf(tree, n) != null,
    };
}
