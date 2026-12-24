//! Which rows of a list, table or tree are picked, by an id that stays a row's own as rows are
//! sorted, added or taken away. The view keeps one and gives it to `.selection`; it then works
//! as a file manager's: a click picks one, the primary modifier adds or takes one, Shift goes
//! from the last picked one, and arrows, Space and the primary modifier with A do from the
//! keyboard.

const std = @import("std");
const App = @import("app").App;

const Selection = @This();

ids: std.AutoArrayHashMapUnmanaged(u64, void) = .empty,
/// Where picking with Shift goes from.
anchor: ?u64 = null,

pub fn deinit(self: *Selection, app: *App) void {
    self.ids.deinit(app.gpa);
    self.* = .{};
}

pub fn has(self: *const Selection, id: u64) bool {
    return self.ids.contains(id);
}

pub fn count(self: *const Selection) usize {
    return self.ids.count();
}

/// The ids picked, in the order picked, until it changes.
pub fn items(self: *const Selection) []const u64 {
    return self.ids.keys();
}

pub fn clear(self: *Selection) void {
    self.ids.clearRetainingCapacity();
    self.anchor = null;
}

/// Picks `id` alone.
pub fn only(self: *Selection, gpa: std.mem.Allocator, id: u64) error{OutOfMemory}!void {
    self.ids.clearRetainingCapacity();
    try self.ids.put(gpa, id, {});
    self.anchor = id;
}

pub fn add(self: *Selection, gpa: std.mem.Allocator, id: u64) error{OutOfMemory}!void {
    try self.ids.put(gpa, id, {});
}

/// Takes `id` out, as when its row is gone.
pub fn remove(self: *Selection, id: u64) void {
    _ = self.ids.orderedRemove(id);
    if (self.anchor == id) self.anchor = null;
}

pub fn toggle(self: *Selection, gpa: std.mem.Allocator, id: u64) error{OutOfMemory}!void {
    if (!self.ids.orderedRemove(id)) try self.ids.put(gpa, id, {});
    self.anchor = id;
}
