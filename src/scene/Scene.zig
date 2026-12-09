const std = @import("std");
const Color = @import("core").Color;
const p = @import("primitives.zig");

const Scene = @This();

quads: std.ArrayList(p.Quad) = .empty,
shadows: std.ArrayList(p.Shadow) = .empty,
batches: std.ArrayList(Batch) = .empty,

pub const Kind = enum { quad, shadow };

/// A run of consecutive primitives of one kind, in paint order.
pub const Batch = struct {
    kind: Kind,
    start: u32,
    count: u32,
};

pub fn deinit(self: *Scene, gpa: std.mem.Allocator) void {
    self.quads.deinit(gpa);
    self.shadows.deinit(gpa);
    self.batches.deinit(gpa);
}

pub fn clear(self: *Scene) void {
    self.quads.clearRetainingCapacity();
    self.shadows.clearRetainingCapacity();
    self.batches.clearRetainingCapacity();
}

fn extend(self: *Scene, gpa: std.mem.Allocator, kind: Kind, index: usize) !void {
    if (self.batches.items.len > 0) {
        const last = &self.batches.items[self.batches.items.len - 1];
        if (last.kind == kind) {
            last.count += 1;
            return;
        }
    }
    try self.batches.append(gpa, .{ .kind = kind, .start = @intCast(index), .count = 1 });
}

pub const QuadOptions = struct {
    background: Color = .transparent,
    border_color: Color = .transparent,
    border_widths: p.Edges = .{},
    corner_radii: p.Corners = .{},
};

pub fn addQuad(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds, opts: QuadOptions) !void {
    try self.batches.ensureUnusedCapacity(gpa, 1);
    try self.quads.append(gpa, .{
        .bounds = bounds,
        .background = .from(opts.background),
        .border_color = .from(opts.border_color),
        .border_widths = opts.border_widths,
        .corner_radii = opts.corner_radii.fit(bounds.w, bounds.h),
    });
    try self.extend(gpa, .quad, self.quads.items.len - 1);
}

/// A CSS outer `box-shadow` cast by a box with these bounds and radii.
pub const ShadowOptions = struct {
    color: Color,
    offset_x: f32 = 0,
    offset_y: f32 = 0,
    blur: f32 = 0,
    spread: f32 = 0,
};

pub fn addShadow(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds, radii: p.Corners, opts: ShadowOptions) !void {
    const s = opts.spread;
    const fitted = radii.fit(bounds.w, bounds.h);
    try self.batches.ensureUnusedCapacity(gpa, 1);
    try self.shadows.append(gpa, .{
        .bounds = .{
            .x = bounds.x + opts.offset_x - s,
            .y = bounds.y + opts.offset_y - s,
            .w = @max(bounds.w + 2 * s, 0),
            .h = @max(bounds.h + 2 * s, 0),
        },
        .corner_radii = .{
            .top_left = spreadRadius(fitted.top_left, s),
            .top_right = spreadRadius(fitted.top_right, s),
            .bottom_right = spreadRadius(fitted.bottom_right, s),
            .bottom_left = spreadRadius(fitted.bottom_left, s),
        },
        .color = .from(opts.color),
        .blur = opts.blur,
    });
    try self.extend(gpa, .shadow, self.shadows.items.len - 1);
}

fn spreadRadius(r: f32, spread: f32) f32 {
    return if (r > 0) @max(r + spread, 0) else 0;
}

test "batches follow paint order" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{};
    defer scene.deinit(gpa);
    const b: p.Bounds = .{ .x = 0, .y = 0, .w = 10, .h = 10 };
    try scene.addQuad(gpa, b, .{});
    try scene.addShadow(gpa, b, .{}, .{ .color = .black });
    try scene.addShadow(gpa, b, .{}, .{ .color = .black });
    try scene.addQuad(gpa, b, .{});
    try std.testing.expectEqualSlices(Batch, &.{
        .{ .kind = .quad, .start = 0, .count = 1 },
        .{ .kind = .shadow, .start = 0, .count = 2 },
        .{ .kind = .quad, .start = 1, .count = 1 },
    }, scene.batches.items);
}

test "spread grows bounds and rounded corners only" {
    var scene: Scene = .{};
    defer scene.deinit(std.testing.allocator);
    const radii: p.Corners = .{ .top_left = 10 };
    try scene.addShadow(std.testing.allocator, .{ .x = 0, .y = 0, .w = 100, .h = 50 }, radii, .{ .color = .black, .offset_y = 4, .spread = 2 });
    const sh = scene.shadows.items[0];
    try std.testing.expectEqual(@as(f32, 2), sh.bounds.y);
    try std.testing.expectEqual(@as(f32, 104), sh.bounds.w);
    try std.testing.expectEqual(@as(f32, 12), sh.corner_radii.top_left);
    try std.testing.expectEqual(@as(f32, 0), sh.corner_radii.top_right);
}
