//! Icons and SVG images, one or tiled, drawn from masks of their paths.

const std = @import("std");
const Color = @import("core").Color;
const p = @import("primitives.zig");
const Transform = @import("Transform.zig").Transform;
const Atlas = @import("Atlas.zig");
const Path = @import("Path.zig");
const stroke = @import("stroke.zig");
const svg = @import("svg.zig");
const Scene = @import("Scene.zig");

const MaskError = @import("path_sprites.zig").MaskError;
const MaskOp = Scene.MaskOp;
const PathStyle = @import("path_sprites.zig").PathStyle;
const rasterizeMask = @import("path_sprites.zig").rasterizeMask;
const rasterizeMaskIn = @import("path_sprites.zig").rasterizeMaskIn;

/// An icon consisting of SVG paths in a square of `view` × `view` units. It is drawn in a single
/// color, with round caps and joins. Parts marked as `cut` erase the parts before them.
pub const Icon = struct {
    view: f32 = 24,
    parts: []const Part,

    pub const Part = struct {
        /// SVG path data.
        d: []const u8,
        fill: bool = false,
        /// The stroke width in icon units. 0 disables the stroke.
        stroke: f32 = 0,
        cut: bool = false,
    };
};

/// Dashes for an icon's strokes, in its view units, as SVG's `stroke-dasharray` and
/// `stroke-dashoffset`.
pub const Dash = struct {
    array: []const f32 = &.{},
    offset: f32 = 0,
};

/// Draws `icon` scaled to `bounds`.
pub fn addIcon(self: *Scene, gpa: std.mem.Allocator, atlas: Atlas, icon: *const Icon, bounds: p.Bounds, color: Color) MaskError!void {
    return addIconDashed(self, gpa, atlas, icon, bounds, color, .{});
}

/// Draws `icon` scaled to `bounds`, its strokes dashed.
pub fn addIconDashed(self: *Scene, gpa: std.mem.Allocator, atlas: Atlas, icon: *const Icon, bounds: p.Bounds, color: Color, dash_in: Dash) MaskError!void {
    try self.ensureRoots(gpa);
    if (self.opacity <= 0 or bounds.w <= 0 or bounds.h <= 0) return;
    const local = Transform.translate(bounds.x, bounds.y).mul(.scale(bounds.w / icon.view, bounds.h / icon.view));
    const t = Transform.scale(self.scale, self.scale).mul(self.transforms.items[self.currentTransform()]).mul(local);
    const ix = @floor(t.tx);
    const iy = @floor(t.ty);
    var m = t;
    m.tx = @round((t.tx - ix) * 16) / 16;
    m.ty = @round((t.ty - iy) * 16) / 16;
    // Offsets a 64th of a view unit apart draw alike, so a moving offset reuses masks.
    const dash: Dash = .{ .array = dash_in.array, .offset = @round(dash_in.offset * 64) / 64 };
    const key: Atlas.Key = .{ .kind = .mono, .id = iconMaskKey(icon, m, dash) };
    const tile = atlas.get(key) orelse blk: {
        var arena_state: std.heap.ArenaAllocator = .init(gpa);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        var ops: std.ArrayList(MaskOp) = .empty;
        for (icon.parts) |part| {
            const path = try arena.create(Path);
            path.* = .{};
            svg.parse(arena, part.d, path) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                error.InvalidPath => continue,
            };
            if (part.fill) try ops.append(arena, .{ .path = path, .style = .{ .fill = .nonzero }, .cut = part.cut });
            if (part.stroke > 0) try ops.append(arena, .{ .path = path, .style = .{ .stroke = .{ .width = part.stroke, .cap = .round, .join = .round, .dash = dash.array, .dash_offset = dash.offset } }, .cut = part.cut });
        }
        break :blk try rasterizeMask(gpa, atlas, key, ops.items, m) orelse return;
    };
    const s = self.scale;
    const sprite_bounds: p.Bounds = .{
        .x = (ix + @as(f32, @floatFromInt(tile.origin[0]))) / s,
        .y = (iy + @as(f32, @floatFromInt(tile.origin[1]))) / s,
        .w = @as(f32, @floatFromInt(tile.size[0])) / s,
        .h = @as(f32, @floatFromInt(tile.size[1])) / s,
    };
    try self.addMaskAt(gpa, sprite_bounds, tile, color);
}

/// The most tiles a repeating image draws; finer than that it is a texture no one can see.
const max_tiles = 1 << 20;

/// The tiles, first and past the last, of those `size` long from `origin` that cover `area`
/// and come within a stroke of `near`; null when none does, or they are too many to count.
fn tilesAcross(origin: f32, size: f32, area: f32, area_len: f32, near: f32, near_len: f32) ?[2]i64 {
    const from = @floor((@max(area, near - 2) - origin) / size);
    const to = @ceil((@min(area + area_len, near + near_len + 2) - origin) / size);
    if (!(from < to and to - from <= max_tiles and @abs(from) < 1 << 40)) return null;
    return .{ @intFromFloat(from), @intFromFloat(to) };
}

/// A parsed SVG image; see `svg.parseDocument`.
pub const Svg = svg.Document;

/// Draws `doc` fitted into `bounds`.
pub fn addSvg(self: *Scene, gpa: std.mem.Allocator, atlas: Atlas, doc: *const Svg, bounds: p.Bounds) MaskError!void {
    try addSvgTiles(self, gpa, atlas, doc, bounds, bounds);
}

/// Draws `doc` fitted into `tile`, repeated across and down by the tile's size to cover
/// `area`, as a repeating background image. Shapes painted one after another in the same
/// color draw as one mask.
pub fn addSvgTiles(self: *Scene, gpa: std.mem.Allocator, atlas: Atlas, doc: *const Svg, tile: p.Bounds, area: p.Bounds) MaskError!void {
    try self.ensureRoots(gpa);
    if (self.opacity <= 0 or tile.w <= 0 or tile.h <= 0 or area.w <= 0 or area.h <= 0) return;
    if (doc.view[2] <= 0 or doc.view[3] <= 0) return;
    const clip = self.currentClip();
    const layer = self.currentLayer();
    const cur_t = self.transforms.items[self.currentTransform()];
    const moving = self.transform_moving.items[self.currentTransform()];
    const vis_area = cur_t.mapBounds(area).intersect(self.clip_rects.items[clip]).intersect(self.layers.items[layer].bounds);
    if (vis_area.isEmpty()) return;

    // Fitted and centered in the tile, as preserveAspectRatio's default.
    const k = @min(tile.w / doc.view[2], tile.h / doc.view[3]);
    const fit = Transform.translate((tile.w - doc.view[2] * k) / 2, (tile.h - doc.view[3] * k) / 2)
        .mul(.scale(k, k)).mul(.translate(-doc.view[0], -doc.view[1]));
    // The tiles that show, by column and row, with room for strokes: an area may reach far
    // past the window.
    const near = (cur_t.invert() orelse return).mapBounds(vis_area);
    const cols = tilesAcross(tile.x, tile.w, area.x, area.w, near.x, near.w) orelse return;
    const rows = tilesAcross(tile.y, tile.h, area.y, area.h, near.y, near.h) orelse return;
    if ((cols[1] - cols[0]) * (rows[1] - rows[0]) > max_tiles) return;
    const s = self.scale;

    var parsed_arena: ?std.heap.ArenaAllocator = null;
    defer if (parsed_arena) |*a| a.deinit();
    var parsed_paths: ?[]?Path = null;
    var ops_scratch: std.ArrayList(MaskOp) = .empty;

    var iter: SvgGroupIter = .{ .parts = doc.parts };
    while (iter.next()) |g| {
        const order = try self.placeScreen(gpa, vis_area, clip) orelse continue;
        const sprite_color = p.Rgba.from(g.color.withAlpha(g.color.a * self.opacity));
        var last_key: ?u64 = null;
        var last_tile: ?Atlas.Tile = null;
        var row = rows[0];
        while (row < rows[1]) : (row += 1) {
            const y = tile.y + @as(f32, @floatFromInt(row)) * tile.h;
            var col = cols[0];
            while (col < cols[1]) : (col += 1) {
                const x = tile.x + @as(f32, @floatFromInt(col)) * tile.w;
                // A tile wholly out of sight, with room for strokes, needs no mask.
                const reach = cur_t.mapBounds(.{ .x = x - 2, .y = y - 2, .w = tile.w + 4, .h = tile.h + 4 });
                if (reach.intersect(vis_area).isEmpty()) continue;
                const local = Transform.translate(x, y).mul(fit);
                const t = Transform.scale(s, s).mul(cur_t).mul(local);
                const fit_tile = if (moving) movingMask(t) else tileMask(t);
                const ix = fit_tile.at[0];
                const iy = fit_tile.at[1];
                const m = fit_tile.m;
                // A tile larger than a page draws only where it shows, in pieces of a coarse
                // grid that small pans reuse: a zoomed-in diagram never outgrows the atlas.
                const window: ?[4]f32 = if (tile.w * s > big_svg or tile.h * s > big_svg) .{
                    @floor((vis_area.x * s - ix) / svg_piece) * svg_piece,
                    @floor((vis_area.y * s - iy) / svg_piece) * svg_piece,
                    @ceil(((vis_area.x + vis_area.w) * s - ix) / svg_piece) * svg_piece,
                    @ceil(((vis_area.y + vis_area.h) * s - iy) / svg_piece) * svg_piece,
                } else null;
                const key_id = if (window) |win| svgPieceKey(g.hash, m, win) else svgGroupMaskKey(g.hash, m);
                const resolved: ?Atlas.Tile = if (last_key == key_id)
                    last_tile
                else blk: {
                    const key: Atlas.Key = .{ .kind = .mono, .id = key_id };
                    const hit = atlas.get(key) orelse miss: {
                        if (parsed_arena == null) parsed_arena = .init(gpa);
                        const arena = parsed_arena.?.allocator();
                        if (parsed_paths == null) {
                            const ps = try arena.alloc(?Path, doc.parts.len);
                            @memset(ps, null);
                            parsed_paths = ps;
                        }
                        ops_scratch.clearRetainingCapacity();
                        var step = g.start;
                        while (step < g.end) : (step += 1) {
                            if (SvgGroupIter.paintOf(doc.parts, step) == null) continue;
                            const pi = step / 2;
                            const is_stroke = (step & 1) == 1;
                            const part = doc.parts[pi];
                            if (parsed_paths.?[pi] == null) {
                                var p_tmp: Path = .{};
                                if (svg.parse(arena, part.d, &p_tmp)) |_| {
                                    parsed_paths.?[pi] = p_tmp;
                                } else |err| switch (err) {
                                    error.OutOfMemory => return error.OutOfMemory,
                                    error.InvalidPath => continue,
                                }
                            }
                            const path_ptr = &parsed_paths.?[pi].?;
                            const st: PathStyle = if (is_stroke) .{ .stroke = part.style } else .{ .fill = part.rule };
                            try ops_scratch.append(arena, .{ .path = path_ptr, .style = st });
                        }
                        break :miss try rasterizeMaskIn(gpa, atlas, key, ops_scratch.items, m, window);
                    };
                    last_key = key_id;
                    last_tile = hit;
                    break :blk hit;
                };
                const tile_res = resolved orelse continue;
                // Drawn where the exact transform puts the mask, stretched by what rounding
                // the scale left out.
                const stretch = fit_tile.stretch;
                const ox: f32 = @floatFromInt(tile_res.origin[0]);
                const oy: f32 = @floatFromInt(tile_res.origin[1]);
                const sprite_bounds: p.Bounds = .{
                    .x = (ix + m.tx + (ox - m.tx) * stretch[0]) / s,
                    .y = (iy + m.ty + (oy - m.ty) * stretch[1]) / s,
                    .w = @as(f32, @floatFromInt(tile_res.size[0])) * stretch[0] / s,
                    .h = @as(f32, @floatFromInt(tile_res.size[1])) * stretch[1] / s,
                };
                if (sprite_bounds.intersect(vis_area).isEmpty()) continue;
                try self.mono_sprites.append(gpa, .{
                    .bounds = sprite_bounds,
                    .color = sprite_color,
                    .uv = tile_res.uv,
                    .transform = 0,
                    .clip = clip,
                    .order = order,
                    .texture = tile_res.texture,
                });
            }
        }
    }
}

const TileMask = struct {
    /// The transform the mask is rasterized at, its translation within a device pixel.
    m: Transform,
    /// The whole device pixel it is drawn from, and how much wider and taller than the mask.
    at: [2]f32,
    stretch: [2]f32 = .{ 1, 1 },
};

/// How a repeating tile under device transform `t` is rasterized. Unrotated, its scale rounds to
/// a 32nd and its position to a quarter pixel, so tiles that drift or scale reuse a few masks
/// instead of rasterizing new ones each frame; the sprite takes up the difference. Rotated, the
/// mask is exact, to a 16th of a pixel.
fn tileMask(t: Transform) TileMask {
    if (t.b != 0 or t.c != 0) {
        const ix = @floor(t.tx);
        const iy = @floor(t.ty);
        var m = t;
        m.tx = @round((t.tx - ix) * 16) / 16;
        m.ty = @round((t.ty - iy) * 16) / 16;
        return .{ .m = m, .at = .{ ix, iy } };
    }
    const round = struct {
        fn scale(v: f32) f32 {
            const q = @round(v * 32) / 32;
            return if (q == 0) v else q;
        }
        fn phase(v: f32) [2]f32 {
            const q = @round((v - @floor(v)) * 4) / 4;
            return if (q == 1) .{ @floor(v) + 1, 0 } else .{ @floor(v), q };
        }
    };
    const a = round.scale(t.a);
    const d = round.scale(t.d);
    const px = round.phase(t.tx);
    const py = round.phase(t.ty);
    return .{
        .m = .{ .a = a, .d = d, .tx = px[1], .ty = py[1] },
        .at = .{ px[0], py[0] },
        .stretch = .{ t.a / a, t.d / d },
    };
}

/// `tileMask` for a moving transform: the same quarter-pixel masks, placed at the exact
/// offset, so at most an eighth of a pixel is left to the GPU's sampling. A tile that stops
/// keeps its mask and moves by that eighth at most, its sharpness the same.
fn movingMask(t: Transform) TileMask {
    if (t.b != 0 or t.c != 0) return tileMask(t);
    var m = tileMask(t);
    m.at = .{ t.tx - m.m.tx, t.ty - m.m.ty };
    return m;
}

const SvgGroupIter = struct {
    parts: []const Svg.Part,
    step: usize = 0,

    const Group = struct { start: usize, end: usize, color: Color, hash: u64 };

    fn paintOf(parts: []const Svg.Part, step: usize) ?Color {
        const part = parts[step / 2];
        const col = (if ((step & 1) == 0) part.fill else part.stroke) orelse return null;
        return if (col.a > 0) col else null;
    }

    fn next(it: *SvgGroupIter) ?Group {
        const total = it.parts.len * 2;
        var color: ?Color = null;
        var start: usize = it.step;
        var h = std.hash.Wyhash.init(0x5760_0001);
        while (it.step < total) : (it.step += 1) {
            const c = paintOf(it.parts, it.step) orelse continue;
            if (color) |prev| {
                if (!prev.eql8(c)) return .{ .start = start, .end = it.step, .color = prev, .hash = h.final() };
            } else {
                start = it.step;
                color = c;
            }
            const part = it.parts[it.step / 2];
            h.update(std.mem.asBytes(&@as(u64, part.d.len)));
            h.update(part.d);
            if ((it.step & 1) == 0) {
                h.update(&.{ 0, @backingInt(part.rule) });
            } else {
                h.update(&.{ 1, @backingInt(part.style.cap), @backingInt(part.style.join) });
                h.update(std.mem.asBytes(&[_]f32{ part.style.width, part.style.miter_limit, part.style.dash_offset }));
                h.update(std.mem.sliceAsBytes(part.style.dash));
            }
        }
        return if (color) |c| .{ .start = start, .end = it.step, .color = c, .hash = h.final() } else null;
    }
};

fn hashMatrix(h: *std.hash.Wyhash, m: Transform) void {
    h.update(std.mem.asBytes(&[_]f32{
        if (m.a == 0) 0 else m.a,
        if (m.b == 0) 0 else m.b,
        if (m.c == 0) 0 else m.c,
        if (m.d == 0) 0 else m.d,
        if (m.tx == 0) 0 else m.tx,
        if (m.ty == 0) 0 else m.ty,
    }));
}

fn iconMaskKey(icon: *const Icon, m: Transform, dash: Dash) u64 {
    var h = std.hash.Wyhash.init(0x1c04_0001);
    hashMatrix(&h, m);
    if (dash.array.len > 0) {
        h.update(std.mem.sliceAsBytes(dash.array));
        h.update(std.mem.asBytes(&dash.offset));
    }
    h.update(std.mem.asBytes(&icon.view));
    for (icon.parts) |part| {
        h.update(std.mem.asBytes(&@as(u64, part.d.len)));
        h.update(part.d);
        h.update(std.mem.asBytes(&[_]u8{ @intFromBool(part.fill), @intFromBool(part.cut) }));
        h.update(std.mem.asBytes(&part.stroke));
    }
    return h.final();
}

/// Device pixels past which an SVG tile is drawn in pieces, and their size.
const big_svg = 2048;

const svg_piece = 512;

fn svgPieceKey(group_hash: u64, m: Transform, window: [4]f32) u64 {
    var h = std.hash.Wyhash.init(0x5760_0003);
    h.update(std.mem.asBytes(&group_hash));
    hashMatrix(&h, m);
    h.update(std.mem.asBytes(&window));
    return h.final();
}

fn svgGroupMaskKey(group_hash: u64, m: Transform) u64 {
    var h = std.hash.Wyhash.init(0x5760_0002);
    h.update(std.mem.asBytes(&group_hash));
    hashMatrix(&h, m);
    return h.final();
}

test "addIcon and addSvgTiles allocate zero heap bytes on atlas hit and batch repeating tiles" {
    const gpa = std.testing.allocator;
    const MemAtlas = struct {
        map: std.AutoHashMapUnmanaged(u64, Atlas.Tile) = .empty,
        alloc: std.mem.Allocator,

        fn get(ptr: *anyopaque, k: Atlas.Key) ?Atlas.Tile {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            return self.map.get(k.id);
        }
        fn insert(ptr: *anyopaque, k: Atlas.Key, bm: Atlas.Bitmap) Atlas.Error!Atlas.Tile {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            const t: Atlas.Tile = .{
                .kind = k.kind,
                .texture = 0,
                .uv = .{ 0, 0, 1, 1 },
                .size = .{ bm.width, bm.height },
                .origin = bm.origin,
            };
            try self.map.put(self.alloc, k.id, t);
            return t;
        }
    };
    var mem_atlas: MemAtlas = .{ .alloc = gpa };
    defer mem_atlas.map.deinit(gpa);
    const atlas: Atlas = .{ .ptr = &mem_atlas, .vtable = &.{ .get = MemAtlas.get, .insert = MemAtlas.insert } };

    const ic: Icon = .{ .parts = &.{.{ .d = "M4 4h16v16H4z", .fill = true }} };
    var svg_arena: std.heap.ArenaAllocator = .init(gpa);
    defer svg_arena.deinit();
    const doc = try svg.parseDocument(svg_arena.allocator(), "<svg xmlns='http://www.w3.org/2000/svg' width='20' height='20'><rect x='2' y='2' width='6' height='6' fill='#fff'/></svg>");

    var scene: Scene = .{};
    defer scene.deinit(gpa);
    // Warm up atlas and Scene internal capacities on Frame 1.
    try scene.addIcon(gpa, atlas, &ic, .{ .x = 0, .y = 0, .w = 24, .h = 24 }, .white);
    try scene.addSvgTiles(gpa, atlas, &doc, .{ .x = 0, .y = 0, .w = 20, .h = 20 }, .{ .x = 0, .y = 0, .w = 80, .h = 40 });
    try scene.finish(gpa);
    try std.testing.expectEqual(@as(usize, 9), scene.mono_sprites.items.len);
    try std.testing.expectEqual(@as(usize, 1), scene.batches.items.len);

    // Frame 2 with failing_allocator proves zero heap allocations occur on atlas hit!
    scene.clear();
    try scene.addIcon(std.testing.failing_allocator, atlas, &ic, .{ .x = 0, .y = 0, .w = 24, .h = 24 }, .white);
    try scene.addSvgTiles(std.testing.failing_allocator, atlas, &doc, .{ .x = 0, .y = 0, .w = 20, .h = 20 }, .{ .x = 0, .y = 0, .w = 80, .h = 40 });
    try scene.finish(std.testing.failing_allocator);
    try std.testing.expectEqual(@as(usize, 9), scene.mono_sprites.items.len);
    try std.testing.expectEqual(@as(usize, 1), scene.batches.items.len);
}

test "addSvgTiles renders multi-part fill-only SVGs under transforms without double transforming or bogus strokes" {
    const gpa = std.testing.allocator;
    const MemAtlas = struct {
        map: std.AutoHashMapUnmanaged(u64, Atlas.Tile) = .empty,
        alloc: std.mem.Allocator,
        max_w: u32 = 0,

        fn get(ptr: *anyopaque, k: Atlas.Key) ?Atlas.Tile {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            return self.map.get(k.id);
        }
        fn insert(ptr: *anyopaque, k: Atlas.Key, bm: Atlas.Bitmap) Atlas.Error!Atlas.Tile {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.max_w = @max(self.max_w, bm.width);
            const t: Atlas.Tile = .{
                .kind = k.kind,
                .texture = 0,
                .uv = .{ 0, 0, 1, 1 },
                .size = .{ bm.width, bm.height },
                .origin = bm.origin,
            };
            try self.map.put(self.alloc, k.id, t);
            return t;
        }
    };
    var mem_atlas: MemAtlas = .{ .alloc = gpa };
    defer mem_atlas.map.deinit(gpa);
    const atlas: Atlas = .{ .ptr = &mem_atlas, .vtable = &.{ .get = MemAtlas.get, .insert = MemAtlas.insert } };

    var svg_arena: std.heap.ArenaAllocator = .init(gpa);
    defer svg_arena.deinit();
    const doc = try svg.parseDocument(svg_arena.allocator(), "<svg xmlns='http://www.w3.org/2000/svg' width='20' height='20'><rect x='4' y='4' width='4' height='4' fill='#fff'/><rect x='10' y='4' width='4' height='4' fill='#fff'/></svg>");

    var scene: Scene = .{};
    defer scene.deinit(gpa);
    try scene.pushTransform(gpa, .translate(100, 50));
    try scene.addSvgTiles(gpa, atlas, &doc, .{ .x = 0, .y = 0, .w = 20, .h = 20 }, .{ .x = 0, .y = 0, .w = 20, .h = 20 });
    scene.popTransform();

    try std.testing.expectEqual(@as(usize, 1), scene.mono_sprites.items.len);
    const sp = scene.mono_sprites.items[0];
    try std.testing.expectEqual(@as(f32, 104), sp.bounds.x);
    try std.testing.expectEqual(@as(f32, 54), sp.bounds.y);
    try std.testing.expectEqual(@as(u32, 10), mem_atlas.max_w);
}

test "tiles that drift or scale reuse a few masks, drawn where the exact transform puts them" {
    const gpa = std.testing.allocator;
    const MemAtlas = struct {
        map: std.AutoHashMapUnmanaged(u64, Atlas.Tile) = .empty,
        alloc: std.mem.Allocator,
        inserts: u32 = 0,

        fn get(ptr: *anyopaque, k: Atlas.Key) ?Atlas.Tile {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            return self.map.get(k.id);
        }
        fn insert(ptr: *anyopaque, k: Atlas.Key, bm: Atlas.Bitmap) Atlas.Error!Atlas.Tile {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.inserts += 1;
            const t: Atlas.Tile = .{ .kind = k.kind, .texture = 0, .uv = .{ 0, 0, 1, 1 }, .size = .{ bm.width, bm.height }, .origin = bm.origin };
            try self.map.put(self.alloc, k.id, t);
            return t;
        }
    };
    var mem_atlas: MemAtlas = .{ .alloc = gpa };
    defer mem_atlas.map.deinit(gpa);
    const atlas: Atlas = .{ .ptr = &mem_atlas, .vtable = &.{ .get = MemAtlas.get, .insert = MemAtlas.insert } };
    var svg_arena: std.heap.ArenaAllocator = .init(gpa);
    defer svg_arena.deinit();
    const doc = try svg.parseDocument(svg_arena.allocator(), "<svg xmlns='http://www.w3.org/2000/svg' width='20' height='20'><rect x='2' y='2' width='6' height='6' fill='#fff'/></svg>");

    var scene: Scene = .{};
    defer scene.deinit(gpa);
    // A drift over 60 frames, by a 60th of a pixel each.
    for (0..60) |i| {
        scene.clear();
        try scene.pushTransform(gpa, .translate(0, @as(f32, @floatFromInt(i)) / 60));
        try scene.addSvgTiles(gpa, atlas, &doc, .{ .x = 0, .y = 0, .w = 20, .h = 20 }, .{ .x = 0, .y = 0, .w = 20, .h = 20 });
        scene.popTransform();
    }
    try std.testing.expect(mem_atlas.inserts <= 5);
    // The last frame's rectangle sits at y = 2 + 59/60, within a quarter pixel's rounding.
    try std.testing.expectApproxEqAbs(@as(f32, 2 + 59.0 / 60.0), scene.mono_sprites.items[0].bounds.y, 0.13);

    // An entrance from 92% tall to full rasterizes a few scales, and draws each at its own.
    const before = mem_atlas.inserts;
    for (0..30) |i| {
        const sy = 0.92 + 0.08 * @as(f32, @floatFromInt(i)) / 29;
        scene.clear();
        try scene.pushTransform(gpa, .scale(1, sy));
        try scene.addSvgTiles(gpa, atlas, &doc, .{ .x = 0, .y = 0, .w = 20, .h = 20 }, .{ .x = 0, .y = 0, .w = 20, .h = 20 });
        scene.popTransform();
        const b = scene.mono_sprites.items[0].bounds;
        // It covers the scaled square, with no more than a pixel of edge either side.
        try std.testing.expect(b.y <= 2 * sy + 0.01 and b.y + b.h >= 8 * sy - 0.01);
        try std.testing.expect(b.h <= 6 * sy + 2.01);
    }
    try std.testing.expect(mem_atlas.inserts - before <= 8);
}

test "a moving transform reuses the still tile's quarter-pixel masks and places them at the exact offset" {
    const gpa = std.testing.allocator;
    const MemAtlas = struct {
        map: std.AutoHashMapUnmanaged(u64, Atlas.Tile) = .empty,
        alloc: std.mem.Allocator,
        inserts: u32 = 0,

        fn get(ptr: *anyopaque, k: Atlas.Key) ?Atlas.Tile {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            return self.map.get(k.id);
        }
        fn insert(ptr: *anyopaque, k: Atlas.Key, bm: Atlas.Bitmap) Atlas.Error!Atlas.Tile {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.inserts += 1;
            const t: Atlas.Tile = .{ .kind = k.kind, .texture = 0, .uv = .{ 0, 0, 1, 1 }, .size = .{ bm.width, bm.height }, .origin = bm.origin };
            try self.map.put(self.alloc, k.id, t);
            return t;
        }
    };
    var mem_atlas: MemAtlas = .{ .alloc = gpa };
    defer mem_atlas.map.deinit(gpa);
    const atlas: Atlas = .{ .ptr = &mem_atlas, .vtable = &.{ .get = MemAtlas.get, .insert = MemAtlas.insert } };
    var svg_arena: std.heap.ArenaAllocator = .init(gpa);
    defer svg_arena.deinit();
    const doc = try svg.parseDocument(svg_arena.allocator(), "<svg xmlns='http://www.w3.org/2000/svg' width='20' height='20'><rect x='2' y='2' width='6' height='6' fill='#fff'/></svg>");

    var scene: Scene = .{};
    defer scene.deinit(gpa);
    var first_y: f32 = 0;
    for (0..60) |i| {
        const dy = @as(f32, @floatFromInt(i)) / 60;
        scene.clear();
        // Moved by an enclosing box: what draws inside moves with it.
        try scene.pushTransformMoving(gpa, .translate(0, dy), true);
        try scene.pushTransform(gpa, .translate(0, 0));
        try scene.addSvgTiles(gpa, atlas, &doc, .{ .x = 0, .y = 0, .w = 20, .h = 20 }, .{ .x = 0, .y = 0, .w = 20, .h = 20 });
        scene.popTransform();
        scene.popTransform();
        const y = scene.mono_sprites.items[0].bounds.y;
        if (i == 0) first_y = y;
        // The mask holds the shape a quarter-pixel phase in; the rest is the placement's.
        const phase = @mod(@round(dy * 4) / 4, 1);
        try std.testing.expectApproxEqAbs(first_y + dy - phase, y, 0.001);
    }
    // One mask for each quarter-pixel phase it passes, as a still tile has.
    try std.testing.expectEqual(@as(u32, 4), mem_atlas.inserts);
    // Stopped at the last offset: the last mask, at most an eighth of a pixel from where it was.
    const moving_y = scene.mono_sprites.items[0].bounds.y;
    scene.clear();
    try scene.pushTransform(gpa, .translate(0, 59.0 / 60.0));
    try scene.addSvgTiles(gpa, atlas, &doc, .{ .x = 0, .y = 0, .w = 20, .h = 20 }, .{ .x = 0, .y = 0, .w = 20, .h = 20 });
    scene.popTransform();
    try std.testing.expectEqual(@as(u32, 4), mem_atlas.inserts);
    try std.testing.expect(@abs(scene.mono_sprites.items[0].bounds.y - moving_y) <= 0.125);
}

test "an SVG tile larger than a page rasterizes only where it shows" {
    const gpa = std.testing.allocator;
    const MemAtlas = struct {
        map: std.AutoHashMapUnmanaged(u64, Atlas.Tile) = .empty,
        alloc: std.mem.Allocator,
        largest: [2]u32 = .{ 0, 0 },

        fn get(ptr: *anyopaque, k: Atlas.Key) ?Atlas.Tile {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            return self.map.get(k.id);
        }
        fn insert(ptr: *anyopaque, k: Atlas.Key, bm: Atlas.Bitmap) Atlas.Error!Atlas.Tile {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.largest = .{ @max(self.largest[0], bm.width), @max(self.largest[1], bm.height) };
            const t: Atlas.Tile = .{ .kind = k.kind, .texture = 0, .uv = .{ 0, 0, 1, 1 }, .size = .{ bm.width, bm.height }, .origin = bm.origin };
            try self.map.put(self.alloc, k.id, t);
            return t;
        }
    };
    var mem_atlas: MemAtlas = .{ .alloc = gpa };
    defer mem_atlas.map.deinit(gpa);
    const atlas: Atlas = .{ .ptr = &mem_atlas, .vtable = &.{ .get = MemAtlas.get, .insert = MemAtlas.insert } };
    var svg_arena: std.heap.ArenaAllocator = .init(gpa);
    defer svg_arena.deinit();
    const doc = try svg.parseDocument(svg_arena.allocator(), "<svg width='100' height='100'><rect width='100' height='100' fill='#fff'/></svg>");

    var scene: Scene = .{};
    defer scene.deinit(gpa);
    // 6000 px square, seen through 300 px of it: too large for any page whole.
    try scene.pushClip(gpa, .{ .x = 0, .y = 0, .w = 300, .h = 300 }, .{});
    try scene.addSvg(gpa, atlas, &doc, .{ .x = -1000, .y = -1000, .w = 6000, .h = 6000 });
    scene.popClip();
    try scene.finish(gpa);
    try std.testing.expectEqual(@as(usize, 1), scene.mono_sprites.items.len);
    try std.testing.expect(mem_atlas.largest[0] <= 1024 and mem_atlas.largest[1] <= 1024);
    // It covers what shows.
    const b = scene.mono_sprites.items[0].bounds;
    try std.testing.expect(b.x <= 0 and b.y <= 0 and b.x + b.w >= 300 and b.y + b.h >= 300);
}

test "SVGs far off, tiled finely, or over an area past any window draw what shows and end" {
    const gpa = std.testing.allocator;
    const Any = struct {
        inserts: u32 = 0,
        fn get(_: *anyopaque, _: Atlas.Key) ?Atlas.Tile {
            return null;
        }
        fn insert(ptr: *anyopaque, k: Atlas.Key, bm: Atlas.Bitmap) Atlas.Error!Atlas.Tile {
            const self: *@This() = @ptrCast(@alignCast(ptr));
            self.inserts += 1;
            return .{ .kind = k.kind, .texture = 0, .uv = .{ 0, 0, 1, 1 }, .size = .{ bm.width, bm.height }, .origin = bm.origin };
        }
    };
    var any: Any = .{};
    const atlas: Atlas = .{ .ptr = &any, .vtable = &.{ .get = Any.get, .insert = Any.insert } };
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var scene: Scene = .{};
    defer scene.deinit(gpa);
    scene.view = .{ .x = 0, .y = 0, .w = 200, .h = 100 };
    // Its one shape starts past what a mask can note.
    const far = try svg.parseDocument(arena.allocator(), "<svg width='10' height='10'><path d='M3000000000 0h256v1z' fill='#fff'/></svg>");
    try scene.addSvg(gpa, atlas, &far, .{ .x = 0, .y = 0, .w = 10, .h = 10 });
    try std.testing.expectEqual(@as(u32, 0), any.inserts);

    const dot = try svg.parseDocument(arena.allocator(), "<svg width='10' height='10'><rect width='5' height='5' fill='#fff'/></svg>");
    // Too fine to draw.
    try scene.addSvgTiles(gpa, atlas, &dot, .{ .x = 0, .y = 0, .w = 1e-8, .h = 1e-8 }, .{ .x = 0, .y = 0, .w = 100, .h = 100 });
    try std.testing.expectEqual(@as(usize, 0), scene.mono_sprites.items.len);
    // Twenty by ten show of an endless pattern, clipped to the window.
    try scene.pushClip(gpa, scene.view, .{});
    try scene.addSvgTiles(gpa, atlas, &dot, .{ .x = 0, .y = 0, .w = 10, .h = 10 }, .{ .x = -1e8, .y = -1e8, .w = 2e8, .h = 2e8 });
    scene.popClip();
    try std.testing.expect(scene.mono_sprites.items.len >= 200 and scene.mono_sprites.items.len <= 22 * 12);
}
