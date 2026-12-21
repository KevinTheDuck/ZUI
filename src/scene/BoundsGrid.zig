//! Assigns draw orders: a primitive draws after everything earlier it overlaps and shares an
//! order with everything it does not, so sorting by order batches without changing the image.

const std = @import("std");
const Bounds = @import("primitives.zig").Bounds;

const BoundsGrid = @This();

const cell_size = 128.0;
const dim = 32;
const large_cell_limit = 16;

entries: std.ArrayList(Entry) = .empty,
large: std.ArrayList(u32) = .empty,
large_max: u32 = 0,
cells: [dim * dim]std.ArrayList(u32) = @splat(.empty),
cell_max: [dim * dim]u32 = @splat(0),
dirty_cells: [dim * dim / 64]u64 = @splat(0),

const Entry = struct {
    bounds: Bounds,
    order: u32,
};

pub fn deinit(self: *BoundsGrid, gpa: std.mem.Allocator) void {
    self.entries.deinit(gpa);
    self.large.deinit(gpa);
    for (&self.cells) |*cell| cell.deinit(gpa);
}

pub fn clear(self: *BoundsGrid) void {
    for (&self.dirty_cells, 0..) |*word, wi| {
        var bits = word.*;
        while (bits != 0) {
            const bit = @ctz(bits);
            const idx = wi * 64 + bit;
            self.cells[idx].clearRetainingCapacity();
            self.cell_max[idx] = 0;
            bits &= bits - 1;
        }
        word.* = 0;
    }
    self.large.clearRetainingCapacity();
    self.large_max = 0;
    self.entries.clearRetainingCapacity();
}

pub fn insert(self: *BoundsGrid, gpa: std.mem.Allocator, bounds: Bounds) !u32 {
    const r = range(bounds);
    var max: u32 = 0;
    if (self.large_max > max) {
        for (self.large.items) |i| {
            const e = self.entries.items[i];
            if (e.order > max and e.bounds.overlaps(bounds)) max = e.order;
        }
    }
    var y = r.y0;
    while (y <= r.y1) : (y += 1) {
        var x = r.x0;
        while (x <= r.x1) : (x += 1) {
            const c = y * dim + x;
            if (self.cell_max[c] <= max) continue;
            for (self.cells[c].items) |i| {
                const e = self.entries.items[i];
                if (e.order > max and e.bounds.overlaps(bounds)) max = e.order;
            }
        }
    }
    const order = max + 1;
    const index: u32 = @intCast(self.entries.items.len);
    try self.entries.append(gpa, .{ .bounds = bounds, .order = order });
    const cell_count = (r.x1 - r.x0 + 1) * (r.y1 - r.y0 + 1);
    if (cell_count > large_cell_limit) {
        try self.large.append(gpa, index);
        self.large_max = @max(self.large_max, order);
    } else {
        y = r.y0;
        while (y <= r.y1) : (y += 1) {
            var x = r.x0;
            while (x <= r.x1) : (x += 1) {
                const c = y * dim + x;
                try self.cells[c].append(gpa, index);
                self.cell_max[c] = @max(self.cell_max[c], order);
                self.dirty_cells[c >> 6] |= @as(u64, 1) << @intCast(c & 63);
            }
        }
    }
    return order;
}

const Range = struct { x0: usize, y0: usize, x1: usize, y1: usize };

// Bounds past the grid clamp to its edge cells, which keeps every overlap in a shared cell.
fn range(b: Bounds) Range {
    const x0 = cellOf(b.x);
    const y0 = cellOf(b.y);
    // Never before its start, however little sense the bounds make.
    return .{ .x0 = x0, .y0 = y0, .x1 = @max(x0, cellOf(b.x + b.w)), .y1 = @max(y0, cellOf(b.y + b.h)) };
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

test "large quads stay out of grid cells while still ordering overlaps accurately" {
    const gpa = std.testing.allocator;
    var grid: BoundsGrid = .{};
    defer grid.deinit(gpa);

    try std.testing.expectEqual(@as(u32, 1), try grid.insert(gpa, .{ .x = 0, .y = 0, .w = 1280, .h = 800 }));
    try std.testing.expectEqual(@as(usize, 1), grid.large.items.len);
    for (grid.cells) |cell| try std.testing.expectEqual(@as(usize, 0), cell.items.len);

    try std.testing.expectEqual(@as(u32, 2), try grid.insert(gpa, .{ .x = 10, .y = 10, .w = 40, .h = 40 }));
    try std.testing.expectEqual(@as(u32, 2), try grid.insert(gpa, .{ .x = 500, .y = 500, .w = 40, .h = 40 }));
    try std.testing.expectEqual(@as(u32, 3), try grid.insert(gpa, .{ .x = 20, .y = 20, .w = 40, .h = 40 }));
    try std.testing.expectEqual(@as(u32, 4), try grid.insert(gpa, .{ .x = 0, .y = 0, .w = 1280, .h = 800 }));
    try std.testing.expectEqual(@as(usize, 2), grid.large.items.len);
    try std.testing.expectEqual(@as(u32, 5), try grid.insert(gpa, .{ .x = 900, .y = 600, .w = 40, .h = 40 }));

    grid.clear();
    try std.testing.expectEqual(@as(usize, 0), grid.large.items.len);
    try std.testing.expectEqual(@as(u32, 0), grid.large_max);
    for (grid.cells) |cell| try std.testing.expectEqual(@as(usize, 0), cell.items.len);
    try std.testing.expectEqual(@as(u32, 1), try grid.insert(gpa, .{ .x = 20, .y = 20, .w = 40, .h = 40 }));
}

test "bounds that make no sense are kept, not a crash" {
    const gpa = std.testing.allocator;
    var grid: BoundsGrid = .{};
    defer grid.deinit(gpa);
    const nan = std.math.nan(f32);
    _ = try grid.insert(gpa, .{ .x = 900, .y = 900, .w = -800, .h = -800 });
    _ = try grid.insert(gpa, .{ .x = nan, .y = nan, .w = nan, .h = nan });
    _ = try grid.insert(gpa, .{ .x = 10, .y = 10, .w = nan, .h = std.math.inf(f32) });
}
