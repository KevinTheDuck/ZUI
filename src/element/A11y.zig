//! The accessible role, name and state of an element, based on ARIA: `.a11y = .{ .role = .checkbox,
//! .toggled = .on }`. The role also determines keyboard behavior, as described by the ARIA
//! Authoring Practices: controls are focusable, Enter and Space activate them, arrow keys move
//! between the items of a group, and a group is a single tab stop.

const std = @import("std");

const A11y = @This();

role: Role = .generic,
/// The accessible name, for elements whose text does not provide one. Equivalent to `aria-label`.
label: ?[]const u8 = null,
description: ?[]const u8 = null,
/// The state of a checkbox, switch, radio button, toggle button or checkable menu item.
toggled: ?Toggled = null,
/// Whether the content controlled by this element, such as a menu or a list, is expanded.
expanded: ?bool = null,
/// Whether this is the active item of a list or input that retains focus. Equivalent to
/// `aria-activedescendant`.
active: bool = false,
/// The sort direction of a column header.
sorted: ?Sorted = null,
/// Whether the text can be selected but not edited.
read_only: bool = false,
/// The value and limits of a slider or progress bar.
range: ?Range = null,
/// The value as text, when its number is not how it is displayed, such as "100%" or "Medium".
/// Equivalent to `aria-valuetext`.
value_text: ?[]const u8 = null,
/// Whether a value is required.
required: bool = false,
/// Whether the value is invalid.
invalid: bool = false,
/// Whether changes are announced. Equivalent to `aria-live`.
live: Live = .off,
/// The level of a heading, from 1 to 6, or of a tree item, starting at 1.
level: u8 = 0,
/// The position of the item in a virtualized list, starting at 1.
position: u32 = 0,
/// The total number of items in a virtualized list.
count: u32 = 0,
/// The number of columns of a table whose cells are its direct children, as in a CSS grid. Every
/// `columns` cells form a row, so the cells need no row elements around them.
columns: u32 = 0,
/// Whether content outside the element is inert. Focus stays inside the topmost modal element, and
/// content behind it does not scroll.
modal: bool = false,
/// Whether the element is what is seen as the input inside it, so that a screen reader has its
/// bounds for the input's.
input_box: bool = false,
/// Whether an element with a focusable role can receive focus. Set it to false for options of a
/// list whose input retains focus.
focusable: bool = true,

pub const Toggled = enum { off, on, mixed };
pub const Sorted = enum { up, down };
pub const Range = struct { value: f32, min: f32 = 0, max: f32 = 100, step: ?f32 = null };
pub const Live = enum { off, polite, assertive };

/// Roles use ARIA names.
pub const Role = enum {
    /// An element without semantics. Not included in the accessibility tree.
    generic,
    button,
    link,
    checkbox,
    toggle_switch,
    radio,
    radio_group,
    tab,
    tab_list,
    tab_panel,
    menu,
    menu_bar,
    menu_item,
    menu_item_checkbox,
    menu_item_radio,
    list_box,
    option,
    combo_box,
    dialog,
    alert_dialog,
    alert,
    status,
    tooltip,
    text_input,
    multiline_text_input,
    search_input,
    /// An input for a number that can be incremented and decremented.
    spin_button,
    slider,
    progress_indicator,
    scroll_view,
    separator,
    group,
    toolbar,
    list,
    list_item,
    /// A table for reading. Use `grid` for tables with cells that can be navigated and selected.
    table,
    grid,
    row,
    cell,
    column_header,
    tree,
    tree_item,
    heading,
    image,
    label,

    /// Returns whether elements with this role are focusable by default.
    pub fn focusable(r: Role) bool {
        return switch (r) {
            .button, .link, .checkbox, .toggle_switch, .radio, .tab, .menu_item, .menu_item_checkbox, .menu_item_radio, .option, .combo_box, .text_input, .multiline_text_input, .search_input, .spin_button, .slider, .tree_item => true,
            else => false,
        };
    }

    /// Returns whether a key activates elements with this role.
    pub fn activatedBy(r: Role, key: enum { enter, space }) bool {
        return switch (r) {
            .button, .tab, .option, .menu_item, .menu_item_checkbox, .menu_item_radio, .combo_box, .column_header => true,
            .link => key == .enter,
            .checkbox, .toggle_switch, .radio => key == .space,
            else => false,
        };
    }

    /// Returns whether elements with this role are named by their text content.
    pub fn namedByContent(r: Role) bool {
        return switch (r) {
            .button, .link, .checkbox, .toggle_switch, .radio, .tab, .menu_item, .menu_item_checkbox, .menu_item_radio, .option, .combo_box, .heading, .tooltip, .column_header, .cell, .tree_item => true,
            else => false,
        };
    }

    /// Returns whether elements with this role accept text input.
    pub fn typed(r: Role) bool {
        return switch (r) {
            .text_input, .multiline_text_input, .search_input, .combo_box, .spin_button => true,
            else => false,
        };
    }

    /// Returns the group in which arrow keys move focus from an item with this role.
    pub fn itemsIn(r: Role) ?Group {
        return switch (r) {
            .radio => .{ .roles = &.{.radio_group}, .axis = .both, .select = true },
            .tab => .{ .roles = &.{.tab_list}, .axis = .horizontal, .select = true },
            .menu_item, .menu_item_checkbox, .menu_item_radio => .{ .roles = &.{ .menu, .menu_bar }, .axis = .vertical, .select = false },
            .option => .{ .roles = &.{.list_box}, .axis = .vertical, .select = false },
            .tree_item => .{ .roles = &.{.tree}, .axis = .vertical, .select = false },
            .column_header => .{ .roles = &.{.row}, .axis = .horizontal, .select = false },
            .button => .{ .roles = &.{.toolbar}, .axis = .horizontal, .select = false },
            else => null,
        };
    }

    pub const Group = struct {
        roles: []const Role,
        axis: enum { horizontal, vertical, both },
        /// Whether moving focus to an item also selects it.
        select: bool,

        pub fn holds(g: Group, r: Role) bool {
            return std.mem.indexOfScalar(Role, g.roles, r) != null;
        }
    };
};
