//! The app's menus, tray icon and notifications. Their items dispatch actions:
//!
//!   try app.setMenus(&.{
//!       .{ .text = "File", .items = &.{ .{ .text = "Open…", .action = .of(Open{}) }, .separator, .{ .text = "Quit", .action = .of(Quit{}) } } },
//!       .{ .text = "Edit", .items = &.{ .{ .text = "Copy", .action = .of(zui.editing.Copy{}) } } },
//!   });
//!   try app.setTray(.{ .icon = @embedFile("tray.png"), .tooltip = "Notes", .menu = &.{ … } });
//!   try cx.showNotification(.{ .title = "Copied", .body = "12 files", .action = .of(ShowCopied{}) });

const std = @import("std");
const element = @import("element");

const Menus = @This();
const Allocator = std.mem.Allocator;
const Action = element.Action;

/// A menu of the menu bar.
pub const Menu = struct {
    text: []const u8,
    items: []const Item,

    pub const Item = struct {
        text: []const u8 = "",
        /// The action to dispatch, starting from the focused element. The key bound to it is
        /// displayed in the menu. Created with `.of`.
        action: ?Action = null,
        /// Makes the item checkable and sets its state.
        checked: ?bool = null,
        disabled: bool = false,
        submenu: []const Item = &.{},
        kind: Kind = .item,

        pub const Kind = enum { item, separator };
        pub const separator: Item = .{ .kind = .separator };
    };
};

/// An icon in the system tray with a menu. On macOS it is displayed in the menu bar.
pub const Tray = struct {
    /// The encoded image, such as `@embedFile("tray.png")`. Must outlive the tray icon. Recommended
    /// size: 32 to 64 pixels.
    icon: []const u8,
    /// The tooltip, on platforms that support it.
    tooltip: []const u8 = "",
    menu: []const Menu.Item = &.{},
};

pub const Notification = struct {
    title: []const u8,
    body: []const u8 = "",
    /// The action to dispatch when the notification is clicked. It is dispatched in the most
    /// recently used window, which is brought to the front. Created with `.of`.
    action: ?Action = null,
};

/// How many notifications shown it knows the actions of.
const most_shown = 64;

gpa: Allocator,
bar_arena: std.heap.ArenaAllocator,
tray_arena: std.heap.ArenaAllocator,
bar: []const Menu = &.{},
tray: ?Tray = null,
/// How many times each was set, for what shows them.
bar_version: u32 = 0,
tray_version: u32 = 0,
/// The id of the first item of each: items count on from it, before those of their submenus.
/// An id is never used again, so a pick of a menu since replaced finds nothing.
bar_first: u32 = 1,
tray_first: u32 = 1,
next_id: u32 = 1,
/// Notifications waiting for the system, with texts of their own.
notices: std.ArrayList(Notice) = .empty,
/// Of the ones shown lately, oldest first.
actions: std.ArrayList(struct { id: u32, action: Action }) = .empty,

pub const Notice = struct { id: u32, what: Notification };

pub fn init(gpa: Allocator) Menus {
    return .{ .gpa = gpa, .bar_arena = .init(gpa), .tray_arena = .init(gpa) };
}

pub fn deinit(self: *Menus) void {
    self.bar_arena.deinit();
    self.tray_arena.deinit();
    while (self.takeNotice()) |n| self.freeNotice(n);
    self.notices.deinit(self.gpa);
    self.actions.deinit(self.gpa);
}

pub fn setBar(self: *Menus, menus: []const Menu) error{OutOfMemory}!void {
    var arena: std.heap.ArenaAllocator = .init(self.gpa);
    errdefer arena.deinit();
    const own = try arena.allocator().dupe(Menu, menus);
    var n: u32 = 0;
    for (own) |*m| {
        m.text = try arena.allocator().dupe(u8, m.text);
        m.items = try copy(arena.allocator(), m.items, &n);
    }
    self.bar_arena.deinit();
    self.bar_arena = arena;
    self.bar = own;
    self.bar_first = self.next_id;
    self.next_id += n;
    self.bar_version += 1;
}

pub fn setTray(self: *Menus, tray: ?Tray) error{OutOfMemory}!void {
    var arena: std.heap.ArenaAllocator = .init(self.gpa);
    errdefer arena.deinit();
    var n: u32 = 0;
    const own: ?Tray = if (tray) |t| .{
        .icon = t.icon,
        .tooltip = try arena.allocator().dupe(u8, t.tooltip),
        .menu = try copy(arena.allocator(), t.menu, &n),
    } else null;
    self.tray_arena.deinit();
    self.tray_arena = arena;
    self.tray = own;
    self.tray_first = self.next_id;
    self.next_id += n;
    self.tray_version += 1;
}

fn copy(a: Allocator, items: []const Menu.Item, n: *u32) error{OutOfMemory}![]const Menu.Item {
    const own = try a.dupe(Menu.Item, items);
    n.* += @intCast(own.len);
    for (own) |*it| {
        it.text = try a.dupe(u8, it.text);
        it.submenu = try copy(a, it.submenu, n);
    }
    return own;
}

/// The action of the item `id`, if it has one and can be picked.
pub fn picked(self: *const Menus, id: u32) ?Action {
    var at = self.tray_first;
    if (self.tray) |t| if (within(t.menu, id, &at)) |it| return actionOf(it);
    at = self.bar_first;
    for (self.bar) |m| if (within(m.items, id, &at)) |it| return actionOf(it);
    return null;
}

fn actionOf(it: Menu.Item) ?Action {
    return if (it.disabled) null else it.action;
}

fn within(items: []const Menu.Item, id: u32, at: *u32) ?Menu.Item {
    const first = at.*;
    if (id >= first and id < first + items.len) return items[id - first];
    at.* += @intCast(items.len);
    for (items) |it| if (within(it.submenu, id, at)) |found| return found;
    return null;
}

pub fn notify(self: *Menus, what: Notification) error{OutOfMemory}!void {
    try self.notices.ensureUnusedCapacity(self.gpa, 1);
    if (what.action != null) {
        if (self.actions.items.len == most_shown) _ = self.actions.orderedRemove(0);
        try self.actions.ensureUnusedCapacity(self.gpa, 1);
    }
    const title = try self.gpa.dupe(u8, what.title);
    errdefer self.gpa.free(title);
    const id = self.next_id;
    self.notices.appendAssumeCapacity(.{ .id = id, .what = .{ .title = title, .body = try self.gpa.dupe(u8, what.body), .action = what.action } });
    self.next_id += 1;
    if (what.action) |a| self.actions.appendAssumeCapacity(.{ .id = id, .action = a });
}

/// The oldest notification not shown yet, for `freeNotice`.
pub fn takeNotice(self: *Menus) ?Notice {
    return if (self.notices.items.len == 0) null else self.notices.orderedRemove(0);
}

pub fn freeNotice(self: *Menus, n: Notice) void {
    self.gpa.free(n.what.title);
    self.gpa.free(n.what.body);
}

/// The action of the notification `id`, once.
pub fn clicked(self: *Menus, id: u32) ?Action {
    for (self.actions.items, 0..) |a, i| if (a.id == id) return self.actions.orderedRemove(i).action;
    return null;
}

test "items are found by the ids they were shown with, and those of a menu since replaced are not" {
    const Go = struct { n: u32 };
    var m: Menus = .init(std.testing.allocator);
    defer m.deinit();
    try m.setTray(.{ .icon = "", .menu = &.{
        .{ .text = "One", .action = .of(Go{ .n = 1 }) },
        .separator,
        .{ .text = "More", .submenu = &.{ .{ .text = "Two", .action = .of(Go{ .n = 2 }) }, .{ .text = "Off", .action = .of(Go{ .n = 9 }), .disabled = true } } },
        .{ .text = "Three", .action = .of(Go{ .n = 3 }) },
    } });
    const n = struct {
        fn n(menus: *const Menus, id: u32) ?u32 {
            return if (menus.picked(id)) |a| a.as(Go).?.n else null;
        }
    }.n;
    // Those of the menu first, then those of the submenus.
    for ([_]?u32{ 1, null, null, 3, 2, null, null }, m.tray_first..) |want, id| try std.testing.expectEqual(want, n(&m, @intCast(id)));
    const old = m.tray_first;
    try m.setTray(.{ .icon = "", .menu = &.{.{ .text = "Four", .action = .of(Go{ .n = 4 }) }} });
    try std.testing.expectEqual(null, n(&m, old));
    try std.testing.expectEqual(4, n(&m, m.tray_first));
    try m.setBar(&.{ .{ .text = "File", .items = &.{.{ .text = "Five", .action = .of(Go{ .n = 5 }) }} }, .{ .text = "Edit", .items = &.{.{ .text = "Six", .action = .of(Go{ .n = 6 }) }} } });
    try std.testing.expectEqual(6, n(&m, m.bar_first + 1));
    try std.testing.expectEqual(4, n(&m, m.tray_first));
}
