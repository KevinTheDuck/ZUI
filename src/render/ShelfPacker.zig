//! Packs rectangles into rows ("shelves"), best-fit by height. Glyphs of one size share a shelf.

const std = @import("std");

const ShelfPacker = @This();

width: u32,
height: u32,
shelves: std.ArrayList(Shelf) = .empty,
next_y: u32 = 0,

const Shelf = struct { y: u32, h: u32, x: u32 };

pub fn init(width: u32, height: u32) ShelfPacker {
    return .{ .width = width, .height = height };
}

pub fn deinit(self: *ShelfPacker, gpa: std.mem.Allocator) void {
    self.shelves.deinit(gpa);
}

pub fn reset(self: *ShelfPacker) void {
    self.shelves.clearRetainingCapacity();
    self.next_y = 0;
}

/// The top-left corner of a free w × h area, or null when the page is full.
pub fn alloc(self: *ShelfPacker, gpa: std.mem.Allocator, w: u32, h: u32) error{OutOfMemory}!?[2]u32 {
    if (w > self.width or h > self.height) return null;
    var best: ?*Shelf = null;
    for (self.shelves.items) |*s| {
        if (s.h >= h and s.h <= h + h / 2 + 2 and self.width - s.x >= w) {
            if (best == null or s.h < best.?.h) best = s;
        }
    }
    if (best) |s| {
        defer s.x += w;
        return .{ s.x, s.y };
    }
    if (self.height - self.next_y < h) return null;
    try self.shelves.append(gpa, .{ .y = self.next_y, .h = h, .x = w });
    defer self.next_y += h;
    return .{ 0, self.next_y };
}

test "fills shelves, then reports full" {
    const gpa = std.testing.allocator;
    var p: ShelfPacker = .init(100, 20);
    defer p.deinit(gpa);
    try std.testing.expectEqual([2]u32{ 0, 0 }, (try p.alloc(gpa, 60, 10)).?);
    try std.testing.expectEqual([2]u32{ 60, 0 }, (try p.alloc(gpa, 40, 9)).?);
    try std.testing.expectEqual([2]u32{ 0, 10 }, (try p.alloc(gpa, 30, 10)).?);
    try std.testing.expectEqual(@as(?[2]u32, null), try p.alloc(gpa, 10, 11));
    p.reset();
    try std.testing.expectEqual([2]u32{ 0, 0 }, (try p.alloc(gpa, 10, 11)).?);
}
