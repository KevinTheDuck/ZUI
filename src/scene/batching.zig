//! Sorts what a frame draws into batches, and finds what opaque covers hide.

const std = @import("std");
const p = @import("primitives.zig");
const Scene = @import("Scene.zig");

const Kind = Scene.Kind;
const layer_shift = Scene.layer_shift;

const kinds = std.enums.values(Kind);

fn Item(comptime kind: Kind) type {
    return switch (kind) {
        .shadow => p.Shadow,
        .quad => p.Quad,
        .mono_sprite => p.MonoSprite,
        .poly_sprite => p.PolySprite,
    };
}

fn items(self: *const Scene, comptime kind: Kind) []Item(kind) {
    return switch (kind) {
        .shadow => self.shadows.items,
        .quad => self.quads.items,
        .mono_sprite => self.mono_sprites.items,
        .poly_sprite => self.poly_sprites.items,
    };
}

/// Sorts primitives by draw order and groups them into batches. Call once after the last add.
pub fn finish(self: *Scene, gpa: std.mem.Allocator) error{OutOfMemory}!void {
    inline for (kinds) |kind| try sortItems(self, gpa, kind);
    try sortCovers(self, gpa);
    try partCovers(self, gpa);
    self.batches.clearRetainingCapacity();
    var next: [kinds.len]usize = @splat(0);
    while (true) {
        var pick: ?usize = null;
        var lowest: u32 = std.math.maxInt(u32);
        var limit: u32 = std.math.maxInt(u32);
        inline for (kinds, 0..) |kind, k| {
            const list = items(self, kind);
            if (next[k] < list.len) {
                const order = list[next[k]].order;
                if (order < lowest) {
                    limit = lowest;
                    lowest = order;
                    pick = k;
                } else if (order < limit) limit = order;
            }
        }
        const k = pick orelse break;
        inline for (kinds, 0..) |kind, i| if (i == k) {
            const list = items(self, kind);
            const start = next[k];
            const texture = textureOf(list[start]);
            const layer = list[start].order >> layer_shift;
            while (next[k] < list.len and list[next[k]].order <= limit and textureOf(list[next[k]]) == texture and list[next[k]].order >> layer_shift == layer) next[k] += 1;
            try self.batches.append(gpa, .{ .kind = kind, .start = @intCast(start), .count = @intCast(next[k] - start), .texture = texture, .layer = layer });
        };
    }
}

/// Sorts primitives of one kind by draw order, then texture. Orders are small whole numbers, so
/// they are counted and each primitive is moved once, not compared and swapped.
pub fn sortItems(self: *Scene, gpa: std.mem.Allocator, comptime kind: Kind) error{OutOfMemory}!void {
    const T = Item(kind);
    const list = items(self, kind);
    var sorted = true;
    var highest: u32 = 0;
    for (list, 0..) |*item, i| {
        highest = @max(highest, item.order);
        if (i > 0 and less(T)({}, item.*, list[i - 1])) sorted = false;
    }
    if (sorted) return;
    // Layers make orders large, and a few primitives are not worth counting for.
    if (list.len < 32 or highest >= 4 * list.len) return std.mem.sortUnstable(T, list, {}, less(T));
    const starts = try countSort(self, gpa, T, list, highest, false);
    if (!@hasField(T, "texture")) return;
    // Counted as far as the end of their order now.
    var start: usize = 0;
    for (starts[0 .. starts.len - 1]) |end| {
        const same = list[start..end];
        start = end;
        for (same[@min(1, same.len)..], 0..) |*item, i| if (item.texture < same[i].texture) {
            std.mem.sortUnstable(T, same, {}, less(T));
            break;
        };
    }
}

/// Moves each of `list` once, to the place counted for its order, the highest first when
/// `falling`. Gives where each order ends.
fn countSort(self: *Scene, gpa: std.mem.Allocator, comptime T: type, list: []T, highest: u32, comptime falling: bool) error{OutOfMemory}![]u32 {
    self.sort_starts.clearRetainingCapacity();
    try self.sort_starts.appendNTimes(gpa, 0, highest + 2);
    const starts = self.sort_starts.items;
    for (list) |*item| starts[(if (falling) highest - item.order else item.order) + 1] += 1;
    for (starts[1..], starts[0 .. starts.len - 1]) |*at, before| at.* += before;
    try self.sort_space.resize(gpa, list.len * @sizeOf(T));
    const space: []align(sort_align) T = @ptrCast(self.sort_space.items);
    for (list) |*item| {
        const at = &starts[if (falling) highest - item.order else item.order];
        space[at.*] = item.*;
        at.* += 1;
    }
    @memcpy(list, space);
    return starts;
}

/// Front to back. Those of one order do not lie on each other.
fn sortCovers(self: *Scene, gpa: std.mem.Allocator) error{OutOfMemory}!void {
    const list = self.covers.items;
    var highest: u32 = 0;
    for (list) |*cover| highest = @max(highest, cover.order);
    if (list.len < 32 or highest >= 4 * list.len) return std.mem.sortUnstable(p.Cover, list, {}, inFront);
    _ = try countSort(self, gpa, p.Cover, list, highest, true);
}

pub const sort_align = 16;

/// The lowest order in `layer` of what its covers leave to be drawn. Covers up to it hide
/// nothing but each other.
pub fn lowestDrawn(self: *const Scene, layer: u32) u32 {
    var lowest: u32 = std.math.maxInt(u32);
    for (self.batches.items) |batch| {
        if (batch.layer != layer) continue;
        inline for (kinds) |kind| if (batch.kind == kind) {
            const list = items(self, kind)[batch.start..][0..batch.count];
            if (list[0].order >= lowest) return lowest;
            for (list) |*item| {
                if (kind == .quad and allHole(item)) continue;
                lowest = @min(lowest, item.order);
                break;
            }
        };
    }
    return lowest;
}

fn allHole(quad: *const p.Quad) bool {
    const slack = 1e-3;
    const b = quad.bounds;
    return quad.hole[0] <= b.x + slack and quad.hole[1] <= b.y + slack and quad.hole[2] >= b.x + b.w - slack and quad.hole[3] >= b.y + b.h - slack;
}

/// The GPU skips what is hidden, but not for free: where large boxes lie on each other, as a
/// list's rows on its panel on the window, it is most of what is drawn.
fn partCovers(self: *Scene, gpa: std.mem.Allocator) error{OutOfMemory}!void {
    self.cover_parts.clearRetainingCapacity();
    const covers = self.covers.items;
    for (covers, 0..) |cover, i| {
        var parts: Parts = .{};
        parts.rects[0] = cover.rect;
        // What is under a backdrop still shows through it.
        const whole = self.backdrops.items.len > 0 or areaOf(cover.rect) < large_cover or for (covers[0..i]) |front| {
            if (front.order >> layer_shift != cover.order >> layer_shift) continue;
            if (areaOf(front.rect) >= min_cut and !parts.cut(front.rect)) break true;
        } else false;
        if (whole) {
            try self.cover_parts.append(gpa, cover);
            continue;
        }
        for (parts.rects[0..parts.len]) |rect| {
            var part = cover;
            part.rect = rect;
            try self.cover_parts.append(gpa, part);
        }
    }
}

/// Covers looked at for what shows of them, and those worth cutting out of one, in device pixels.
const large_cover = 1 << 18;

const min_cut = 1 << 14;

/// What is left of a rectangle, itself in rectangles.
const Parts = struct {
    rects: [64][4]f32 = undefined,
    len: usize = 1,

    /// Takes `hole` away; false when that leaves too many parts.
    fn cut(self: *Parts, hole: [4]f32) bool {
        var i = self.len;
        while (i > 0) {
            i -= 1;
            const r = self.rects[i];
            const x0 = @max(r[0], hole[0]);
            const y0 = @max(r[1], hole[1]);
            const x1 = @min(r[2], hole[2]);
            const y1 = @min(r[3], hole[3]);
            if (x0 >= x1 or y0 >= y1) continue;
            self.len -= 1;
            self.rects[i] = self.rects[self.len];
            // Above and below it as wide as it was, then left and right of it.
            for ([_][4]f32{ .{ r[0], r[1], r[2], y0 }, .{ r[0], y1, r[2], r[3] }, .{ r[0], y0, x0, y1 }, .{ x1, y0, r[2], y1 } }) |rest| {
                if (rest[0] >= rest[2] or rest[1] >= rest[3]) continue;
                if (self.len == self.rects.len) return false;
                self.rects[self.len] = rest;
                self.len += 1;
            }
        }
        return true;
    }
};

pub fn areaOf(r: [4]f32) f32 {
    return (r[2] - r[0]) * (r[3] - r[1]);
}

fn inFront(_: void, a: p.Cover, b: p.Cover) bool {
    return a.order > b.order;
}

fn textureOf(item: anytype) u32 {
    return if (@hasField(@TypeOf(item), "texture")) item.texture else 0;
}

// Sprites of one order sort by texture so they batch per atlas page.
fn less(comptime T: type) fn (void, T, T) bool {
    return struct {
        fn f(_: void, a: T, b: T) bool {
            if (a.order != b.order) return a.order < b.order;
            return textureOf(a) < textureOf(b);
        }
    }.f;
}

const Color = @import("core").Color;
const Atlas = @import("Atlas.zig");
const Batch = Scene.Batch;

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

test "boxes side by side on whole pixels share a batch, and those sharing a pixel do not" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{ .scale = 1.25 };
    defer scene.deinit(gpa);
    for (0..30) |i| try scene.addQuad(gpa, .{ .x = 0, .y = 0.8 + @as(f32, @floatFromInt(i)) * 28, .w = 500, .h = 28 }, .{ .background = .white });
    for (scene.quads.items) |q| try std.testing.expectEqual(@as(u32, 1), q.order);
    try scene.addQuad(gpa, .{ .x = 600, .y = 0, .w = 100, .h = 10.1 }, .{ .background = .white });
    try scene.addQuad(gpa, .{ .x = 600, .y = 10.1, .w = 100, .h = 10 }, .{ .background = .white });
    try std.testing.expectEqual(@as(u32, 1), scene.quads.items[30].order);
    try std.testing.expectEqual(@as(u32, 2), scene.quads.items[31].order);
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

test "of a large cover only what shows is drawn" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{};
    defer scene.deinit(gpa);
    try scene.addQuad(gpa, .{ .x = 0, .y = 0, .w = 1000, .h = 800 }, .{ .background = .white });
    try scene.addQuad(gpa, .{ .x = 100, .y = 100, .w = 800, .h = 600 }, .{ .background = .black });
    // Of the same size as the one before it, and too small to cut out.
    try scene.addQuad(gpa, .{ .x = 100, .y = 100, .w = 800, .h = 600 }, .{ .background = .white });
    try scene.addQuad(gpa, .{ .x = 200, .y = 200, .w = 50, .h = 50 }, .{ .background = .black });
    try scene.finish(gpa);
    const parts = scene.cover_parts.items;
    try std.testing.expectEqual(@as(usize, 6), parts.len);
    var area: f32 = 0;
    for (parts[2..]) |part| {
        try std.testing.expectEqual(scene.covers.items[3].order, part.order);
        area += areaOf(part.rect);
    }
    try std.testing.expectEqual(@as(f32, 1000 * 800 - 800 * 600), area);
}

test "a plain border is covers of its own" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{};
    defer scene.deinit(gpa);
    const b: p.Bounds = .{ .x = 10, .y = 10, .w = 100, .h = 50 };
    try scene.addQuad(gpa, b, .{ .background = .white, .border_widths = .{ .bottom = 2, .left = 1 }, .border_color = Color.black.withAlpha(0.5) });
    try std.testing.expectEqual(@as(usize, 3), scene.covers.items.len);
    try std.testing.expectEqual([4]f32{ 11, 10, 110, 58 }, scene.covers.items[0].rect);
    try std.testing.expectEqual([4]f32{ 10, 58, 110, 60 }, scene.covers.items[1].rect);
    try std.testing.expectEqual([4]f32{ 10, 10, 11, 58 }, scene.covers.items[2].rect);
    try std.testing.expectEqual(p.Rgba{ .r = 0.5, .g = 0.5, .b = 0.5, .a = 1 }, scene.covers.items[1].color);
    try std.testing.expectEqual([4]f32{ 10, 10, 110, 60 }, scene.quads.items[0].hole);
    // Dashed or off the pixels it is the quad's to draw.
    try scene.addQuad(gpa, b, .{ .background = .white, .border_widths = .all(1), .border_styles = @splat(.dashed) });
    try scene.addQuad(gpa, b, .{ .background = .white, .border_widths = .all(1.5) });
    try std.testing.expectEqual(@as(usize, 5), scene.covers.items.len);
    // Round, its sides up to the corners: too short on the left and right.
    try scene.addQuad(gpa, b, .{ .background = .white, .border_widths = .all(1), .corner_radii = .all(14) });
    const round = scene.covers.items[5..];
    try std.testing.expectEqual(@as(usize, 5), round.len);
    try std.testing.expectEqual([4]f32{ 24, 10, 96, 11 }, round[1].rect);
    try std.testing.expectEqual([4]f32{ 24, 11, 96, round[0].rect[1] }, round[2].rect);
}

test "many primitives sort by order, then texture" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{};
    defer scene.deinit(gpa);
    var prng: std.Random.DefaultPrng = .init(9);
    const r = prng.random();
    var sum: u64 = 0;
    for (0..500) |i| {
        var sprite = std.mem.zeroes(p.MonoSprite);
        sprite.order = 1 + r.uintLessThan(u32, 40);
        sprite.texture = r.uintLessThan(u32, 3);
        sprite.bounds.x = @floatFromInt(i);
        sum += i;
        try scene.mono_sprites.append(gpa, sprite);
    }
    try scene.sortItems(gpa, .mono_sprite);
    const list = scene.mono_sprites.items;
    for (list[1..], list[0 .. list.len - 1]) |b, a| try std.testing.expect(a.order < b.order or (a.order == b.order and a.texture <= b.texture));
    for (list) |item| sum -= @intFromFloat(item.bounds.x);
    try std.testing.expectEqual(@as(u64, 0), sum);
}

test "covers with nothing drawn under them are told apart" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{};
    defer scene.deinit(gpa);
    scene.view = .{ .x = 0, .y = 0, .w = 400, .h = 400 };
    try scene.addQuad(gpa, scene.view, .{ .background = .white });
    for (0..4) |i| try scene.addQuad(gpa, .{ .x = 0, .y = @floatFromInt(i * 100), .w = 400, .h = 100 }, .{ .background = .black });
    try scene.finish(gpa);
    // The window and its rows are covers and nothing else.
    try std.testing.expectEqual(@as(u32, std.math.maxInt(u32)), scene.lowestDrawn(0));
    // One see-through, and a box over it.
    try scene.addQuad(gpa, .{ .x = 10, .y = 10, .w = 80, .h = 80 }, .{ .background = .{ .r = 1, .g = 0, .b = 0, .a = 0.5 } });
    try scene.addQuad(gpa, .{ .x = 20, .y = 20, .w = 60, .h = 60 }, .{ .background = .white });
    try scene.finish(gpa);
    try std.testing.expectEqual(@as(u32, 3), scene.lowestDrawn(0));
    try std.testing.expectEqual(@as(u32, 4), scene.covers.items[0].order);
    try std.testing.expectEqual(@as(u32, std.math.maxInt(u32)), scene.lowestDrawn(1));
}

test "many covers are front to back too" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{};
    defer scene.deinit(gpa);
    // Three piles, each over the last.
    for (0..90) |i| try scene.addQuad(gpa, .{ .x = @floatFromInt(i % 3 * 200 + i), .y = 0, .w = 100, .h = 100 }, .{ .background = .white });
    try scene.finish(gpa);
    const covers = scene.covers.items;
    try std.testing.expect(covers.len >= 32);
    for (covers[1..], covers[0 .. covers.len - 1]) |after, before| try std.testing.expect(after.order <= before.order);
}

test "covers are the whole pixels opaque quads fill, front to back" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{ .scale = 2 };
    defer scene.deinit(gpa);
    try scene.addQuad(gpa, .{ .x = 0.25, .y = 0, .w = 100, .h = 100 }, .{ .background = .white });
    try scene.pushClip(gpa, .{ .x = 0, .y = 0, .w = 60, .h = 60 }, .{});
    try scene.addQuad(gpa, .{ .x = 10, .y = 10, .w = 80, .h = 80 }, .{ .background = .white, .border_widths = .all(1), .border_styles = @splat(.dashed) });
    // Nothing these leave is whole: translucent, turned, or too small to matter.
    try scene.addQuad(gpa, .{ .x = 10, .y = 10, .w = 80, .h = 80 }, .{ .background = Color.white.withAlpha(0.9) });
    try scene.addQuad(gpa, .{ .x = 10, .y = 10, .w = 8, .h = 8 }, .{ .background = .white });
    try scene.pushTransform(gpa, .rotate(0.3));
    try scene.addQuad(gpa, .{ .x = 10, .y = 10, .w = 40, .h = 40 }, .{ .background = .white });
    scene.popTransform();
    scene.popClip();
    try scene.finish(gpa);
    try std.testing.expectEqual(@as(usize, 2), scene.covers.items.len);
    try std.testing.expectEqual([4]f32{ 22, 22, 120, 120 }, scene.covers.items[0].rect);
    try std.testing.expectEqual([4]f32{ 1, 0, 200, 200 }, scene.covers.items[1].rect);
}

test "sprites batch per texture" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{};
    defer scene.deinit(gpa);
    const page = [2]Atlas.Tile{
        .{ .kind = .mono, .texture = 0, .uv = .{ 0, 0, 0.1, 0.1 }, .size = .{ 10, 10 }, .origin = .{ 0, 0 } },
        .{ .kind = .mono, .texture = 1, .uv = .{ 0, 0, 0.1, 0.1 }, .size = .{ 10, 10 }, .origin = .{ 0, 0 } },
    };
    for (0..4) |i| try scene.addMonoSprite(gpa, .{ .x = @floatFromInt(i * 20), .y = 0, .w = 10, .h = 10 }, page[i % 2], .white);
    try scene.finish(gpa);
    try std.testing.expectEqualSlices(Batch, &.{
        .{ .kind = .mono_sprite, .start = 0, .count = 2, .texture = 0 },
        .{ .kind = .mono_sprite, .start = 2, .count = 2, .texture = 1 },
    }, scene.batches.items);
}

test "lists that go together stay one length when memory runs out" {
    const gpa = std.testing.allocator;
    for (0..24) |fail| {
        var failing: std.testing.FailingAllocator = .init(gpa, .{ .fail_index = fail });
        const a = failing.allocator();
        var scene: Scene = .{};
        defer scene.deinit(a);
        for (0..3) |_| {
            scene.pushTransform(a, .translate(1, 1)) catch {};
            scene.pushClip(a, .{ .x = 0, .y = 0, .w = 9, .h = 9 }, .{}) catch {};
            scene.pushClipPolygon(a, &.{ .{ 0, 0 }, .{ 9, 0 }, .{ 9, 9 } }) catch {};
            scene.pushLayer(a, .{ .x = 0, .y = 0, .w = 9, .h = 9 }, 0.5) catch {};
        }
        try std.testing.expectEqual(scene.transforms.items.len, scene.transform_moving.items.len);
        try std.testing.expectEqual(scene.clips.items.len, scene.clip_rects.items.len);
    }
}
