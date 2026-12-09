const std = @import("std");
const Color = @import("core").Color;
const p = @import("primitives.zig");
const Transform = @import("Transform.zig");
const BoundsGrid = @import("BoundsGrid.zig");

const Scene = @This();

quads: std.ArrayList(p.Quad) = .empty,
shadows: std.ArrayList(p.Shadow) = .empty,
stops: std.ArrayList(p.Stop) = .empty,
transforms: std.ArrayList(Transform) = .empty,
clips: std.ArrayList(p.Clip) = .empty,
batches: std.ArrayList(Batch) = .empty,
clip_rects: std.ArrayList(p.Bounds) = .empty,
transform_stack: std.ArrayList(u32) = .empty,
clip_stack: std.ArrayList(u32) = .empty,
grid: BoundsGrid = .{},

pub const Kind = enum { shadow, quad };

/// A run of primitives of one kind, contiguous in that kind's array after `finish`.
pub const Batch = struct {
    kind: Kind,
    start: u32,
    count: u32,
};

pub fn deinit(self: *Scene, gpa: std.mem.Allocator) void {
    self.quads.deinit(gpa);
    self.shadows.deinit(gpa);
    self.stops.deinit(gpa);
    self.transforms.deinit(gpa);
    self.clips.deinit(gpa);
    self.batches.deinit(gpa);
    self.clip_rects.deinit(gpa);
    self.transform_stack.deinit(gpa);
    self.clip_stack.deinit(gpa);
    self.grid.deinit(gpa);
}

pub fn clear(self: *Scene) void {
    self.quads.clearRetainingCapacity();
    self.shadows.clearRetainingCapacity();
    self.stops.clearRetainingCapacity();
    self.transforms.clearRetainingCapacity();
    self.clips.clearRetainingCapacity();
    self.batches.clearRetainingCapacity();
    self.clip_rects.clearRetainingCapacity();
    self.transform_stack.clearRetainingCapacity();
    self.clip_stack.clearRetainingCapacity();
    self.grid.clear();
}

// Index 0 of transforms and clips is the identity and "no clip".
fn ensureRoots(self: *Scene, gpa: std.mem.Allocator) !void {
    if (self.transforms.items.len > 0) return;
    try self.transforms.append(gpa, .identity);
    try self.clips.append(gpa, std.mem.zeroes(p.Clip));
    try self.clip_rects.append(gpa, .everything);
}

fn currentTransform(self: *const Scene) u32 {
    return if (self.transform_stack.items.len == 0) 0 else self.transform_stack.items[self.transform_stack.items.len - 1];
}

fn currentClip(self: *const Scene) u32 {
    return if (self.clip_stack.items.len == 0) 0 else self.clip_stack.items[self.clip_stack.items.len - 1];
}

/// Applies `t` to everything added until the matching `popTransform`, inside the current one.
pub fn pushTransform(self: *Scene, gpa: std.mem.Allocator, t: Transform) !void {
    try self.ensureRoots(gpa);
    const combined = self.transforms.items[self.currentTransform()].mul(t);
    try self.transforms.append(gpa, combined);
    try self.transform_stack.append(gpa, @intCast(self.transforms.items.len - 1));
}

pub fn popTransform(self: *Scene) void {
    _ = self.transform_stack.pop();
}

/// Clips everything added until the matching `popClip` to a rounded rectangle, as
/// `overflow: hidden`, intersected with the current clip.
pub fn pushClip(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds, radii: p.Corners) !void {
    try self.ensureRoots(gpa);
    const t = self.transforms.items[self.currentTransform()];
    const parent = self.currentClip();
    var rect = t.mapBounds(bounds).intersect(self.clip_rects.items[parent]);
    const inv = t.invert() orelse blk: {
        rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
        break :blk Transform.identity;
    };
    try self.clips.append(gpa, .{
        .inverse = .{ inv.a, inv.b, inv.c, inv.d },
        .inverse_t = .{ inv.tx, inv.ty },
        .parent = parent,
        .px = t.scaleFactor(),
        .bounds = bounds,
        .radii = radii.fit(bounds.w, bounds.h),
    });
    try self.clip_rects.append(gpa, rect);
    try self.clip_stack.append(gpa, @intCast(self.clips.items.len - 1));
}

pub fn popClip(self: *Scene) void {
    _ = self.clip_stack.pop();
}

/// The draw order for a primitive covering `local`, or null when it is clipped away.
fn place(self: *Scene, gpa: std.mem.Allocator, local: p.Bounds) !?u32 {
    const t = self.transforms.items[self.currentTransform()];
    const pad = 1 / @max(t.scaleFactor(), 1e-3);
    const visible = t.mapBounds(local.outset(pad)).intersect(self.clip_rects.items[self.currentClip()]);
    if (visible.isEmpty()) return null;
    return try self.grid.insert(gpa, visible);
}

pub const ColorStop = struct {
    color: Color,
    /// Fraction of the gradient line or ray.
    offset: f32,
};

/// A CSS gradient image painted over a box's background color. Like a CSS background image it
/// is laid out in the padding box and repeats under the border.
pub const Gradient = struct {
    paint: p.Paint,
    /// Linear: start and end points. Radial: center and radii. Relative to the padding box.
    geometry: [4]f32,
    stops: []const ColorStop,
    repeating: bool = false,

    /// `linear-gradient(<deg>, ...)` in a w × h padding box.
    pub fn linear(degrees: f32, w: f32, h: f32, stops: []const ColorStop) Gradient {
        const a = std.math.degreesToRadians(degrees);
        const dx = @sin(a);
        const dy = -@cos(a);
        const half = (@abs(w * dx) + @abs(h * dy)) / 2;
        const cx = w / 2;
        const cy = h / 2;
        return .{ .paint = .linear, .geometry = .{ cx - dx * half, cy - dy * half, cx + dx * half, cy + dy * half }, .stops = stops };
    }

    /// `radial-gradient(circle, ...)` in a w × h padding box: centered, to the farthest corner.
    pub fn circle(w: f32, h: f32, stops: []const ColorStop) Gradient {
        const r = @sqrt(w * w + h * h) / 2;
        return .{ .paint = .radial, .geometry = .{ w / 2, h / 2, r, r }, .stops = stops };
    }
};

pub const QuadOptions = struct {
    background: Color = .transparent,
    gradient: ?Gradient = null,
    border_color: Color = .transparent,
    border_widths: p.Edges = .{},
    corner_radii: p.Corners = .{},
    opacity: f32 = 1,
};

pub fn addQuad(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds, opts: QuadOptions) !void {
    try self.ensureRoots(gpa);
    const order = try self.place(gpa, bounds) orelse return;
    var quad: p.Quad = .{
        .bounds = bounds,
        .background = .from(opts.background),
        .border_color = .from(opts.border_color),
        .border_widths = opts.border_widths,
        .corner_radii = opts.corner_radii.fit(bounds.w, bounds.h),
        .transform = self.currentTransform(),
        .clip = self.currentClip(),
        .opacity = opts.opacity,
        .order = order,
    };
    if (opts.gradient) |g| if (g.stops.len > 0) {
        quad.paint = @backingInt(g.paint) | if (g.repeating) p.repeating_flag else 0;
        quad.paint_geometry = g.geometry;
        quad.first_stop = @intCast(self.stops.items.len);
        quad.stop_count = @intCast(g.stops.len);
        try self.stops.ensureUnusedCapacity(gpa, g.stops.len);
        for (g.stops) |s| self.stops.appendAssumeCapacity(.{ .color = .from(s.color), .offset = s.offset });
    };
    try self.quads.append(gpa, quad);
}

/// The box a `box-shadow` belongs to.
pub const Box = struct {
    bounds: p.Bounds,
    radii: p.Corners = .{},
    border: p.Edges = .{},
};

/// One CSS `box-shadow` layer.
pub const ShadowOptions = struct {
    color: Color,
    offset_x: f32 = 0,
    offset_y: f32 = 0,
    blur: f32 = 0,
    spread: f32 = 0,
    inset: bool = false,
};

pub fn addShadow(self: *Scene, gpa: std.mem.Allocator, box: Box, opts: ShadowOptions) !void {
    try self.ensureRoots(gpa);
    const radii = box.radii.fit(box.bounds.w, box.bounds.h);
    const s = opts.spread;
    var shadow: p.Shadow = undefined;
    var covered: p.Bounds = undefined;
    if (opts.inset) {
        const padding = box.bounds.inset(box.border);
        const padding_radii = radii.inner(box.border);
        shadow = .{
            .bounds = padding.offset(opts.offset_x, opts.offset_y).inset(.all(s)),
            .corner_radii = padding_radii.spread(-s),
            .box = padding,
            .box_radii = padding_radii,
            .color = .from(opts.color),
            .blur = opts.blur,
            .inset = 1,
        };
        covered = padding;
    } else {
        const shape = box.bounds.offset(opts.offset_x, opts.offset_y).outset(s);
        shadow = .{
            .bounds = .{ .x = shape.x, .y = shape.y, .w = @max(shape.w, 0), .h = @max(shape.h, 0) },
            .corner_radii = radii.spread(s),
            .box = box.bounds,
            .box_radii = radii,
            .color = .from(opts.color),
            .blur = opts.blur,
            .inset = 0,
        };
        covered = shadow.bounds.outset(1.5 * opts.blur);
    }
    shadow.transform = self.currentTransform();
    shadow.clip = self.currentClip();
    shadow.order = try self.place(gpa, covered) orelse return;
    try self.shadows.append(gpa, shadow);
}

/// Sorts primitives by draw order and groups them into batches. Call once after the last add.
pub fn finish(self: *Scene, gpa: std.mem.Allocator) !void {
    std.mem.sortUnstable(p.Quad, self.quads.items, {}, byOrder(p.Quad));
    std.mem.sortUnstable(p.Shadow, self.shadows.items, {}, byOrder(p.Shadow));
    self.batches.clearRetainingCapacity();
    var next: [2]u32 = .{ 0, 0 };
    const lens = [2]usize{ self.shadows.items.len, self.quads.items.len };
    while (next[0] < lens[0] or next[1] < lens[1]) {
        const k: usize = if (next[1] >= lens[1]) 0 else if (next[0] >= lens[0]) 1 else if (self.orderAt(.shadow, next[0]) <= self.orderAt(.quad, next[1])) 0 else 1;
        const other = 1 - k;
        const limit = if (next[other] < lens[other]) self.orderAt(@fromBackingInt(@intCast(other)), next[other]) else std.math.maxInt(u32);
        const start = next[k];
        while (next[k] < lens[k] and self.orderAt(@fromBackingInt(@intCast(k)), next[k]) <= limit) next[k] += 1;
        try self.batches.append(gpa, .{ .kind = @fromBackingInt(@intCast(k)), .start = start, .count = next[k] - start });
    }
}

fn orderAt(self: *const Scene, kind: Kind, i: usize) u32 {
    return switch (kind) {
        .shadow => self.shadows.items[i].order,
        .quad => self.quads.items[i].order,
    };
}

fn byOrder(comptime T: type) fn (void, T, T) bool {
    return struct {
        fn less(_: void, a: T, b: T) bool {
            return a.order < b.order;
        }
    }.less;
}

test "non-overlapping primitives share a batch" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{};
    defer scene.deinit(gpa);
    for (0..3) |i| {
        const b: p.Bounds = .{ .x = @floatFromInt(i * 300), .y = 0, .w = 200, .h = 100 };
        try scene.addShadow(gpa, .{ .bounds = b }, .{ .color = .black, .blur = 10 });
        try scene.addQuad(gpa, b, .{ .background = .white });
    }
    try scene.finish(gpa);
    try std.testing.expectEqualSlices(Batch, &.{
        .{ .kind = .shadow, .start = 0, .count = 3 },
        .{ .kind = .quad, .start = 0, .count = 3 },
    }, scene.batches.items);
}

test "overlap keeps paint order" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{};
    defer scene.deinit(gpa);
    const b: p.Bounds = .{ .x = 0, .y = 0, .w = 10, .h = 10 };
    try scene.addQuad(gpa, b, .{});
    try scene.addShadow(gpa, .{ .bounds = b }, .{ .color = .black, .inset = true });
    try scene.addQuad(gpa, b, .{});
    try scene.finish(gpa);
    try std.testing.expectEqualSlices(Batch, &.{
        .{ .kind = .quad, .start = 0, .count = 1 },
        .{ .kind = .shadow, .start = 0, .count = 1 },
        .{ .kind = .quad, .start = 1, .count = 1 },
    }, scene.batches.items);
}

test "clipped-away primitives are dropped" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{};
    defer scene.deinit(gpa);
    try scene.pushClip(gpa, .{ .x = 0, .y = 0, .w = 100, .h = 100 }, .all(8));
    try scene.pushTransform(gpa, .translate(500, 0));
    try scene.addQuad(gpa, .{ .x = 0, .y = 0, .w = 50, .h = 50 }, .{});
    scene.popTransform();
    try scene.addQuad(gpa, .{ .x = 0, .y = 0, .w = 50, .h = 50 }, .{});
    scene.popClip();
    try std.testing.expectEqual(@as(usize, 1), scene.quads.items.len);
    try std.testing.expectEqual(@as(u32, 1), scene.quads.items[0].clip);
}

test "spread grows bounds and rounded corners only" {
    var scene: Scene = .{};
    defer scene.deinit(std.testing.allocator);
    const box: Box = .{ .bounds = .{ .x = 0, .y = 0, .w = 100, .h = 50 }, .radii = .{ .top_left = 10 } };
    try scene.addShadow(std.testing.allocator, box, .{ .color = .black, .offset_y = 4, .spread = 2 });
    const sh = scene.shadows.items[0];
    try std.testing.expectEqual(@as(f32, 2), sh.bounds.y);
    try std.testing.expectEqual(@as(f32, 104), sh.bounds.w);
    try std.testing.expectEqual(@as(f32, 12), sh.corner_radii.top_left);
    try std.testing.expectEqual(@as(f32, 0), sh.corner_radii.top_right);
}

test "linear gradient line spans the box at its angle" {
    const g = Gradient.linear(180, 100, 40, &.{});
    try std.testing.expectApproxEqAbs(@as(f32, 0), g.geometry[1], 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 40), g.geometry[3], 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 50), g.geometry[0], 1e-4);
}
