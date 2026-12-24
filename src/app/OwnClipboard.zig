//! The clipboard an app has to itself until a platform gives it the system's: in tests, and
//! where windows are drawn without one.

const std = @import("std");
const Clipboard = @import("input").editing.Clipboard;

const OwnClipboard = @This();

gpa: std.mem.Allocator,
copied: std.ArrayList(u8) = .empty,
selected: std.ArrayList(u8) = .empty,

pub fn deinit(self: *OwnClipboard) void {
    self.copied.deinit(self.gpa);
    self.selected.deinit(self.gpa);
}

pub fn clipboard(self: *OwnClipboard) Clipboard {
    return .{
        .ctx = self,
        .get = Of("copied").get,
        .set = Of("copied").set,
        .get_primary = Of("selected").get,
        .set_primary = Of("selected").set,
    };
}

fn Of(comptime field: []const u8) type {
    return struct {
        fn get(ctx: *anyopaque, gpa: std.mem.Allocator) error{ Clipboard, OutOfMemory }![]u8 {
            const self: *OwnClipboard = @ptrCast(@alignCast(ctx));
            return gpa.dupe(u8, @field(self, field).items);
        }
        fn set(ctx: *anyopaque, _: std.mem.Allocator, text: []const u8) error{ Clipboard, OutOfMemory }!void {
            const self: *OwnClipboard = @ptrCast(@alignCast(ctx));
            const list = &@field(self, field);
            try list.ensureTotalCapacity(self.gpa, text.len);
            list.clearRetainingCapacity();
            list.appendSliceAssumeCapacity(text);
        }
    };
}
