//! What an element is to assistive technology: its role, name and state, as ARIA gives them
//! (`.a11y = .{ .role = .checkbox, .toggled = .on }`). The accessibility tree is built from
//! these. Input already acts on roles as the ARIA authoring practices describe: controls take
//! focus by themselves, Enter and Space activate them, arrow keys move between the items of a
//! group, and Tab stops once in a group.

const std = @import("std");

const A11y = @This();

role: Role = .generic,
/// The accessible name, as `aria-label`, for one its text does not give (an icon button).
label: ?[]const u8 = null,
description: ?[]const u8 = null,
/// Checked, on or pressed: a checkbox, switch, radio, toggle button or checkable menu item.
toggled: ?Toggled = null,
/// Whether what it opens (a menu, a disclosure, a combo box's list) is open.
expanded: ?bool = null,
/// The option or row the arrow keys are on while focus stays on its list or its input, as
/// `aria-activedescendant` names it.
active: bool = false,
/// Which way a column header sorts its column, when it does.
sorted: ?Sorted = null,
/// Its text can be read and copied but not changed.
read_only: bool = false,
/// A slider's or progress bar's value in its range.
range: ?Range = null,
/// A field that must be filled, and one whose value will not do.
required: bool = false,
invalid: bool = false,
/// Announced when it changes, as `aria-live`: toasts and status lines.
live: Live = .off,
/// A heading's level, 1 to 6, or a tree item's, from 1.
level: u8 = 0,
/// Where it is among the items of a list that builds only those that show, from 1, and how many
/// there are.
position: u32 = 0,
count: u32 = 0,
/// Shuts out the rest of the window, as `aria-modal` with a backdrop: Tab keeps focus in the
/// topmost such box, and the wheel scrolls nothing behind it.
modal: bool = false,
/// False for the options of a list that focus stays outside of, as `aria-activedescendant`
/// has them: the input that filters a command palette's list keeps focus, and the active
/// option is marked by `toggled`.
focusable: bool = true,

pub const Toggled = enum { off, on, mixed };
pub const Sorted = enum { up, down };
pub const Range = struct { value: f32, min: f32 = 0, max: f32 = 100, step: ?f32 = null };
pub const Live = enum { off, polite, assertive };

/// AccessKit's roles that components need, named as ARIA names them.
pub const Role = enum {
    /// A box with no meaning of its own, left out of the tree.
    generic,
    button,
    link,
    checkbox,
    @"switch",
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
    /// A number typed or stepped.
    spin_button,
    slider,
    progress_indicator,
    scroll_view,
    separator,
    group,
    toolbar,
    list,
    list_item,
    /// Rows of cells: `grid` when its cells are moved between and picked.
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

    /// Whether an element with the role takes focus without a focus key, as native
    /// controls do.
    pub fn focusable(r: Role) bool {
        return switch (r) {
            .button, .link, .checkbox, .@"switch", .radio, .tab, .menu_item, .menu_item_checkbox, .menu_item_radio, .option, .combo_box, .text_input, .multiline_text_input, .search_input, .spin_button, .slider, .tree_item => true,
            else => false,
        };
    }

    /// Whether a key activates it as a click: Space for what toggles or picks, Enter for
    /// what acts.
    pub fn activatedBy(r: Role, key: enum { enter, space }) bool {
        return switch (r) {
            .button, .tab, .option, .menu_item, .menu_item_checkbox, .menu_item_radio, .combo_box, .column_header => true,
            .link => key == .enter,
            .checkbox, .@"switch", .radio => key == .space,
            else => false,
        };
    }

    /// Whether its text is its name, as a button's is, rather than something in it.
    pub fn namedByContent(r: Role) bool {
        return switch (r) {
            .button, .link, .checkbox, .@"switch", .radio, .tab, .menu_item, .menu_item_checkbox, .menu_item_radio, .option, .combo_box, .heading, .tooltip, .column_header, .cell, .tree_item => true,
            else => false,
        };
    }

    /// Whether text is typed in it.
    pub fn typed(r: Role) bool {
        return switch (r) {
            .text_input, .multiline_text_input, .search_input, .combo_box, .spin_button => true,
            else => false,
        };
    }

    /// The group an item moves within by arrow keys, and whether picking follows focus.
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
        /// Moving to an item picks it, as tabs and radio buttons do.
        select: bool,

        pub fn holds(g: Group, r: Role) bool {
            return std.mem.indexOfScalar(Role, g.roles, r) != null;
        }
    };
};
