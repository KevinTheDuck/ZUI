//! Assigns draw orders: a primitive draws after everything earlier it overlaps and shares an
//! order with everything it does not, so sorting by order batches without changing the image.

const std = @import("std");
const Bounds = @import("primitives.zig").Bounds;

const BoundsGrid = @This();

const cell_size = 128.0;
const dim = 32;

entries: std.ArrayList(Entry) = .empty,
cells: [dim * dim]std.ArrayList(u32) = @splat(.empty),

const Entry = struct {
    bounds: Bounds,
    order: u32,
};

pub fn deinit(self: *BoundsGrid, gpa: std.mem.Allocator) void {
    self.entries.deinit(gpa);
    for (&self.cells) |*cell| cell.deinit(gpa);
}

pub fn clear(self: *BoundsGrid) void {
    for (self.entries.items) |e| {
        const r = range(e.bounds);
        var y = r.y0;
        while (y <= r.y1) : (y += 1) {
            var x = r.x0;
            while (x <= r.x1) : (x += 1) self.cells[y * dim + x].clearRetainingCapacity();
        }
    }
    self.entries.clearRetainingCapacity();
}

pub fn insert(self: *BoundsGrid, gpa: std.mem.Allocator, bounds: Bounds) !u32 {
    const r = range(bounds);
    var max: u32 = 0;
    var y = r.y0;
    while (y <= r.y1) : (y += 1) {
        var x = r.x0;
        while (x <= r.x1) : (x += 1) {
            for (self.cells[y * dim + x].items) |i| {
                const e = self.entries.items[i];
                if (e.order > max and e.bounds.overlaps(bounds)) max = e.order;
            }
        }
    }
    const index: u32 = @intCast(self.entries.items.len);
    try self.entries.append(gpa, .{ .bounds = bounds, .order = max + 1 });
    y = r.y0;
    while (y <= r.y1) : (y += 1) {
        var x = r.x0;
        while (x <= r.x1) : (x += 1) try self.cells[y * dim + x].append(gpa, index);
    }
    return max + 1;
}

const Range = struct { x0: usize, y0: usize, x1: usize, y1: usize };

// Bounds past the grid clamp to its edge cells, which keeps every overlap in a shared cell.
fn range(b: Bounds) Range {
    return .{ .x0 = cellOf(b.x), .y0 = cellOf(b.y), .x1 = cellOf(b.x + b.w), .y1 = cellOf(b.y + b.h) };
}

fn cellOf(v: f32) usize {
    return @intFromFloat(std.math.clamp(@floor(v / cell_size), 0, dim - 1));
}

test "orders follow overlap, not insertion" {
    const gpa = std.testing.allocator;
    var grid: BoundsGrid = .{};
    defer grid.deinit(gpa);
    try std.testing.expectEqual(@as(u32, 1), try grid.insert(gpa, .{ .x = 0, .y = 0, .w = 500, .h = 500 }));
    try std.testing.expectEqual(@as(u32, 2), try grid.insert(gpa, .{ .x = 10, .y = 10, .w = 20, .h = 20 }));
    try std.testing.expectEqual(@as(u32, 2), try grid.insert(gpa, .{ .x = 300, .y = 300, .w = 20, .h = 20 }));
    try std.testing.expectEqual(@as(u32, 3), try grid.insert(gpa, .{ .x = 25, .y = 25, .w = 20, .h = 20 }));
    try std.testing.expectEqual(@as(u32, 1), try grid.insert(gpa, .{ .x = -900, .y = 600, .w = 20, .h = 20 }));
    grid.clear();
    try std.testing.expectEqual(@as(u32, 1), try grid.insert(gpa, .{ .x = 25, .y = 25, .w = 20, .h = 20 }));
}
