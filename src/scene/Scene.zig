const std = @import("std");
const Color = @import("core").Color;
const p = @import("primitives.zig");
const Transform = @import("Transform.zig").Transform;
const BoundsGrid = @import("BoundsGrid.zig");
const Atlas = @import("Atlas.zig");
const Surface = @import("surface.zig").Surface;
const Path = @import("Path.zig");
const stroke = @import("stroke.zig");
const raster = @import("raster.zig");
const svg = @import("svg.zig");

const Scene = @This();

quads: std.ArrayList(p.Quad) = .empty,
shadows: std.ArrayList(p.Shadow) = .empty,
mono_sprites: std.ArrayList(p.MonoSprite) = .empty,
poly_sprites: std.ArrayList(p.PolySprite) = .empty,
stops: std.ArrayList(p.Stop) = .empty,
transforms: std.ArrayList(Transform) = .empty,
clips: std.ArrayList(p.Clip) = .empty,
batches: std.ArrayList(Batch) = .empty,
clip_rects: std.ArrayList(p.Bounds) = .empty,
/// Per clip: device pixels it leaves whole, itself and the ones around it.
clip_solids: std.ArrayList(p.Bounds) = .empty,
/// Front to back after `finish`, a layer's together.
covers: std.ArrayList(p.Cover) = .empty,
/// What to draw of them: the parts of the large ones that show, in the same order.
cover_parts: std.ArrayList(p.Cover) = .empty,
// Room to sort in, kept between frames.
sort_starts: std.ArrayList(u32) = .empty,
sort_space: std.ArrayListAligned(u8, .fromByteUnits(sort_align)) = .empty,
transform_stack: std.ArrayList(u32) = .empty,
/// Per transform: whether an animation moves it every frame, itself or an enclosing one.
transform_moving: std.ArrayList(bool) = .empty,
clip_stack: std.ArrayList(u32) = .empty,
layers: std.ArrayList(Layer) = .empty,
/// What shows of the scene, in its coordinates: an offscreen layer is never larger, as a
/// translucent box over a tall page would ask more of the GPU than a texture holds.
view: p.Bounds = .everything,
layer_stack: std.ArrayList(LayerFrame) = .empty,
backdrops: std.ArrayList(Backdrop) = .empty,
/// Textures the app fills, by the index in their id.
surfaces: std.ArrayList(Surface) = .empty,
grid: BoundsGrid = .{},
/// Tiles looked up for this frame: see `recall`.
recalled: []Recalled = &.{},
/// Counts frames, as `clear` starts one.
frame: u32 = 1,
/// Device pixels per logical pixel. Set before adding primitives.
scale: f32 = 1,
/// Draw layers inline and skip backdrop blur, for software GPUs.
reduced_effects: bool = false,
/// Group opacity folded into primitives when layers are drawn inline.
opacity: f32 = 1,

pub const Kind = enum { shadow, quad, mono_sprite, poly_sprite };

/// A run of primitives of one kind and texture, contiguous in that kind's array after `finish`.
pub const Batch = struct {
    kind: Kind,
    start: u32,
    count: u32,
    texture: u32 = 0,
    layer: u32 = 0,
};

/// An offscreen group, composited into its parent as one image. Layer 0 is the window.
pub const Layer = struct {
    /// Screen bounds in logical pixels, on device pixel edges.
    bounds: p.Bounds,
    opacity: f32,
    parent_clip: u32,
    clip_base: usize,
};

const LayerFrame = struct {
    layer: ?u32,
    opacity: f32,
};

/// A region of its layer to blur before the primitive using `texture_ids.backdrop | index`.
pub const Backdrop = struct {
    /// Screen bounds in logical pixels, on device pixel edges.
    region: p.Bounds,
    sigma: f32,
    layer: u32,
};

/// Texture ids above the atlas range, read by poly sprites.
pub const texture_ids = struct {
    pub const surface: u32 = 0x2000_0000;
    pub const backdrop: u32 = 0x4000_0000;
    pub const layer: u32 = 0x8000_0000;
    pub const frozen: u32 = 0xffff_ffff;
};

/// An `order` is a layer's index above this bit and the place in that layer below it.
pub const layer_shift = 24;
/// The places the depth buffer tells apart: later ones are drawn as if nothing hid them.
pub const max_depth = 65534;
/// Smaller covers cost more than they save, in device pixels.
const min_cover = 1024;
const min_side = 24;

pub fn deinit(self: *Scene, gpa: std.mem.Allocator) void {
    self.quads.deinit(gpa);
    self.shadows.deinit(gpa);
    self.mono_sprites.deinit(gpa);
    self.poly_sprites.deinit(gpa);
    self.stops.deinit(gpa);
    self.transforms.deinit(gpa);
    self.transform_moving.deinit(gpa);
    self.clips.deinit(gpa);
    self.batches.deinit(gpa);
    self.clip_rects.deinit(gpa);
    self.clip_solids.deinit(gpa);
    self.covers.deinit(gpa);
    self.cover_parts.deinit(gpa);
    self.sort_starts.deinit(gpa);
    self.sort_space.deinit(gpa);
    self.transform_stack.deinit(gpa);
    self.clip_stack.deinit(gpa);
    self.layers.deinit(gpa);
    self.layer_stack.deinit(gpa);
    self.backdrops.deinit(gpa);
    self.surfaces.deinit(gpa);
    self.grid.deinit(gpa);
    gpa.free(self.recalled);
}

pub fn clear(self: *Scene) void {
    self.quads.clearRetainingCapacity();
    self.shadows.clearRetainingCapacity();
    self.mono_sprites.clearRetainingCapacity();
    self.poly_sprites.clearRetainingCapacity();
    self.stops.clearRetainingCapacity();
    self.transforms.clearRetainingCapacity();
    self.transform_moving.clearRetainingCapacity();
    self.clips.clearRetainingCapacity();
    self.batches.clearRetainingCapacity();
    self.clip_rects.clearRetainingCapacity();
    self.clip_solids.clearRetainingCapacity();
    self.covers.clearRetainingCapacity();
    self.cover_parts.clearRetainingCapacity();
    self.transform_stack.clearRetainingCapacity();
    self.clip_stack.clearRetainingCapacity();
    self.layers.clearRetainingCapacity();
    self.layer_stack.clearRetainingCapacity();
    self.backdrops.clearRetainingCapacity();
    self.surfaces.clearRetainingCapacity();
    self.opacity = 1;
    self.grid.clear();
    self.frame +%= 1;
}

/// Room for `n` more in each of `lists`, which grow together: lists of one length stay so when
/// memory runs out.
fn reserve(gpa: std.mem.Allocator, n: usize, lists: anytype) error{OutOfMemory}!void {
    inline for (lists) |list| try list.ensureUnusedCapacity(gpa, n);
}

// Index 0 of transforms and clips is the identity and "no clip".
fn ensureRoots(self: *Scene, gpa: std.mem.Allocator) error{OutOfMemory}!void {
    if (self.transforms.items.len > 0) return;
    try reserve(gpa, 1, .{ &self.transforms, &self.transform_moving, &self.clips, &self.clip_rects, &self.clip_solids, &self.layers });
    self.transforms.appendAssumeCapacity(.identity);
    self.transform_moving.appendAssumeCapacity(false);
    self.clips.appendAssumeCapacity(std.mem.zeroes(p.Clip));
    self.clip_rects.appendAssumeCapacity(.everything);
    self.clip_solids.appendAssumeCapacity(.everything);
    self.layers.appendAssumeCapacity(.{ .bounds = .everything, .opacity = 1, .parent_clip = 0, .clip_base = 0 });
}

fn currentLayer(self: *const Scene) u32 {
    var i = self.layer_stack.items.len;
    while (i > 0) {
        i -= 1;
        if (self.layer_stack.items[i].layer) |l| return l;
    }
    return 0;
}

fn currentTransform(self: *const Scene) u32 {
    return if (self.transform_stack.items.len == 0) 0 else self.transform_stack.items[self.transform_stack.items.len - 1];
}

// A layer starts a fresh clip chain; its composite carries the clip outside it.
fn currentClip(self: *const Scene) u32 {
    const base = if (self.layers.items.len == 0) 0 else self.layers.items[self.currentLayer()].clip_base;
    return if (self.clip_stack.items.len <= base) 0 else self.clip_stack.items[self.clip_stack.items.len - 1];
}

fn snapOut(self: *const Scene, b: p.Bounds) p.Bounds {
    const s = if (self.scale > 0) self.scale else 1;
    const x0 = @floor(b.x * s) / s;
    const y0 = @floor(b.y * s) / s;
    return .{ .x = x0, .y = y0, .w = @ceil((b.x + b.w) * s) / s - x0, .h = @ceil((b.y + b.h) * s) / s - y0 };
}

/// The device pixels a rounded box under `t` fills completely: none for one that is turned.
fn solidPixels(self: *const Scene, t: Transform, box: p.Bounds, radii: p.Corners) p.Bounds {
    const none: p.Bounds = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    if (t.b != 0 or t.c != 0 or @abs(t.a) != @abs(t.d)) return none;
    const m = t.mapBounds(insideArcs(box, radii));
    if (m.isEmpty()) return none;
    const x = @ceil(m.x * self.scale - pixel_slack);
    const y = @ceil(m.y * self.scale - pixel_slack);
    return .{
        .x = x,
        .y = y,
        .w = @max(@floor((m.x + m.w) * self.scale + pixel_slack) - x, 0),
        .h = @max(@floor((m.y + m.h) * self.scale + pixel_slack) - y, 0),
    };
}

/// The largest box in a rounded one, with its corners on the arcs.
fn insideArcs(box: p.Bounds, radii: p.Corners) p.Bounds {
    const cut = 1 - std.math.sqrt1_2;
    return box.inset(.{
        .top = cut * @max(radii.top_left, radii.top_right),
        .right = cut * @max(radii.top_right, radii.bottom_right),
        .bottom = cut * @max(radii.bottom_right, radii.bottom_left),
        .left = cut * @max(radii.bottom_left, radii.top_left),
    });
}

/// How far off a device pixel's edge still counts as on it: too little to change a color.
const pixel_slack = 1.0 / 512.0;

/// The clip that what covers `local` needs: none when the current one leaves all of it whole.
fn clipFor(self: *const Scene, local: p.Bounds) u32 {
    const clip = self.currentClip();
    if (clip == 0) return 0;
    const t = self.transforms.items[self.currentTransform()];
    // A turned or stretched edge may shade the pixel after it.
    const even = t.b == 0 and t.c == 0 and @abs(t.a) == @abs(t.d);
    return self.clipAround(clip, t.mapBounds(if (even) local else local.outset(2 / @max(self.scale * t.scaleFactor(), 1e-6))));
}

fn clipAround(self: *const Scene, clip: u32, b: p.Bounds) u32 {
    if (clip == 0) return 0;
    const solid = self.clip_solids.items[clip];
    const s = self.scale;
    const inside = @floor(b.x * s + pixel_slack) >= solid.x and @floor(b.y * s + pixel_slack) >= solid.y and
        @ceil((b.x + b.w) * s - pixel_slack) <= solid.x + solid.w and @ceil((b.y + b.h) * s - pixel_slack) <= solid.y + solid.h;
    return if (inside) 0 else clip;
}

/// Draws everything added until the matching `popLayer` offscreen, then composites it with
/// `opacity`, as CSS group opacity. `bounds` must cover the content, shadows included.
pub fn pushLayer(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds, opacity: f32) error{OutOfMemory}!void {
    try self.ensureRoots(gpa);
    if (self.reduced_effects or opacity <= 0 or self.opacity <= 0 or self.layers.items.len >= 1 << (32 - layer_shift - 1)) {
        try self.layer_stack.append(gpa, .{ .layer = null, .opacity = self.opacity });
        self.opacity = if (opacity <= 0 or self.opacity <= 0) 0 else self.opacity * opacity;
        return;
    }
    const t = self.transforms.items[self.currentTransform()];
    const parent = self.layers.items[self.currentLayer()].bounds;
    const parent_clip = self.currentClip();
    const screen = t.mapBounds(bounds).intersect(self.clip_rects.items[parent_clip]).intersect(parent).intersect(self.view);
    try reserve(gpa, 1, .{ &self.layers, &self.layer_stack });
    self.layers.appendAssumeCapacity(.{
        .bounds = self.snapOut(screen),
        .opacity = opacity,
        .parent_clip = parent_clip,
        .clip_base = self.clip_stack.items.len,
    });
    self.layer_stack.appendAssumeCapacity(.{ .layer = @intCast(self.layers.items.len - 1), .opacity = self.opacity });
}

/// Folds `opacity` into primitives drawn until the matching `popLayer` without allocating
/// an offscreen render target.
pub fn pushOpacity(self: *Scene, gpa: std.mem.Allocator, opacity: f32) error{OutOfMemory}!void {
    try self.ensureRoots(gpa);
    try self.layer_stack.append(gpa, .{ .layer = null, .opacity = self.opacity });
    self.opacity = if (opacity <= 0 or self.opacity <= 0) 0 else self.opacity * opacity;
}

pub fn popLayer(self: *Scene, gpa: std.mem.Allocator) error{OutOfMemory}!void {
    const frame = self.layer_stack.pop() orelse return;
    self.opacity = frame.opacity;
    const index = frame.layer orelse return;
    const layer = self.layers.items[index];
    if (layer.bounds.isEmpty()) return;
    const order = try self.placeScreen(gpa, layer.bounds, layer.parent_clip) orelse return;
    try self.poly_sprites.append(gpa, .{
        .bounds = layer.bounds,
        .corner_radii = .{},
        .uv = .{ 0, 0, 1, 1 },
        .opacity = layer.opacity * self.opacity,
        .clip = layer.parent_clip,
        .order = order,
        .texture = texture_ids.layer | index,
    });
}

/// The frame captured by the renderer's `freezeFrame`, drawn over `bounds` (the window).
pub fn addFrozenFrame(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds) error{OutOfMemory}!void {
    try self.ensureRoots(gpa);
    if (self.opacity <= 0) return;
    const order = try self.place(gpa, bounds) orelse return;
    try self.poly_sprites.append(gpa, .{
        .bounds = bounds,
        .corner_radii = .{},
        .uv = .{ 0, 0, 1, 1 },
        .opacity = self.opacity,
        .transform = self.currentTransform(),
        .clip = self.currentClip(),
        .order = order,
        .texture = texture_ids.frozen,
    });
}

/// CSS `backdrop-filter: blur(<sigma>)` behind a rounded box. Draw the box's own background
/// after it. Only what shows in `view` is blurred.
pub fn addBackdropBlur(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds, radii: p.Corners, sigma: f32) error{OutOfMemory}!void {
    try self.ensureRoots(gpa);
    if (self.reduced_effects or self.opacity <= 0) return;
    const t = self.transforms.items[self.currentTransform()];
    const layer = self.currentLayer();
    const box = self.snapOut(t.mapBounds(bounds));
    const region = self.snapOut(box.intersect(self.layers.items[layer].bounds).intersect(self.view));
    if (region.isEmpty()) return;
    const order = try self.placeScreen(gpa, region, self.currentClip()) orelse return;
    try reserve(gpa, 1, .{ &self.backdrops, &self.poly_sprites });
    const k = t.scaleFactor();
    self.backdrops.appendAssumeCapacity(.{ .region = region, .sigma = sigma * k, .layer = layer });
    self.poly_sprites.appendAssumeCapacity(.{
        // The whole box, so its corners stay its own; the image is of the part that shows.
        .bounds = box,
        .corner_radii = radii.scaled(k).fit(box.w, box.h),
        .uv = .{ (box.x - region.x) / region.w, (box.y - region.y) / region.h, box.w / region.w, box.h / region.h },
        .clip = self.currentClip(),
        .order = order,
        .texture = texture_ids.backdrop | @as(u32, @intCast(self.backdrops.items.len - 1)),
    });
}

/// Applies `t` to everything added until the matching `popTransform`, inside the current one.
pub fn pushTransform(self: *Scene, gpa: std.mem.Allocator, t: Transform) error{OutOfMemory}!void {
    return self.pushTransformMoving(gpa, t, false);
}

/// `pushTransform` for a transform an animation may change every frame (`moving`): what draws
/// under it is rasterized once and moved by fractions of a pixel as the GPU samples it, as a
/// compositor moves a layer, rather than rasterized again at each new position.
pub fn pushTransformMoving(self: *Scene, gpa: std.mem.Allocator, t: Transform, moving: bool) error{OutOfMemory}!void {
    try self.ensureRoots(gpa);
    const parent = self.currentTransform();
    const combined = self.transforms.items[parent].mul(t);
    try reserve(gpa, 1, .{ &self.transforms, &self.transform_moving, &self.transform_stack });
    self.transforms.appendAssumeCapacity(combined);
    self.transform_moving.appendAssumeCapacity(moving or self.transform_moving.items[parent]);
    self.transform_stack.appendAssumeCapacity(@intCast(self.transforms.items.len - 1));
}

pub fn popTransform(self: *Scene) void {
    _ = self.transform_stack.pop();
}

/// Clips everything added until the matching `popClip` to a rounded rectangle, as
/// `overflow: hidden`, intersected with the current clip.
pub fn pushClip(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds, radii: p.Corners) error{OutOfMemory}!void {
    try self.ensureRoots(gpa);
    const t = self.transforms.items[self.currentTransform()];
    const parent = self.currentClip();
    var rect = t.mapBounds(bounds).intersect(self.clip_rects.items[parent]);
    const inv = t.invert() orelse blk: {
        rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
        break :blk Transform.identity;
    };
    try reserve(gpa, 1, .{ &self.clips, &self.clip_rects, &self.clip_solids, &self.clip_stack });
    const fit = radii.fit(bounds.w, bounds.h);
    self.clips.appendAssumeCapacity(.{
        .inverse = .{ inv.a, inv.b, inv.c, inv.d },
        .inverse_t = .{ inv.tx, inv.ty },
        .parent = parent,
        .px = t.scaleFactor(),
        .bounds = bounds,
        .radii = fit,
    });
    self.clip_rects.appendAssumeCapacity(rect);
    self.clip_solids.appendAssumeCapacity(self.solidPixels(t, bounds, fit).intersect(self.clip_solids.items[parent]));
    self.clip_stack.appendAssumeCapacity(@intCast(self.clips.items.len - 1));
}

/// Clips what follows to an ellipse centered at `center` with radii `r`, until `popClip`.
pub fn pushClipEllipse(self: *Scene, gpa: std.mem.Allocator, center: [2]f32, r: [2]f32) error{OutOfMemory}!void {
    try self.ensureRoots(gpa);
    const t = self.transforms.items[self.currentTransform()];
    const parent = self.currentClip();
    const rx = @max(r[0], 0);
    const ry = @max(r[1], 0);
    const box: p.Bounds = .{ .x = center[0] - rx, .y = center[1] - ry, .w = 2 * rx, .h = 2 * ry };
    var rect = t.mapBounds(box).intersect(self.clip_rects.items[parent]);
    // One with no area shows nothing, however it is turned.
    if (box.isEmpty()) rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
    // A circle of radius rx in a space stretched to make the ellipse one.
    const stretch = if (ry > 0) rx / ry else 1;
    const inv = if (t.invert()) |i|
        Transform.scale(1, stretch).mul(.translate(-center[0], -center[1])).mul(i)
    else blk: {
        rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
        break :blk Transform.identity;
    };
    try reserve(gpa, 1, .{ &self.clips, &self.clip_rects, &self.clip_solids, &self.clip_stack });
    self.clip_solids.appendAssumeCapacity(.{ .x = 0, .y = 0, .w = 0, .h = 0 });
    self.clips.appendAssumeCapacity(.{
        .inverse = .{ inv.a, inv.b, inv.c, inv.d },
        .inverse_t = .{ inv.tx, inv.ty },
        .parent = parent,
        .px = t.scaleFactor() / @sqrt(@max(stretch, 1e-3)),
        .bounds = .{ .x = -rx, .y = -rx, .w = 2 * rx, .h = 2 * rx },
        .radii = .all(rx),
    });
    self.clip_rects.appendAssumeCapacity(rect);
    self.clip_stack.appendAssumeCapacity(@intCast(self.clips.items.len - 1));
}

/// Clips what follows to the polygon through `points`, until `popClip`. Its points follow
/// its entry in `clips`, eight to an entry, which nothing else takes for a clip.
pub fn pushClipPolygon(self: *Scene, gpa: std.mem.Allocator, points: []const [2]f32) error{OutOfMemory}!void {
    try self.ensureRoots(gpa);
    const t = self.transforms.items[self.currentTransform()];
    const parent = self.currentClip();
    var lo: [2]f32 = .{ std.math.inf(f32), std.math.inf(f32) };
    var hi: [2]f32 = .{ -std.math.inf(f32), -std.math.inf(f32) };
    for (points) |q| for (0..2) |k| {
        lo[k] = @min(lo[k], q[k]);
        hi[k] = @max(hi[k], q[k]);
    };
    const box: p.Bounds = if (points.len < 3) .{ .x = 0, .y = 0, .w = 0, .h = 0 } else .{ .x = lo[0], .y = lo[1], .w = hi[0] - lo[0], .h = hi[1] - lo[1] };
    var rect = t.mapBounds(box).intersect(self.clip_rects.items[parent]);
    const inv = t.invert() orelse blk: {
        rect = .{ .x = 0, .y = 0, .w = 0, .h = 0 };
        break :blk Transform.identity;
    };
    const n = if (points.len < 3) 0 else points.len;
    const entries = 1 + (n + 7) / 8;
    try reserve(gpa, entries, .{ &self.clips, &self.clip_rects, &self.clip_solids });
    try self.clip_stack.ensureUnusedCapacity(gpa, 1);
    self.clip_solids.appendNTimesAssumeCapacity(.{ .x = 0, .y = 0, .w = 0, .h = 0 }, entries);
    // A negative first radius marks a polygon; the second is its point count, and the third
    // whether it may cross itself.
    self.clips.appendAssumeCapacity(.{
        .inverse = .{ inv.a, inv.b, inv.c, inv.d },
        .inverse_t = .{ inv.tx, inv.ty },
        .parent = parent,
        .px = t.scaleFactor(),
        .bounds = box,
        .radii = .{ .top_left = -1, .top_right = @floatFromInt(n), .bottom_right = if (crosses(points)) 1 else 0, .bottom_left = 0 },
    });
    self.clip_rects.appendAssumeCapacity(rect);
    const head: u32 = @intCast(self.clips.items.len - 1);
    var i: usize = 0;
    while (i < n) : (i += 8) {
        var data: [16]f32 = @splat(0);
        for (points[i..@min(n, i + 8)], 0..) |q, k| data[2 * k ..][0..2].* = q;
        self.clips.appendAssumeCapacity(std.mem.bytesToValue(p.Clip, std.mem.asBytes(&data)));
        self.clip_rects.appendAssumeCapacity(rect);
    }
    self.clip_stack.appendAssumeCapacity(head);
}

/// Whether a polygon's sides may cross or touch each other; one of many points is not checked.
fn crosses(pts: []const [2]f32) bool {
    if (pts.len > 32) return true;
    const turn = struct {
        fn f(a: [2]f32, b: [2]f32, c: [2]f32) f32 {
            return (b[0] - a[0]) * (c[1] - a[1]) - (b[1] - a[1]) * (c[0] - a[0]);
        }
    }.f;
    for (0..pts.len) |i| for (@min(i + 2, pts.len)..pts.len) |j| {
        if (i == 0 and j == pts.len - 1) continue;
        const a = pts[i];
        const b = pts[i + 1];
        const c = pts[j];
        const d = pts[(j + 1) % pts.len];
        if (turn(a, b, c) * turn(a, b, d) <= 0 and turn(c, d, a) * turn(c, d, b) <= 0) return true;
    };
    return false;
}

pub fn popClip(self: *Scene) void {
    _ = self.clip_stack.pop();
}

/// The draw order for a primitive covering `local`, or null when it is clipped away. The layer
/// index sits in the high bits, so sorting by order also groups by layer.
fn place(self: *Scene, gpa: std.mem.Allocator, local: p.Bounds) error{OutOfMemory}!?u32 {
    const t = self.transforms.items[self.currentTransform()];
    // Flattened to a line or a point, it shows nothing.
    if (!t.isInvertible()) return null;
    const pad = 1 / @max(t.scaleFactor(), 1e-3);
    const straight = t.b == 0 and t.c == 0 and @abs(t.a) == @abs(t.d);
    return self.placeScreen(gpa, if (straight) self.touchedPixels(t.mapBounds(local)) else t.mapBounds(local.outset(pad)), self.currentClip());
}

/// The pixels a straight box draws on, edges and all: boxes side by side on whole pixels share
/// none, so rows of a list batch together.
fn touchedPixels(self: *const Scene, b: p.Bounds) p.Bounds {
    // A little within them, so rounding makes no two touch.
    const x0 = @floor(b.x * self.scale + pixel_slack) + pixel_slack;
    const y0 = @floor(b.y * self.scale + pixel_slack) + pixel_slack;
    const x1 = @ceil((b.x + b.w) * self.scale - pixel_slack) - pixel_slack;
    const y1 = @ceil((b.y + b.h) * self.scale - pixel_slack) - pixel_slack;
    return .{ .x = x0 / self.scale, .y = y0 / self.scale, .w = (x1 - x0) / self.scale, .h = (y1 - y0) / self.scale };
}

fn placeScreen(self: *Scene, gpa: std.mem.Allocator, screen: p.Bounds, clip: u32) error{OutOfMemory}!?u32 {
    const layer = self.currentLayer();
    const visible = screen.intersect(self.clip_rects.items[clip]).intersect(self.layers.items[layer].bounds);
    if (visible.isEmpty()) return null;
    const order = try self.grid.insert(gpa, visible);
    std.debug.assert(order < 1 << layer_shift);
    return layer << layer_shift | order;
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
    /// Where the gradient's tile is in the padding box, `.{ x, y, w, h }`: it is laid out there
    /// and repeats. The padding box when null.
    tile: ?[4]f32 = null,
    border_color: Color = .transparent,
    /// Per-side border colors `[top, right, bottom, left]`; overrides `border_color` when set.
    border_colors: ?[4]Color = null,
    border_widths: p.Edges = .{},
    /// Per-side border styles `[top, right, bottom, left]`.
    border_styles: [4]p.BorderStyle = @splat(.solid),
    corner_radii: p.Corners = .{},
    opacity: f32 = 1,
};

pub fn addQuad(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds, opts: QuadOptions) error{OutOfMemory}!void {
    try self.ensureRoots(gpa);
    if (self.opacity <= 0 or opts.opacity <= 0) return;
    const order = try self.place(gpa, bounds) orelse return;
    const border_colors: [4]p.Rgba = if (opts.border_colors) |bc|
        .{ .from(bc[0]), .from(bc[1]), .from(bc[2]), .from(bc[3]) }
    else
        @splat(.from(opts.border_color));
    var quad: p.Quad = .{
        .bounds = bounds,
        .background = .from(opts.background),
        .border_colors = border_colors,
        .border_widths = opts.border_widths,
        .corner_radii = opts.corner_radii.fit(bounds.w, bounds.h),
        .transform = self.currentTransform(),
        .clip = self.clipFor(bounds),
        .opacity = opts.opacity * self.opacity,
        .order = order,
    };
    for (opts.border_styles, 0..) |st, i| quad.border_styles |= @as(u32, @backingInt(st)) << @intCast(i * 2);
    const no_tile = if (opts.tile) |t| t[2] <= 0 or t[3] <= 0 else false;
    if (opts.gradient) |g| if (g.stops.len > 0 and !no_tile) {
        quad.paint = @backingInt(g.paint) | if (g.repeating) p.repeating_flag else 0;
        quad.paint_geometry = g.geometry;
        if (opts.tile) |t| quad.tile = t;
        quad.first_stop = @intCast(self.stops.items.len);
        quad.stop_count = @intCast(g.stops.len);
        try self.stops.ensureUnusedCapacity(gpa, g.stops.len);
        for (g.stops) |s| self.stops.appendAssumeCapacity(.{ .color = .from(s.color), .offset = s.offset });
    };
    if (quad.background.a <= 0 and quad.paint == 0) quad.hole = self.emptyMiddle(&quad);
    try self.addCover(gpa, &quad);
    try self.quads.append(gpa, quad);
}

/// The part of a box with only borders that they do not reach, a device pixel in.
fn emptyMiddle(self: *const Scene, quad: *const p.Quad) [4]f32 {
    const t = self.transforms.items[quad.transform];
    const pixel = 1 / (self.scale * t.scaleFactor());
    // Turned, the pieces around it could show a seam.
    if (!std.math.isFinite(pixel) or t.b != 0 or t.c != 0) return @splat(0);
    const m = insideArcs(quad.bounds.inset(quad.border_widths), quad.corner_radii.inner(quad.border_widths)).inset(.all(pixel));
    return if (m.w > 0 and m.h > 0) .{ m.x, m.y, m.x + m.w, m.y + m.h } else @splat(0);
}

/// Keeps what `quad` hides of the quads, shadows and sprites before it, which it then does not
/// draw itself.
fn addCover(self: *Scene, gpa: std.mem.Allocator, quad: *p.Quad) error{OutOfMemory}!void {
    if (quad.background.a < 1 or quad.opacity < 1 or quad.paint != 0) return;
    if (quad.order & ((1 << layer_shift) - 1) >= max_depth) return;
    const t = self.transforms.items[quad.transform];
    const solid = self.clip_solids.items[self.currentClip()];
    const inner = self.solidPixels(t, quad.bounds.inset(quad.border_widths), quad.corner_radii.inner(quad.border_widths)).intersect(solid);
    if (inner.w * inner.h < min_cover) return;
    try self.covers.append(gpa, .{ .rect = edgesOf(inner), .color = quad.background, .order = quad.order });
    var area = inner;
    const radii = quad.corner_radii;
    const round = @max(radii.top_left, radii.top_right, radii.bottom_right, radii.bottom_left);
    if (self.plainBorder(t, quad)) |color| if (round > 0) {
        try self.coverSides(gpa, quad, t, @ceil(round * t.a * self.scale), edgesOf(inner), solid, color);
    } else {
        area = self.solidPixels(t, quad.bounds, .{}).intersect(solid);
        const o = edgesOf(area);
        const i = edgesOf(inner);
        for ([_][4]f32{ .{ o[0], o[1], o[2], i[1] }, .{ o[0], i[3], o[2], o[3] }, .{ o[0], i[1], i[0], i[3] }, .{ i[2], i[1], o[2], i[3] } }) |side| {
            if (side[0] < side[2] and side[1] < side[3]) try self.covers.append(gpa, .{ .rect = side, .color = color, .order = quad.order });
        }
    };
    const x0 = (area.x / self.scale - t.tx) / t.a;
    const y0 = (area.y / self.scale - t.ty) / t.d;
    const x1 = ((area.x + area.w) / self.scale - t.tx) / t.a;
    const y1 = ((area.y + area.h) / self.scale - t.ty) / t.d;
    quad.hole = .{ @min(x0, x1), @min(y0, y1), @max(x0, x1), @max(y0, y1) };
}

/// Covers the sides of a rounded quad around its `middle`, between its corners of `round`
/// pixels: its border, and what is left of its background. The GPU then skips them in the quad.
fn coverSides(self: *Scene, gpa: std.mem.Allocator, quad: *const p.Quad, t: Transform, round: f32, middle: [4]f32, solid: p.Bounds, border: p.Rgba) error{OutOfMemory}!void {
    const o = edgesOf(self.solidPixels(t, quad.bounds, .{}));
    const i = edgesOf(self.solidPixels(t, quad.bounds.inset(quad.border_widths), .{}));
    const x = [2]f32{ o[0] + round, o[2] - round };
    const y = [2]f32{ o[1] + round, o[3] - round };
    const sides = [_]struct { [4]f32, p.Rgba }{
        .{ .{ x[0], o[1], x[1], i[1] }, border },
        .{ .{ x[0], i[1], x[1], middle[1] }, quad.background },
        .{ .{ x[0], middle[3], x[1], i[3] }, quad.background },
        .{ .{ x[0], i[3], x[1], o[3] }, border },
        .{ .{ o[0], y[0], i[0], y[1] }, border },
        .{ .{ i[0], y[0], middle[0], y[1] }, quad.background },
        .{ .{ middle[2], y[0], i[2], y[1] }, quad.background },
        .{ .{ i[2], y[0], o[2], y[1] }, border },
    };
    for (sides) |side| {
        const rect = side[0];
        const s = edgesOf(solid);
        const shown: [4]f32 = .{ @max(rect[0], s[0]), @max(rect[1], s[1]), @min(rect[2], s[2]), @min(rect[3], s[3]) };
        if (shown[0] >= shown[2] or shown[1] >= shown[3] or @max(shown[2] - shown[0], shown[3] - shown[1]) < min_side) continue;
        try self.covers.append(gpa, .{ .rect = shown, .color = side[1], .order = quad.order });
    }
}

fn edgesOf(b: p.Bounds) [4]f32 {
    return .{ b.x, b.y, b.x + b.w, b.y + b.h };
}

/// The color of the border of an opaque quad, its background's without one, when its sides are
/// nothing but strips of whole pixels in one solid color.
fn plainBorder(self: *const Scene, t: Transform, quad: *const p.Quad) ?p.Rgba {
    if (t.a <= 0 or t.d <= 0) return null;
    const w = quad.border_widths;
    var color: ?p.Rgba = null;
    for ([4]f32{ w.top, w.right, w.bottom, w.left }, quad.border_colors, 0..) |width, side, i| {
        if (width <= 0) continue;
        if (quad.border_styles >> @intCast(i * 2) & 3 != 0) return null;
        if (color) |c| if (!std.meta.eql(c, side)) return null;
        color = side;
    }
    const c = color orelse quad.background;
    for ([_]p.Bounds{ quad.bounds, quad.bounds.inset(w) }) |b| for (edgesOf(t.mapBounds(b))) |edge| {
        const at = edge * self.scale;
        if (@abs(at - @round(at)) > pixel_slack) return null;
    };
    const under = quad.background;
    return .{ .r = c.r * c.a + under.r * (1 - c.a), .g = c.g * c.a + under.g * (1 - c.a), .b = c.b * c.a + under.b * (1 - c.a), .a = 1 };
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

pub fn addShadow(self: *Scene, gpa: std.mem.Allocator, box: Box, opts: ShadowOptions) error{OutOfMemory}!void {
    try self.ensureRoots(gpa);
    const alpha = opts.color.a * self.opacity;
    if (alpha <= 0) return;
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
            .reach = shadowReach(alpha) * opts.blur / 2,
        };
        covered = shadow.bounds.outset(shadow.reach);
    }
    shadow.color.a = alpha;
    shadow.transform = self.currentTransform();
    // Drawn to the pixel after its blur ends.
    shadow.clip = self.clipFor(covered.outset(1 / @max(self.scale * self.transforms.items[shadow.transform].scaleFactor(), 1e-6)));
    shadow.order = try self.place(gpa, covered) orelse return;
    try self.shadows.append(gpa, shadow);
}

/// How many standard deviations past its box a blurred shadow of `alpha` shows. From there on it
/// is under half a step of an 8-bit color, which rounds to the color it is drawn over.
fn shadowReach(alpha: f32) f32 {
    for (gaussian_tail, 0..) |tail, i| if (alpha * tail < 1.0 / 510.0) return @as(f32, @floatFromInt(i)) / tail_steps;
    return @as(f32, gaussian_tail.len) / tail_steps;
}

const tail_steps = 16;

/// What a Gaussian has past each sixteenth of a standard deviation, up to three.
const gaussian_tail = blk: {
    @setEvalBranchQuota(10_000);
    var tail: [3 * tail_steps]f32 = undefined;
    // Summed from eight deviations inward, in steps of 1/64 by their middles.
    var sum: f64 = 0;
    var i: usize = 8 * 64;
    while (i > 0) {
        i -= 1;
        const x = (@as(f64, @floatFromInt(i)) + 0.5) / 64.0;
        sum += @exp(-x * x / 2) / 64.0 / @sqrt(2 * std.math.pi);
        if (i % 4 == 0 and i / 4 < tail.len) tail[i / 4] = @floatCast(sum);
    }
    break :blk tail;
};

/// Atlas coverage in `tile` tinted with `color`, as a glyph or a mask icon.
pub fn addMonoSprite(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds, tile: Atlas.Tile, color: Color) error{OutOfMemory}!void {
    std.debug.assert(tile.kind == .mono);
    try self.ensureRoots(gpa);
    if (self.opacity <= 0) return;
    try self.mono_sprites.append(gpa, .{
        .bounds = bounds,
        .color = .from(color.withAlpha(color.a * self.opacity)),
        .uv = tile.uv,
        .transform = self.currentTransform(),
        .clip = self.clipFor(bounds),
        .order = try self.place(gpa, bounds) orelse return,
        .texture = tile.texture,
    });
}

/// What a path is painted with. A gradient's geometry is in the path's coordinates.
pub const Ink = union(enum) {
    color: Color,
    gradient: Gradient,
};

pub const PathFill = struct {
    ink: Ink,
    rule: Path.FillRule = .nonzero,
};

pub const PathStroke = struct {
    ink: Ink,
    style: stroke.Style = .{},
};

/// `Upload` when the GPU does not take a mask; one the atlas has no room for is left out.
pub const MaskError = error{ OutOfMemory, Upload };

/// Fills `path`, in local coordinates.
pub fn fillPath(self: *Scene, gpa: std.mem.Allocator, atlas: Atlas, path: *const Path, opts: PathFill) MaskError!void {
    try self.addPath(gpa, atlas, path, .{ .fill = opts.rule }, opts.ink);
}

/// Strokes `path`, in local coordinates; the width scales with the transform.
pub fn strokePath(self: *Scene, gpa: std.mem.Allocator, atlas: Atlas, path: *const Path, opts: PathStroke) MaskError!void {
    try self.addPath(gpa, atlas, path, .{ .stroke = opts.style }, opts.ink);
}

const PathStyle = union(enum) {
    fill: Path.FillRule,
    stroke: stroke.Style,
};

/// Device pixels a path is drawn in pieces of when it is larger, so that it always fits the
/// atlas and only what shows is made.
const path_piece = 256;

// Paths rasterize to coverage masks in device pixels, cached in the atlas by shape, style, ink,
// transform and position within a sixteenth of a pixel, and draw as sprites.
fn addPath(self: *Scene, gpa: std.mem.Allocator, atlas: Atlas, path: *const Path, style: PathStyle, ink: Ink) MaskError!void {
    try self.ensureRoots(gpa);
    if (path.points.items.len == 0 or self.opacity <= 0) return;
    const s = self.scale;
    const t = Transform.scale(s, s).mul(self.transforms.items[self.currentTransform()]);
    if (!t.isInvertible()) return;
    const ix = @floor(t.tx);
    const iy = @floor(t.ty);
    var m = t;
    m.tx = @round((t.tx - ix) * 16) / 16;
    m.ty = @round((t.ty - iy) * 16) / 16;

    // What of it shows, from the box around its points, in device pixels from (ix, iy).
    var lo: [2]f32 = @splat(std.math.inf(f32));
    var hi: [2]f32 = @splat(-std.math.inf(f32));
    for (path.points.items) |q| {
        lo = .{ @min(lo[0], q[0]), @min(lo[1], q[1]) };
        hi = .{ @max(hi[0], q[0]), @max(hi[1], q[1]) };
    }
    const reach: f32 = switch (style) {
        .fill => 0,
        .stroke => |st| st.width / 2 * @max(if (st.join == .miter) st.miter_limit else 1, std.math.sqrt2),
    };
    const box = m.mapBounds((p.Bounds{ .x = lo[0], .y = lo[1], .w = hi[0] - lo[0], .h = hi[1] - lo[1] }).outset(reach)).outset(1);
    if (!(std.math.isFinite(box.x) and std.math.isFinite(box.y) and std.math.isFinite(box.w) and std.math.isFinite(box.h))) return;
    const area = self.visibleArea();
    const shows = box.intersect(.{ .x = area.x * s - ix, .y = area.y * s - iy, .w = area.w * s, .h = area.h * s });
    if (shows.isEmpty()) return;

    const ops = [_]MaskOp{.{ .path = path, .style = style }};
    const key = maskKey(&ops, m);
    if (box.w <= 2 * path_piece and box.h <= 2 * path_piece) return self.addPiece(gpa, atlas, &ops, m, .{ ix, iy }, key, null, ink);
    var y = @floor(shows.y / path_piece) * path_piece;
    while (y < shows.y + shows.h) : (y += path_piece) {
        var x = @floor(shows.x / path_piece) * path_piece;
        while (x < shows.x + shows.w) : (x += path_piece)
            try self.addPiece(gpa, atlas, &ops, m, .{ ix, iy }, key, .{ x, y, x + path_piece, y + path_piece }, ink);
    }
}

fn addPiece(self: *Scene, gpa: std.mem.Allocator, atlas: Atlas, ops: []const MaskOp, m: Transform, at: [2]f32, path_key: u64, window: ?[4]f32, ink: Ink) MaskError!void {
    var h = std.hash.Wyhash.init(path_key);
    if (window) |w| h.update(std.mem.asBytes(&w));
    if (ink == .gradient) hashGradient(&h, ink.gradient);
    const key: Atlas.Key = .{ .kind = if (ink == .color) .mono else .poly, .id = h.final() };
    const tile = atlas.get(key) orelse blk: {
        const mask = try maskOf(gpa, ops, m, window) orelse return;
        defer gpa.free(mask.pixels);
        // Nothing in this piece: remembered as one clear pixel.
        const empty = window != null and std.mem.allEqual(u8, mask.pixels, 0);
        const size: [2]u32 = if (empty) .{ 1, 1 } else mask.size;
        const coverage = mask.pixels[0 .. @as(usize, size[0]) * size[1]];
        const colored: ?[]u8 = if (ink == .gradient) try gradientPixels(gpa, ink.gradient, m, mask.origin, size, coverage) else null;
        defer if (colored) |c| gpa.free(c);
        break :blk atlas.insert(key, .{ .width = size[0], .height = size[1], .pixels = colored orelse coverage, .origin = mask.origin }) catch |err| switch (err) {
            error.AtlasFull => return,
            else => |e| return e,
        };
    };
    switch (ink) {
        .color => |c| try self.addMask(gpa, at, tile, c),
        .gradient => try self.addColorMask(gpa, at, tile, 1),
    }
}

fn hashGradient(h: *std.hash.Wyhash, g: Gradient) void {
    h.update(&.{ @intCast(@backingInt(g.paint)), @intFromBool(g.repeating) });
    h.update(std.mem.asBytes(&g.geometry));
    for (g.stops) |st| h.update(std.mem.asBytes(&[_]f32{ st.color.r, st.color.g, st.color.b, st.color.a, st.offset }));
}

/// `coverage` colored by `g`, as premultiplied RGBA: what `quad.hlsl` does for boxes.
fn gradientPixels(gpa: std.mem.Allocator, g: Gradient, m: Transform, origin: [2]i32, size: [2]u32, coverage: []const u8) error{OutOfMemory}![]u8 {
    const out = try gpa.alloc(u8, coverage.len * 4);
    const inverse = m.invert() orelse Transform.identity;
    const a = g.geometry;
    for (0..size[1]) |y| for (0..size[0]) |x| {
        const i = y * size[0] + x;
        const px = out[i * 4 ..][0..4];
        if (coverage[i] == 0) {
            px.* = @splat(0);
            continue;
        }
        const q = inverse.apply(@as(f32, @floatFromInt(origin[0])) + @as(f32, @floatFromInt(x)) + 0.5, @as(f32, @floatFromInt(origin[1])) + @as(f32, @floatFromInt(y)) + 0.5);
        const t: f32 = switch (g.paint) {
            .solid => 0,
            .linear => blk: {
                const d: [2]f32 = .{ a[2] - a[0], a[3] - a[1] };
                const along = d[0] * d[0] + d[1] * d[1];
                break :blk if (along > 0) ((q[0] - a[0]) * d[0] + (q[1] - a[1]) * d[1]) / along else 1;
            },
            .radial => blk: {
                const dx = (q[0] - a[0]) / @max(a[2], 1e-6);
                const dy = (q[1] - a[1]) / @max(a[3], 1e-6);
                break :blk @sqrt(dx * dx + dy * dy);
            },
        };
        const c = colorAt(g, t);
        const k = @as(f32, @floatFromInt(coverage[i]));
        for (px, c) |*to, v| to.* = @intFromFloat(@round(std.math.clamp(v, 0, 1) * k));
    };
    return out;
}

/// The premultiplied color of `g` at `t` of its line.
fn colorAt(g: Gradient, t_in: f32) [4]f32 {
    if (g.stops.len == 0) return @splat(0);
    var t = t_in;
    const first = g.stops[0].offset;
    const span = g.stops[g.stops.len - 1].offset - first;
    if (g.repeating and span > 0) t = first + @mod(t - first, span);
    var prev = g.stops[0];
    if (t <= prev.offset) return premultiplied(prev.color);
    for (g.stops[1..]) |st| {
        if (t < st.offset) {
            const f = (t - prev.offset) / (st.offset - prev.offset);
            const from: @Vector(4, f32) = premultiplied(prev.color);
            const to: @Vector(4, f32) = premultiplied(st.color);
            return from + (to - from) * @as(@Vector(4, f32), @splat(f));
        }
        prev = st;
    }
    return premultiplied(prev.color);
}

fn premultiplied(c: Color) [4]f32 {
    return .{ c.r * c.a, c.g * c.a, c.b * c.a, c.a };
}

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
    return self.addIconDashed(gpa, atlas, icon, bounds, color, .{});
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
    try self.addSvgTiles(gpa, atlas, doc, bounds, bounds);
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

const MaskOp = struct {
    path: *const Path,
    style: PathStyle,
    cut: bool = false,
};

/// What can still show of what is drawn next, in window coordinates: the current clip within
/// the current layer. Anything outside it is culled, so callers may skip it before the work.
pub fn visibleArea(self: *Scene) p.Bounds {
    if (self.clip_rects.items.len == 0) return .everything;
    return self.clip_rects.items[self.currentClip()].intersect(self.layers.items[self.currentLayer()].bounds);
}

/// `visibleArea` in the current transform's local coordinates: the box around what of it the
/// transform reaches. Null when the transform flattens everything.
pub fn visibleLocal(self: *Scene) ?p.Bounds {
    const area = self.visibleArea();
    if (self.transforms.items.len == 0) return area;
    if (area.w >= p.Bounds.everything.w and area.h >= p.Bounds.everything.h) return area;
    const inv = self.transforms.items[self.currentTransform()].invert() orelse return null;
    return inv.mapBounds(area);
}

/// Where local (0, 0) lands in device pixels, when the current transform is a translation.
pub fn deviceOrigin(self: *Scene) ?[2]f32 {
    if (self.transforms.items.len == 0) return .{ 0, 0 };
    const t = self.transforms.items[self.currentTransform()];
    if (!t.isTranslation()) return null;
    return .{ t.tx * self.scale, t.ty * self.scale };
}

/// A mono tile drawn pixel for pixel with its origin at whole device pixel `at`, as glyphs are.
pub fn addMask(self: *Scene, gpa: std.mem.Allocator, at: [2]f32, tile: Atlas.Tile, color: Color) error{OutOfMemory}!void {
    try self.ensureRoots(gpa);
    if (self.opacity <= 0) return;
    const s = self.scale;
    try self.addMaskAt(gpa, .{
        .x = (at[0] + @as(f32, @floatFromInt(tile.origin[0]))) / s,
        .y = (at[1] + @as(f32, @floatFromInt(tile.origin[1]))) / s,
        .w = @as(f32, @floatFromInt(tile.size[0])) / s,
        .h = @as(f32, @floatFromInt(tile.size[1])) / s,
    }, tile, color);
}

/// A color tile drawn pixel for pixel with its origin at whole device pixel `at`, as color glyphs
/// are, at `opacity`.
pub fn addColorMask(self: *Scene, gpa: std.mem.Allocator, at: [2]f32, tile: Atlas.Tile, opacity: f32) error{OutOfMemory}!void {
    std.debug.assert(tile.kind == .poly);
    try self.ensureRoots(gpa);
    if (self.opacity <= 0 or opacity <= 0) return;
    const s = self.scale;
    const bounds: p.Bounds = .{
        .x = (at[0] + @as(f32, @floatFromInt(tile.origin[0]))) / s,
        .y = (at[1] + @as(f32, @floatFromInt(tile.origin[1]))) / s,
        .w = @as(f32, @floatFromInt(tile.size[0])) / s,
        .h = @as(f32, @floatFromInt(tile.size[1])) / s,
    };
    const clip = self.currentClip();
    try self.poly_sprites.append(gpa, .{
        .bounds = bounds,
        .corner_radii = .{},
        .uv = tile.uv,
        .opacity = opacity * self.opacity,
        .transform = 0,
        .clip = self.clipAround(clip, bounds),
        .order = try self.placeScreen(gpa, bounds, clip) orelse return,
        .texture = tile.texture,
    });
}

/// What an atlas gave for `key`, kept for the rest of the frame: text repeats few glyphs many
/// times. When not `known` the caller sets `tile`, null for one that shows nothing.
pub const Recalled = struct {
    key: Key = @splat(0),
    frame: u32 = 0,
    tile: ?Atlas.Tile = null,

    pub const Key = [5]u32;
    const slots = 1024;
};

pub fn recall(self: *Scene, gpa: std.mem.Allocator, key: Recalled.Key) error{OutOfMemory}!struct { slot: *Recalled, known: bool } {
    if (self.recalled.len == 0) {
        self.recalled = try gpa.alloc(Recalled, Recalled.slots);
        @memset(self.recalled, .{});
    }
    var h: u32 = 0;
    for (key) |k| h = (h ^ k) *% 0x9e3779b1;
    const slot = &self.recalled[h >> 22];
    if (slot.frame == self.frame and std.mem.eql(u32, &slot.key, &key)) return .{ .slot = slot, .known = true };
    slot.frame = 0;
    slot.key = key;
    return .{ .slot = slot, .known = false };
}

/// Masks that share one place in the draw order, such as the glyphs of a line, which costs less
/// than a place for each. Their bounds are in screen coordinates. `end` it before adding more.
pub const MaskRun = struct {
    scene: *Scene,
    mono: usize,
    poly: usize,
    clip: u32,
    visible: p.Bounds,
    bounds: ?p.Bounds = null,

    pub fn add(run: *MaskRun, gpa: std.mem.Allocator, bounds: p.Bounds, tile: Atlas.Tile, color: Color) error{OutOfMemory}!void {
        const sc = run.scene;
        if (!bounds.overlaps(run.visible)) return;
        if (tile.kind == .poly) {
            if (color.a <= 0) return;
            try sc.poly_sprites.append(gpa, .{ .bounds = bounds, .corner_radii = .{}, .uv = tile.uv, .opacity = color.a * sc.opacity, .texture = tile.texture });
        } else try sc.mono_sprites.append(gpa, .{ .bounds = bounds, .color = .from(color.withAlpha(color.a * sc.opacity)), .uv = tile.uv, .texture = tile.texture });
        run.bounds = if (run.bounds) |b| b.unite(bounds) else bounds;
    }

    pub fn end(run: *const MaskRun, gpa: std.mem.Allocator) error{OutOfMemory}!void {
        const sc = run.scene;
        const bounds = run.bounds orelse return;
        const order = try sc.placeScreen(gpa, bounds, run.clip) orelse {
            sc.mono_sprites.shrinkRetainingCapacity(run.mono);
            sc.poly_sprites.shrinkRetainingCapacity(run.poly);
            return;
        };
        const clip = sc.clipAround(run.clip, bounds);
        for (sc.mono_sprites.items[run.mono..]) |*s| {
            s.order = order;
            s.clip = clip;
        }
        for (sc.poly_sprites.items[run.poly..]) |*s| {
            s.order = order;
            s.clip = clip;
        }
    }
};

/// Starts a run of masks, or null where nothing would show.
pub fn maskRun(self: *Scene, gpa: std.mem.Allocator) error{OutOfMemory}!?MaskRun {
    try self.ensureRoots(gpa);
    const visible = self.visibleArea();
    if (self.opacity <= 0 or visible.isEmpty()) return null;
    return .{ .scene = self, .mono = self.mono_sprites.items.len, .poly = self.poly_sprites.items.len, .clip = self.currentClip(), .visible = visible };
}

fn addMaskAt(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds, tile: Atlas.Tile, color: Color) error{OutOfMemory}!void {
    const clip = self.currentClip();
    try self.mono_sprites.append(gpa, .{
        .bounds = bounds,
        .color = .from(color.withAlpha(color.a * self.opacity)),
        .uv = tile.uv,
        .transform = 0,
        .clip = self.clipAround(clip, bounds),
        .order = try self.placeScreen(gpa, bounds, clip) orelse return,
        .texture = tile.texture,
    });
}

fn maskKey(ops: []const MaskOp, m: Transform) u64 {
    var h = std.hash.Wyhash.init(0x9a7e);
    h.update(std.mem.asBytes(&[_]f32{ m.a, m.b, m.c, m.d, m.tx, m.ty }));
    for (ops) |op| {
        h.update(std.mem.asBytes(&op.path.hash()));
        h.update(&.{@intFromBool(op.cut)});
        switch (op.style) {
            .fill => |rule| h.update(&.{ 0, @backingInt(rule) }),
            .stroke => |st| {
                h.update(&.{ 1, @backingInt(st.cap), @backingInt(st.join) });
                h.update(std.mem.asBytes(&[_]f32{ st.width, st.miter_limit, st.dash_offset }));
                h.update(std.mem.sliceAsBytes(st.dash));
            },
        }
    }
    return h.final();
}

/// Paths bigger than this in device pixels are not drawn.
const max_path_size = 4096;

/// The device-pixel outline of one op.
fn outlineOf(gpa: std.mem.Allocator, op: MaskOp, m: Transform, tolerance: f32, lines: *Path.Polylines) error{OutOfMemory}!Path.FillRule {
    switch (op.style) {
        .fill => |rule| {
            try op.path.flatten(gpa, m, tolerance, lines);
            return rule;
        },
        .stroke => |st| {
            // Stroke in local units, so widths follow the transform, then map to device pixels.
            const k = @max(@sqrt(m.a * m.a + m.b * m.b + m.c * m.c + m.d * m.d), 1e-3);
            var center: Path.Polylines = .{};
            defer center.deinit(gpa);
            try op.path.flatten(gpa, .identity, tolerance / k, &center);
            const first = lines.points.items.len;
            try stroke.stroke(gpa, &center, st, tolerance / k, lines);
            for (lines.points.items[first..]) |*q| q.* = m.apply(q[0], q[1]);
            return .nonzero;
        },
    }
}

/// Coverage of the ops together: drawn layers add up as overlapping shapes do, cut layers
/// take away. The tile covers the drawn layers.
fn rasterizeMask(gpa: std.mem.Allocator, atlas: Atlas, key: Atlas.Key, ops: []const MaskOp, m: Transform) MaskError!?Atlas.Tile {
    return rasterizeMaskIn(gpa, atlas, key, ops, m, null);
}

/// The mask of `ops` at `m`, only within `window` (left, top, right, bottom) when given.
fn rasterizeMaskIn(gpa: std.mem.Allocator, atlas: Atlas, key: Atlas.Key, ops: []const MaskOp, m: Transform, window: ?[4]f32) MaskError!?Atlas.Tile {
    const mask = try maskOf(gpa, ops, m, window) orelse return null;
    defer gpa.free(mask.pixels);
    return atlas.insert(key, .{ .width = mask.size[0], .height = mask.size[1], .pixels = mask.pixels, .origin = mask.origin }) catch |err| switch (err) {
        error.AtlasFull => null,
        else => |e| e,
    };
}

const Mask = struct { pixels: []u8, size: [2]u32, origin: [2]i32 };

/// The coverage `rasterizeMaskIn` stores, for the caller to free; null when it covers nothing.
fn maskOf(gpa: std.mem.Allocator, ops: []const MaskOp, m: Transform, window: ?[4]f32) error{OutOfMemory}!?Mask {
    const tolerance = 0.25;
    const outlines = try gpa.alloc(Path.Polylines, ops.len);
    defer gpa.free(outlines);
    const rules = try gpa.alloc(Path.FillRule, ops.len);
    defer gpa.free(rules);
    for (outlines) |*o| o.* = .{};
    defer for (outlines) |*o| o.deinit(gpa);
    var bounds: ?[4]f32 = null;
    for (ops, outlines, rules) |op, *o, *r| {
        r.* = try outlineOf(gpa, op, m, tolerance, o);
        if (op.cut) continue;
        const b = o.bounds() orelse continue;
        bounds = if (bounds) |a| .{ @min(a[0], b[0]), @min(a[1], b[1]), @max(a[2], b[2]), @max(a[3], b[3]) } else b;
    }
    var b = bounds orelse return null;
    if (window) |win| b = .{ @max(b[0], win[0]), @max(b[1], win[1]), @min(b[2], win[2]), @min(b[3], win[3]) };
    const x0 = @floor(b[0]);
    const y0 = @floor(b[1]);
    const fw = @ceil(b[2]) - x0;
    const fh = @ceil(b[3]) - y0;
    if (!(fw >= 1 and fh >= 1 and fw <= max_path_size and fh <= max_path_size)) return null;
    // Where it starts is kept in whole pixels.
    if (!(@abs(x0) < 1 << 31 and @abs(y0) < 1 << 31)) return null;
    const w: u32 = @intFromFloat(fw);
    const h: u32 = @intFromFloat(fh);
    const mask = try gpa.alloc(u8, w * h);
    errdefer gpa.free(mask);
    @memset(mask, 0);
    for (ops, outlines, rules) |op, *o, r| {
        if (o.points.items.len == 0) continue;
        const more = try raster.coverage(gpa, o, r, .{ x0, y0 }, w, h);
        defer gpa.free(more);
        for (mask, more) |*d, c| {
            const a: u32 = d.*;
            d.* = if (op.cut) @intCast(a * (255 - @as(u32, c)) / 255) else @intCast(a + c - a * c / 255);
        }
    }
    return .{ .pixels = mask, .size = .{ w, h }, .origin = .{ @intFromFloat(x0), @intFromFloat(y0) } };
}

pub const ImageOptions = struct {
    corner_radii: p.Corners = .{},
    opacity: f32 = 1,
    grayscale: bool = false,
};

/// The image in `tile` stretched over `bounds`.
pub fn addPolySprite(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds, tile: Atlas.Tile, opts: ImageOptions) error{OutOfMemory}!void {
    std.debug.assert(tile.kind == .poly);
    try self.ensureRoots(gpa);
    if (self.opacity <= 0 or opts.opacity <= 0) return;
    try self.poly_sprites.append(gpa, .{
        .bounds = bounds,
        .corner_radii = opts.corner_radii.fit(bounds.w, bounds.h),
        .uv = tile.uv,
        .opacity = opts.opacity * self.opacity,
        .grayscale = @intFromBool(opts.grayscale),
        .transform = self.currentTransform(),
        .clip = self.clipFor(bounds),
        .order = try self.place(gpa, bounds) orelse return,
        .texture = tile.texture,
    });
}

/// A texture the app fills, stretched over `bounds`; whether any of it shows.
pub fn addSurface(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds, s: Surface, opts: ImageOptions) error{OutOfMemory}!bool {
    const largest = @import("surface.zig").max_size;
    if (s.size[0] == 0 or s.size[1] == 0 or s.size[0] > largest or s.size[1] > largest) return false;
    const index: u32 = @intCast(self.surfaces.items.len);
    try self.surfaces.ensureUnusedCapacity(gpa, 1);
    const before = self.poly_sprites.items.len;
    try self.addPolySprite(gpa, bounds, .{ .kind = .poly, .texture = texture_ids.surface | index, .uv = .{ 0, 0, 1, 1 }, .size = s.size, .origin = .{ 0, 0 } }, opts);
    if (self.poly_sprites.items.len == before) return false;
    self.surfaces.appendAssumeCapacity(s);
    return true;
}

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
    inline for (kinds) |kind| try self.sortItems(gpa, kind);
    std.mem.sortUnstable(p.Cover, self.covers.items, {}, inFront);
    try self.partCovers(gpa);
    self.batches.clearRetainingCapacity();
    var next: [kinds.len]usize = @splat(0);
    while (true) {
        var pick: ?usize = null;
        var lowest: u32 = std.math.maxInt(u32);
        var limit: u32 = std.math.maxInt(u32);
        inline for (kinds, 0..) |kind, k| {
            const list = self.items(kind);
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
            const list = self.items(kind);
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
fn sortItems(self: *Scene, gpa: std.mem.Allocator, comptime kind: Kind) error{OutOfMemory}!void {
    const T = Item(kind);
    const list = self.items(kind);
    var sorted = true;
    var highest: u32 = 0;
    for (list, 0..) |*item, i| {
        highest = @max(highest, item.order);
        if (i > 0 and less(T)({}, item.*, list[i - 1])) sorted = false;
    }
    if (sorted) return;
    // Layers make orders large, and a few primitives are not worth counting for.
    if (list.len < 32 or highest >= 4 * list.len) return std.mem.sortUnstable(T, list, {}, less(T));
    self.sort_starts.clearRetainingCapacity();
    try self.sort_starts.appendNTimes(gpa, 0, highest + 2);
    const starts = self.sort_starts.items;
    for (list) |*item| starts[item.order + 1] += 1;
    for (starts[1..], starts[0 .. starts.len - 1]) |*at, before| at.* += before;
    try self.sort_space.resize(gpa, list.len * @sizeOf(T));
    const space: []align(sort_align) T = @ptrCast(self.sort_space.items);
    for (list) |*item| {
        space[starts[item.order]] = item.*;
        starts[item.order] += 1;
    }
    @memcpy(list, space);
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

const sort_align = 16;

/// The lowest order in `layer` of what its covers leave to be drawn. Covers up to it hide
/// nothing but each other.
pub fn lowestDrawn(self: *const Scene, layer: u32) u32 {
    var lowest: u32 = std.math.maxInt(u32);
    for (self.batches.items) |batch| {
        if (batch.layer != layer) continue;
        inline for (kinds) |kind| if (batch.kind == kind) {
            const list = self.items(kind)[batch.start..][0..batch.count];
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

fn areaOf(r: [4]f32) f32 {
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

test "a shadow ends where it no longer shows" {
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), gaussian_tail[0], 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0.02275), gaussian_tail[2 * tail_steps], 1e-4);
    try std.testing.expectEqual(@as(f32, 0), shadowReach(1.0 / 512.0));
    try std.testing.expect(shadowReach(0.15) > 2.2 and shadowReach(0.15) < 2.3);
    try std.testing.expect(shadowReach(1) > 2.88 and shadowReach(1) < 3);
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

test "what a clip leaves whole is drawn without it" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{ .scale = 1.25 };
    defer scene.deinit(gpa);
    try scene.pushClip(gpa, .{ .x = 0, .y = 0, .w = 80, .h = 80 }, .{});
    try scene.addQuad(gpa, .{ .x = 0, .y = 0, .w = 80, .h = 40 }, .{});
    try scene.addQuad(gpa, .{ .x = 0, .y = 60, .w = 80, .h = 40 }, .{});
    // On the arc's side of a rounded clip inside it, then clear of it.
    try scene.pushClip(gpa, .{ .x = 0, .y = 0, .w = 80, .h = 80 }, .all(16));
    try scene.addQuad(gpa, .{ .x = 0, .y = 0, .w = 40, .h = 40 }, .{});
    try scene.addQuad(gpa, .{ .x = 8, .y = 8, .w = 40, .h = 40 }, .{});
    for ([_]u32{ 0, 1, 2, 0 }, scene.quads.items) |want, q| try std.testing.expectEqual(want, q.clip);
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

test "polygon clips keep their points after them, and ellipses cull by their bounds" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{};
    defer scene.deinit(gpa);
    var pts: [10][2]f32 = undefined;
    for (&pts, 0..) |*q, i| {
        const a = @as(f32, @floatFromInt(i)) / 10 * std.math.tau;
        q.* = .{ 50 + 40 * @cos(a), 50 + 40 * @sin(a) };
    }
    try scene.pushClipPolygon(gpa, &pts);
    try scene.addQuad(gpa, .{ .x = 0, .y = 0, .w = 100, .h = 100 }, .{});
    scene.popClip();
    // The clip, then its ten points in two entries; a quad after it has no clip.
    try std.testing.expectEqual(@as(usize, 4), scene.clips.items.len);
    try std.testing.expectEqual(scene.clips.items.len, scene.clip_rects.items.len);
    try std.testing.expectEqual(@as(u32, 1), scene.quads.items[0].clip);
    try std.testing.expectEqual(@as(f32, 10), scene.clips.items[1].radii.top_right);
    const second = std.mem.bytesToValue([16]f32, std.mem.asBytes(&scene.clips.items[3]));
    try std.testing.expectEqual(pts[9], second[2..4].*);

    try scene.pushClipEllipse(gpa, .{ 50, 50 }, .{ 40, 10 });
    // It spans 40 to 60 down: the first two miss it, the last crosses it.
    try scene.addQuad(gpa, .{ .x = 0, .y = 0, .w = 100, .h = 30 }, .{});
    try scene.addQuad(gpa, .{ .x = 0, .y = 70, .w = 100, .h = 30 }, .{});
    try scene.addQuad(gpa, .{ .x = 0, .y = 35, .w = 100, .h = 10 }, .{});
    scene.popClip();
    try std.testing.expectEqual(@as(usize, 2), scene.quads.items.len);
    try std.testing.expectEqual(@as(u32, 4), scene.quads.items[1].clip);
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

test "layers composite into their parent after their content" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{};
    defer scene.deinit(gpa);
    const b: p.Bounds = .{ .x = 10.3, .y = 10, .w = 50, .h = 50 };
    try scene.addQuad(gpa, b, .{});
    try scene.pushLayer(gpa, b, 0.5);
    try scene.addQuad(gpa, b, .{});
    try scene.addQuad(gpa, b, .{});
    try scene.popLayer(gpa);
    try scene.finish(gpa);
    try std.testing.expectEqual(@as(usize, 2), scene.layers.items.len);
    try std.testing.expectEqual(@as(f32, 10), scene.layers.items[1].bounds.x);
    try std.testing.expectEqual(@as(f32, 51), scene.layers.items[1].bounds.w);
    try std.testing.expectEqualSlices(Batch, &.{
        .{ .kind = .quad, .start = 0, .count = 1, .layer = 0 },
        .{ .kind = .poly_sprite, .start = 0, .count = 1, .texture = texture_ids.layer | 1, .layer = 0 },
        .{ .kind = .quad, .start = 1, .count = 2, .layer = 1 },
    }, scene.batches.items);
}

test "reduced effects fold group opacity into primitives" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{ .reduced_effects = true };
    defer scene.deinit(gpa);
    const b: p.Bounds = .{ .x = 0, .y = 0, .w = 10, .h = 10 };
    try scene.pushLayer(gpa, b, 0.5);
    try scene.addQuad(gpa, b, .{ .opacity = 0.5 });
    try scene.addBackdropBlur(gpa, b, .{}, 4);
    try scene.popLayer(gpa);
    try std.testing.expectEqual(@as(f32, 0.25), scene.quads.items[0].opacity);
    try std.testing.expectEqual(@as(usize, 0), scene.poly_sprites.items.len);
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

test "zero opacity skips layers and primitives" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{};
    defer scene.deinit(gpa);
    const b: p.Bounds = .{ .x = 0, .y = 0, .w = 40, .h = 40 };
    try scene.pushLayer(gpa, b, 0);
    try scene.addQuad(gpa, b, .{ .background = .white });
    try scene.addBackdropBlur(gpa, b, .{}, 8);
    try scene.popLayer(gpa);
    try std.testing.expectEqual(@as(usize, 1), scene.layers.items.len);
    try std.testing.expectEqual(@as(usize, 0), scene.quads.items.len);
    try std.testing.expectEqual(@as(usize, 0), scene.poly_sprites.items.len);
    try std.testing.expectEqual(@as(f32, 1), scene.opacity);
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

test "a blurred backdrop partly out of view keeps its scale: the image is of the part that shows" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{ .view = .{ .x = 0, .y = 0, .w = 200, .h = 100 } };
    defer scene.deinit(gpa);
    try scene.addBackdropBlur(gpa, .{ .x = -50, .y = 60, .w = 100, .h = 80 }, .all(8), 4);
    const region = scene.backdrops.items[0].region;
    try std.testing.expectEqual(p.Bounds{ .x = 0, .y = 60, .w = 50, .h = 40 }, region);
    const sprite = scene.poly_sprites.items[0];
    try std.testing.expectEqual(p.Bounds{ .x = -50, .y = 60, .w = 100, .h = 80 }, sprite.bounds);
    try std.testing.expectEqual([4]f32{ -1, 0, 2, 2 }, sprite.uv);
    try std.testing.expectEqual(@as(f32, 8), sprite.corner_radii.top_left);
}

test "what a transform flattens is not drawn, turned or not" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{};
    defer scene.deinit(gpa);
    try scene.pushTransform(gpa, Transform.rotate(0.8).mul(.scale(1, 0)));
    try scene.addQuad(gpa, .{ .x = 0, .y = 0, .w = 50, .h = 50 }, .{ .background = .white });
    try std.testing.expectEqual(@as(usize, 0), scene.quads.items.len);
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

test "a star crosses itself, a triangle does not" {
    try std.testing.expect(crosses(&.{ .{ 5, 0 }, .{ 8, 10 }, .{ 0, 4 }, .{ 10, 4 }, .{ 2, 10 } }));
    try std.testing.expect(!crosses(&.{ .{ 5, 0 }, .{ 10, 10 }, .{ 0, 10 } }));
}

/// Remembers what is put in it, as the GPU atlas does.
const KeepingAtlas = struct {
    tiles: std.AutoHashMapUnmanaged(Atlas.Key, Atlas.Tile) = .empty,
    pixels: std.ArrayList([]u8) = .empty,
    largest: u32 = 0,

    fn deinit(self: *KeepingAtlas) void {
        for (self.pixels.items) |px| std.testing.allocator.free(px);
        self.pixels.deinit(std.testing.allocator);
        self.tiles.deinit(std.testing.allocator);
    }
    fn atlas(self: *KeepingAtlas) Atlas {
        return .{ .ptr = self, .vtable = &.{ .get = get, .insert = insert } };
    }
    fn get(ptr: *anyopaque, k: Atlas.Key) ?Atlas.Tile {
        const self: *KeepingAtlas = @ptrCast(@alignCast(ptr));
        return self.tiles.get(k);
    }
    fn insert(ptr: *anyopaque, k: Atlas.Key, b: Atlas.Bitmap) Atlas.Error!Atlas.Tile {
        const self: *KeepingAtlas = @ptrCast(@alignCast(ptr));
        self.largest = @max(self.largest, @max(b.width, b.height));
        const tile: Atlas.Tile = .{ .kind = k.kind, .texture = @intCast(self.pixels.items.len), .uv = @splat(0), .size = .{ b.width, b.height }, .origin = b.origin };
        try self.pixels.append(std.testing.allocator, try std.testing.allocator.dupe(u8, b.pixels));
        try self.tiles.put(std.testing.allocator, k, tile);
        return tile;
    }
};

test "a large path is drawn in pieces, those that show, and again from the atlas" {
    const gpa = std.testing.allocator;
    var kept: KeepingAtlas = .{};
    defer kept.deinit();
    var sc: Scene = .{};
    defer sc.deinit(gpa);
    var path: Path = .{};
    defer path.deinit(gpa);
    try path.rect(gpa, .{ .x = 0, .y = 0, .w = 10000, .h = 700 });
    sc.clear();
    try sc.pushClip(gpa, .{ .x = 0, .y = 0, .w = 1000, .h = 1000 }, .{});
    try sc.fillPath(gpa, kept.atlas(), &path, .{ .ink = .{ .color = .white } });
    sc.popClip();
    // 1000 by 700 of it shows: four pieces by three, whole to the pixel.
    try std.testing.expectEqual(@as(usize, 12), sc.mono_sprites.items.len);
    try std.testing.expect(kept.largest <= path_piece);
    var area: f32 = 0;
    for (sc.mono_sprites.items) |m| area += m.bounds.w * m.bounds.h;
    try std.testing.expectEqual(@as(f32, 4 * 256 * 700), area);
    const made = kept.pixels.items.len;
    try sc.fillPath(gpa, kept.atlas(), &path, .{ .ink = .{ .color = .black } });
    try std.testing.expect(kept.pixels.items.len > made);
    const all = kept.pixels.items.len;
    try sc.fillPath(gpa, kept.atlas(), &path, .{ .ink = .{ .color = .white } });
    try std.testing.expectEqual(all, kept.pixels.items.len);
}

test "a path filled with a gradient has its colors where it puts them" {
    const gpa = std.testing.allocator;
    var kept: KeepingAtlas = .{};
    defer kept.deinit();
    var sc: Scene = .{};
    defer sc.deinit(gpa);
    var path: Path = .{};
    defer path.deinit(gpa);
    try path.rect(gpa, .{ .x = 0, .y = 0, .w = 100, .h = 1 });
    const stops = [_]ColorStop{ .{ .color = .hex("#ff0000"), .offset = 0 }, .{ .color = .hex("#0000ff00"), .offset = 1 } };
    try sc.fillPath(gpa, kept.atlas(), &path, .{ .ink = .{ .gradient = .{ .paint = .linear, .geometry = .{ 0, 0, 100, 0 }, .stops = &stops } } });
    try std.testing.expectEqual(@as(usize, 1), sc.poly_sprites.items.len);
    const px = kept.pixels.items[0];
    try std.testing.expectEqual(@as(usize, 400), px.len);
    // Premultiplied: red fading out, no blue from the clear end.
    try std.testing.expectApproxEqAbs(@as(f32, 254), @as(f32, @floatFromInt(px[0])), 1);
    try std.testing.expectApproxEqAbs(@as(f32, 126), @as(f32, @floatFromInt(px[50 * 4])), 2);
    try std.testing.expectApproxEqAbs(@as(f32, 126), @as(f32, @floatFromInt(px[50 * 4 + 3])), 2);
    try std.testing.expectEqual(@as(u8, 0), px[50 * 4 + 2]);
}
