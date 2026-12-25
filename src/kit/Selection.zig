//! The selected rows of a list, table or tree, identified by id. Store it in the view and pass it
//! as `.selection`. A click selects one row, Ctrl+click (Command+click on macOS) toggles a row and
//! Shift+click selects a range. Arrow keys, Space and Ctrl+A provide the same functions.

const std = @import("std");
const App = @import("app").App;

const Selection = @This();

ids: std.AutoArrayHashMapUnmanaged(u64, void) = .empty,
/// The start of a range selection.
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

/// Returns the selected ids in the order of selection. Valid until the selection changes.
pub fn items(self: *const Selection) []const u64 {
    return self.ids.keys();
}

pub fn clear(self: *Selection) void {
    self.ids.clearRetainingCapacity();
    self.anchor = null;
}

/// Selects only `id`.
pub fn only(self: *Selection, gpa: std.mem.Allocator, id: u64) error{OutOfMemory}!void {
    self.ids.clearRetainingCapacity();
    try self.ids.put(gpa, id, {});
    self.anchor = id;
}

pub fn add(self: *Selection, gpa: std.mem.Allocator, id: u64) error{OutOfMemory}!void {
    try self.ids.put(gpa, id, {});
}

/// Deselects `id`. Call it when a row is deleted.
pub fn remove(self: *Selection, id: u64) void {
    _ = self.ids.orderedRemove(id);
    if (self.anchor == id) self.anchor = null;
}

pub fn toggle(self: *Selection, gpa: std.mem.Allocator, id: u64) error{OutOfMemory}!void {
    if (!self.ids.orderedRemove(id)) try self.ids.put(gpa, id, {});
    self.anchor = id;
}
