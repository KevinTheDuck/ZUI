//! What screen readers asked of the app that is not done yet, oldest first.

const std = @import("std");
const input = @import("input");

const Requests = @This();
const Allocator = std.mem.Allocator;

pub const Request = struct { window: u32, node: u64, what: input.Act };

waiting: std.ArrayList(Request) = .empty,

pub fn deinit(self: *Requests, gpa: Allocator) void {
    self.drop(gpa);
    self.waiting.deinit(gpa);
}

/// Copies the text of `r`.
pub fn add(self: *Requests, gpa: Allocator, r: Request) error{OutOfMemory}!void {
    var own = r;
    if (r.what == .set_text) own.what = .{ .set_text = try gpa.dupe(u8, r.what.set_text) };
    errdefer done(gpa, own);
    try self.waiting.append(gpa, own);
}

/// The oldest; `done` with it after.
pub fn take(self: *Requests) ?Request {
    return if (self.waiting.items.len == 0) null else self.waiting.orderedRemove(0);
}

pub fn done(gpa: Allocator, r: Request) void {
    if (r.what == .set_text) gpa.free(r.what.set_text);
}

pub fn drop(self: *Requests, gpa: Allocator) void {
    while (self.take()) |r| done(gpa, r);
}

test "requests are taken in order, and those left are freed" {
    const gpa = std.testing.allocator;
    var self: Requests = .{};
    defer self.deinit(gpa);
    var text = "abc".*;
    try self.add(gpa, .{ .window = 1, .node = 2, .what = .{ .set_text = &text } });
    try self.add(gpa, .{ .window = 1, .node = 3, .what = .click });
    try self.add(gpa, .{ .window = 1, .node = 4, .what = .{ .set_text = "left" } });
    @memset(&text, 'x');
    const first = self.take().?;
    try std.testing.expectEqualStrings("abc", first.what.set_text);
    done(gpa, first);
    try std.testing.expectEqual(3, self.take().?.node);
}
