//! What of a window looks different from its last frame, so that only that is drawn again.

const std = @import("std");
const p = @import("primitives.zig");
const Scene = @import("Scene.zig");
const Transform = @import("Transform.zig").Transform;

const Changes = @This();

/// In device pixels, inside the window. More than a quarter of it is `everything`:
/// so much drawn apart and put in its place costs as much as all of it.
rects: [max]Rect = undefined,
len: usize = 0,
/// Of the window.
size: [2]u32 = .{ 0, 0 },
everywhere: bool = false,

/// Each is drawn by itself.
pub const max = 4;

pub const everything: Changes = .{ .everywhere = true };

pub const Rect = struct {
    x0: u32,
    y0: u32,
    x1: u32,
    y1: u32,

    pub fn overlaps(a: Rect, b: Rect) bool {
        return a.x0 < b.x1 and b.x0 < a.x1 and a.y0 < b.y1 and b.y0 < a.y1;
    }

    fn unite(a: Rect, b: Rect) Rect {
        return .{ .x0 = @min(a.x0, b.x0), .y0 = @min(a.y0, b.y0), .x1 = @max(a.x1, b.x1), .y1 = @max(a.y1, b.y1) };
    }

    fn area(r: Rect) u64 {
        return @as(u64, r.x1 - r.x0) * (r.y1 - r.y0);
    }
};

/// Their edges are on multiples of this, so the textures they are drawn in are of few sizes.
const grid = 32;
/// Pixels drawn for nothing that cost less than a rectangle more.
const slack = 64 * 64;
/// How many may look different: finding where more of them are costs more than it saves.
const most = 256;

pub fn none(self: *const Changes) bool {
    return self.len == 0 and !self.everywhere;
}

pub fn slice(self: *const Changes) []const Rect {
    return self.rects[0..self.len];
}

pub fn touch(self: *const Changes, r: Rect) bool {
    if (self.everywhere) return true;
    for (self.slice()) |mine| if (mine.overlaps(r)) return true;
    return false;
}

/// Between finished `scene` and what `last` drew, in a window of `size` device pixels.
pub fn between(scene: *const Scene, last: *const Scene.Drawn, size: [2]u32) Changes {
    if (scene.scale != last.scale or scene.layers.items.len != last.layers.items.len or scene.backdrops.items.len != last.backdrops.items.len) return everything;
    var finder: Finder = .{
        .scene = scene,
        .last = last,
        .found = .{ .size = size },
        .transforms = common(Transform, scene.transforms.items, last.transforms.items),
        .clips = common(p.Clip, scene.clips.items, last.clips.items),
        .stops = common(p.Stop, scene.stops.items, last.stops.items),
    };
    finder.find() catch return everything;
    // What fills a surface may have changed though nothing of it shows here, or what is in a layer.
    if (finder.found.len == 0 and (scene.surfaces.items.len > 0 or !sameBatches(scene.batches.items, last.batches.items))) return everything;
    return finder.found;
}

fn sameBatches(a: []const Scene.Batch, b: []const Scene.Batch) bool {
    if (a.len != b.len) return false;
    for (a, b) |x, y| if (!std.meta.eql(x, y)) return false;
    return true;
}

/// Takes in what changed before, for `scene` to be drawn over an older frame.
pub fn join(self: *Changes, earlier: *const Changes, scene: *const Scene) void {
    if (self.everywhere) return;
    if (earlier.everywhere or !std.meta.eql(earlier.size, self.size)) {
        self.* = everything;
        return;
    }
    self.takeAll(earlier.slice(), scene) catch {
        self.* = everything;
    };
}

fn takeAll(self: *Changes, rects: []const Rect, scene: *const Scene) TooMuch!void {
    for (rects) |r| try self.take(r);
    try self.settle(scene);
}

fn take(self: *Changes, rect: Rect) TooMuch!void {
    var r = rect;
    // One with another when that costs little, or with the cheapest when there are enough.
    while (true) {
        var pick: ?usize = null;
        var least: u64 = std.math.maxInt(u64);
        for (self.slice(), 0..) |mine, i| {
            const grown = mine.unite(r).area() -| (mine.area() + r.area());
            if (grown < least) {
                least = grown;
                pick = i;
            }
        }
        const i = pick orelse break;
        if (least > slack and self.len < max) break;
        const joined = self.rects[i].unite(r);
        const inside = std.meta.eql(joined, self.rects[i]);
        self.rects[i] = joined;
        if (inside) return;
        r = joined;
        self.len -= 1;
        self.rects[i] = self.rects[self.len];
    }
    self.rects[self.len] = r;
    self.len += 1;
    try self.check();
}

fn check(self: *const Changes) TooMuch!void {
    var total: u64 = 0;
    for (self.slice()) |r| total += r.area();
    if (total * 4 > @as(u64, self.size[0]) * self.size[1]) return error.TooMuch;
}

/// Puts edges on the grid, and takes in all of a blur what is under a part of changed.
fn settle(self: *Changes, scene: *const Scene) TooMuch!void {
    const k = scene.scale;
    for (self.rects[0..self.len]) |*r| while (true) {
        const before = r.*;
        for (scene.backdrops.items) |b| {
            const region: Rect = .{
                .x0 = within(@floor(b.region.x * k), self.size[0]),
                .y0 = within(@floor(b.region.y * k), self.size[1]),
                .x1 = within(@ceil((b.region.x + b.region.w) * k), self.size[0]),
                .y1 = within(@ceil((b.region.y + b.region.h) * k), self.size[1]),
            };
            if (region.overlaps(r.*)) r.* = r.unite(region);
        }
        r.x0 -= r.x0 % grid;
        r.y0 -= r.y0 % grid;
        r.x1 = @min(std.mem.alignForward(u32, r.x1, grid), self.size[0]);
        r.y1 = @min(std.mem.alignForward(u32, r.y1, grid), self.size[1]);
        if (std.meta.eql(before, r.*)) break;
    };
    try self.check();
}

const TooMuch = error{TooMuch};

const Finder = struct {
    scene: *const Scene,
    last: *const Scene.Drawn,
    found: Changes,
    /// How many from the first are as they were: what uses later ones may look different.
    transforms: usize,
    clips: usize,
    stops: usize,
    /// How many looked different.
    shown: usize = 0,

    fn find(self: *Finder) TooMuch!void {
        for (self.scene.layers.items, self.last.layers.items) |a, b| if (!std.meta.eql(a, b)) {
            try self.add(a.bounds);
            try self.add(b.bounds);
        };
        for (self.scene.backdrops.items, self.last.backdrops.items) |a, b| if (!std.meta.eql(a, b)) {
            try self.add(a.region);
            try self.add(b.region);
        };
        try self.compare(p.Quad, self.scene.quads.items, self.last.quads.items);
        try self.compare(p.Shadow, self.scene.shadows.items, self.last.shadows.items);
        try self.compare(p.MonoSprite, self.scene.mono_sprites.items, self.last.mono_sprites.items);
        try self.compare(p.PolySprite, self.scene.poly_sprites.items, self.last.poly_sprites.items);
        try self.found.settle(self.scene);
    }

    fn compare(self: *Finder, comptime T: type, now: []const T, before: []const T) TooMuch!void {
        const steady = self.transforms == self.scene.transforms.items.len and self.clips == self.scene.clips.items.len and
            self.stops == self.scene.stops.items.len and self.scene.surfaces.items.len == 0;
        if (now.len == before.len) {
            var i: usize = 0;
            while (i < now.len) : (i += 1) {
                if (steady) i += common(T, now[i..], before[i..]);
                if (i == now.len) return;
                if (!steady and self.same(T, &now[i], &before[i])) continue;
                try self.show(T, &now[i], &before[i]);
            }
            return;
        }
        // Some came or went: all between the ends that stayed.
        const least = @min(now.len, before.len);
        var start: usize = 0;
        if (steady) start = common(T, now, before) else while (start < least and self.same(T, &now[start], &before[start])) start += 1;
        var end: usize = 0;
        while (end < least - start and self.same(T, &now[now.len - 1 - end], &before[before.len - 1 - end])) end += 1;
        for (now[start .. now.len - end]) |*item| try self.show(T, item, null);
        for (before[start .. before.len - end]) |*item| try self.show(T, null, item);
    }

    fn same(self: *const Finder, comptime T: type, a: *const T, b: *const T) bool {
        if (a.transform >= self.transforms or a.clip >= self.clips) return false;
        if (T == p.Quad and a.stop_count > 0 and a.first_stop + a.stop_count > self.stops) return false;
        if (T == p.PolySprite and isSurface(a.texture)) return false;
        return std.mem.eql(u8, std.mem.asBytes(a), std.mem.asBytes(b));
    }

    fn show(self: *Finder, comptime T: type, now: ?*const T, before: ?*const T) TooMuch!void {
        self.shown += 1;
        if (self.shown > most) return error.TooMuch;
        if (now) |item| try self.add(shownBy(T, item, self.scene.transforms.items, self.scene.clip_rects.items, self.scene.scale) orelse return error.TooMuch);
        if (before) |item| try self.add(shownBy(T, item, self.last.transforms.items, self.last.clip_rects.items, self.scene.scale) orelse return error.TooMuch);
    }

    /// Takes in `b`, in logical pixels.
    fn add(self: *Finder, b: p.Bounds) TooMuch!void {
        if (try pixels(b, self.scene.scale, self.found.size)) |r| try self.found.take(r);
    }
};

/// The pixels of a window of `size` that `b`, in logical ones, reaches.
fn pixels(b: p.Bounds, scale: f32, size: [2]u32) TooMuch!?Rect {
    // Edges are smoothed over the pixel next to them.
    const x0 = @floor(b.x * scale) - 1;
    const y0 = @floor(b.y * scale) - 1;
    const x1 = @ceil((b.x + b.w) * scale) + 1;
    const y1 = @ceil((b.y + b.h) * scale) + 1;
    if (std.math.isNan(x0 + y0 + x1 + y1)) return error.TooMuch;
    if (b.isEmpty()) return null;
    const r: Rect = .{ .x0 = within(x0, size[0]), .y0 = within(y0, size[1]), .x1 = within(x1, size[0]), .y1 = within(y1, size[1]) };
    return if (r.x0 >= r.x1 or r.y0 >= r.y1) null else r;
}

/// What of `batch` is left to draw in `area`: from the first to the last of it that shows there.
pub fn trim(scene: *const Scene, batch: Scene.Batch, area: Rect) Scene.Batch {
    return switch (batch.kind) {
        .quad => trimmed(p.Quad, scene, scene.quads.items, batch, area),
        .shadow => trimmed(p.Shadow, scene, scene.shadows.items, batch, area),
        .mono_sprite => trimmed(p.MonoSprite, scene, scene.mono_sprites.items, batch, area),
        .poly_sprite => trimmed(p.PolySprite, scene, scene.poly_sprites.items, batch, area),
    };
}

fn trimmed(comptime T: type, scene: *const Scene, all: []const T, batch: Scene.Batch, area: Rect) Scene.Batch {
    const k = scene.scale;
    const w: f32 = @floatFromInt(area.x1 - area.x0);
    const h: f32 = @floatFromInt(area.y1 - area.y0);
    var place: Place = .{
        .transforms = scene.transforms.items,
        // With the pixels edges and shadows are smoothed over.
        .area = (p.Bounds{ .x = @as(f32, @floatFromInt(area.x0)) / k, .y = @as(f32, @floatFromInt(area.y0)) / k, .w = w / k, .h = h / k }).outset(2 / k),
    };
    var left = batch;
    while (left.count > 0 and !place.shows(T, &all[left.start])) {
        left.start += 1;
        left.count -= 1;
    }
    while (left.count > 0 and !place.shows(T, &all[left.start + left.count - 1])) left.count -= 1;
    return left;
}

/// An area in the space of the transform last asked for, as most primitives have that of the one
/// before.
const Place = struct {
    transforms: []const Transform,
    area: p.Bounds,
    transform: u32 = std.math.maxInt(u32),
    /// Null where the transform flattens everything.
    local: ?p.Bounds = null,

    /// Whether `item` may show in it.
    fn shows(self: *Place, comptime T: type, item: *const T) bool {
        if (T == p.PolySprite and item.texture == Scene.texture_ids.frozen) return true;
        if (item.transform != self.transform) {
            self.transform = item.transform;
            self.local = if (self.transforms[item.transform].invert()) |back| back.mapBounds(self.area) else null;
        }
        const local = self.local orelse return true;
        if (T != p.Shadow) return item.bounds.overlaps(local);
        return if (item.inset != 0) item.box.overlaps(local) else item.bounds.outset(item.reach).overlaps(local);
    }
};

/// How many are the same from the first.
fn common(comptime T: type, a: []const T, b: []const T) usize {
    const n = @min(a.len, b.len);
    var i: usize = 0;
    // Many at a time while they are the same, as most are.
    while (n - i >= 16 and std.mem.eql(u8, std.mem.sliceAsBytes(a[i..][0..16]), std.mem.sliceAsBytes(b[i..][0..16]))) i += 16;
    while (i < n and std.mem.eql(u8, std.mem.asBytes(&a[i]), std.mem.asBytes(&b[i]))) i += 1;
    return i;
}

fn isSurface(texture: u32) bool {
    const ids = Scene.texture_ids;
    return texture & (ids.layer | ids.backdrop) == 0 and texture & ids.surface != 0;
}

/// Where `item` shows, in logical pixels; null for one that may change by itself.
fn shownBy(comptime T: type, item: *const T, transforms: []const Transform, clip_rects: []const p.Bounds, scale: f32) ?p.Bounds {
    if (T == p.PolySprite and item.texture == Scene.texture_ids.frozen) return null;
    const t = transforms[item.transform];
    const local = if (T != p.Shadow) item.bounds else if (item.inset != 0) item.box else item.bounds.outset(item.reach + 1 / @max(scale * t.scaleFactor(), 1e-6));
    return t.mapBounds(local).intersect(clip_rects[item.clip]);
}

fn within(v: f32, limit: u32) u32 {
    return @intFromFloat(std.math.clamp(v, 0, @as(f32, @floatFromInt(limit))));
}

const testing = std.testing;

const Try = struct {
    scene: Scene = .{},
    last: Scene.Drawn = .{},

    const gpa = testing.allocator;

    fn deinit(self: *Try) void {
        self.scene.deinit(gpa);
        self.last.deinit(gpa);
    }

    /// Ends the scene and tells what changed in 1000 × 1000 pixels, then starts the next.
    fn changes(self: *Try) !Changes {
        try self.scene.finish(gpa);
        const c: Changes = .between(&self.scene, &self.last, .{ 1000, 1000 });
        self.scene.next(&self.last);
        return c;
    }

    fn quad(self: *Try, x: f32, y: f32, side: f32) !void {
        try self.scene.addQuad(gpa, .{ .x = x, .y = y, .w = side, .h = side }, .{ .background = .rgba8(200, 0, 0, 0.5) });
    }
};

fn expectRects(want: []const [4]u32, got: Changes) !void {
    try testing.expect(!got.everywhere);
    try testing.expectEqual(want.len, got.len);
    for (want, got.slice()) |w, g| try testing.expectEqual(w, [4]u32{ g.x0, g.y0, g.x1, g.y1 });
}

test "what moved is drawn again where it was and where it is, on the grid" {
    var t: Try = .{};
    defer t.deinit();
    try t.quad(0, 0, 900);
    try t.quad(70, 70, 10);
    try testing.expect((try t.changes()).everywhere);
    try t.quad(0, 0, 900);
    try t.quad(70, 70, 10);
    try testing.expect((try t.changes()).none());
    try t.quad(0, 0, 900);
    try t.quad(90, 70, 10);
    try expectRects(&.{.{ 64, 64, 128, 96 }}, try t.changes());
    // Far from each other they stay apart; one more only came.
    try t.quad(0, 0, 900);
    try t.quad(800, 800, 10);
    try expectRects(&.{ .{ 768, 768, 832, 832 }, .{ 64, 64, 128, 96 } }, try t.changes());
    // Much is all.
    try t.quad(0, 0, 899);
    try t.quad(800, 800, 10);
    try testing.expect((try t.changes()).everywhere);
}

test "one that comes or goes among others changes only its place" {
    var t: Try = .{};
    defer t.deinit();
    for (0..3) |round| {
        for (0..9) |i| if (i != 4 or round != 1) try t.quad(@floatFromInt(i * 100 + 10), 10, 10);
        const c = try t.changes();
        if (round > 0) try expectRects(&.{.{ 384, 0, 448, 32 }}, c);
    }
}

test "what a changed clip, transform or gradient is used by changes" {
    var t: Try = .{};
    defer t.deinit();
    for (0..4) |round| {
        try t.quad(500, 500, 10);
        try t.scene.pushClip(Try.gpa, .{ .x = 0, .y = 0, .w = if (round == 1) 20 else 30, .h = 30 }, .{});
        try t.quad(0, 0, 100);
        t.scene.popClip();
        try t.scene.pushTransform(Try.gpa, .translate(if (round > 1) 100 else 200, 200));
        try t.quad(0, 0, 10);
        t.scene.popTransform();
        const c = try t.changes();
        switch (round) {
            0 => try testing.expect(c.everywhere),
            1 => try testing.expect(!c.everywhere and c.touch(.{ .x0 = 0, .y0 = 0, .x1 = 1, .y1 = 1 }) and !c.touch(.{ .x0 = 500, .y0 = 500, .x1 = 501, .y1 = 501 })),
            2 => try testing.expect(c.touch(.{ .x0 = 100, .y0 = 200, .x1 = 101, .y1 = 201 }) and c.touch(.{ .x0 = 205, .y0 = 205, .x1 = 206, .y1 = 206 })),
            else => try testing.expect(c.none()),
        }
    }
}

test "over an older frame, what changed since is drawn too" {
    const small: Changes = .{ .rects = .{ .{ .x0 = 0, .y0 = 0, .x1 = 32, .y1 = 32 }, undefined, undefined, undefined }, .len = 1, .size = .{ 1000, 1000 } };
    const far: Changes = .{ .rects = .{ .{ .x0 = 320, .y0 = 320, .x1 = 352, .y1 = 352 }, undefined, undefined, undefined }, .len = 1, .size = .{ 1000, 1000 } };
    var scene: Scene = .{};
    defer scene.deinit(testing.allocator);
    var c = small;
    c.join(&far, &scene);
    c.join(&small, &scene);
    c.join(&.{ .size = small.size }, &scene);
    try expectRects(&.{ .{ 0, 0, 32, 32 }, .{ 320, 320, 352, 352 } }, c);
    // A blur over the older part is drawn whole.
    try scene.addBackdropBlur(testing.allocator, .{ .x = 330, .y = 330, .w = 100, .h = 40 }, .{}, 6);
    c = small;
    c.join(&far, &scene);
    try expectRects(&.{ .{ 0, 0, 32, 32 }, .{ 320, 320, 448, 384 } }, c);
    c.join(&.{ .size = .{ 1000, 999 } }, &scene);
    try testing.expect(c.everywhere);
    c = small;
    c.join(&everything, &scene);
    try testing.expect(c.everywhere);
}

test "a batch is drawn from the first to the last in the area" {
    var t: Try = .{};
    defer t.deinit();
    for (0..9) |i| try t.quad(@floatFromInt(i * 100 + 10), 10, 10);
    try t.scene.finish(Try.gpa);
    try testing.expectEqual(@as(usize, 1), t.scene.batches.items.len);
    const batch = t.scene.batches.items[0];
    const some = trim(&t.scene, batch, .{ .x0 = 200, .y0 = 0, .x1 = 512, .y1 = 32 });
    try testing.expectEqual([2]u32{ 2, 4 }, [2]u32{ some.start, some.count });
    try testing.expectEqual(@as(u32, 0), trim(&t.scene, batch, .{ .x0 = 200, .y0 = 40, .x1 = 512, .y1 = 64 }).count);
    try testing.expectEqual(batch, trim(&t.scene, batch, .{ .x0 = 0, .y0 = 0, .x1 = 1000, .y1 = 1000 }));
}

test "all of a blur changes with a part of what is under it" {
    var t: Try = .{};
    defer t.deinit();
    for (0..2) |round| {
        try t.quad(110, 110, @floatFromInt(10 + round));
        try t.scene.addBackdropBlur(Try.gpa, .{ .x = 100, .y = 100, .w = 300, .h = 100 }, .{}, 6);
        const c = try t.changes();
        if (round > 0) try expectRects(&.{.{ 96, 96, 416, 224 }}, c);
    }
}
