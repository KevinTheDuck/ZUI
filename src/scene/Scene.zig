//! What one frame draws: quads, shadows, sprites and layers, added back to front, then sorted by
//! `finish` into batches the renderer draws with few changes of state.

const std = @import("std");
const Color = @import("core").Color;
const p = @import("primitives.zig");
const Transform = @import("Transform.zig").Transform;
const BoundsGrid = @import("BoundsGrid.zig");
const Atlas = @import("Atlas.zig");
const Surface = @import("surface.zig").Surface;
const max_surface = @import("surface.zig").max_size;
const Path = @import("Path.zig");
const svg = @import("svg.zig");

const clipping = @import("clipping.zig");
const path_sprites = @import("path_sprites.zig");
const svg_sprites = @import("svg_sprites.zig");
const batching = @import("batching.zig");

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

const clipFor = clipping.clipFor;
const clipAround = clipping.clipAround;
pub const pushClip = clipping.pushClip;
pub const pushClipEllipse = clipping.pushClipEllipse;
pub const pushClipPolygon = clipping.pushClipPolygon;
const crosses = clipping.crosses;
pub const popClip = clipping.popClip;
pub const PathFill = path_sprites.PathFill;
pub const PathStroke = path_sprites.PathStroke;
pub const MaskError = path_sprites.MaskError;
pub const fillPath = path_sprites.fillPath;
pub const strokePath = path_sprites.strokePath;
const PathStyle = path_sprites.PathStyle;
pub const Icon = svg_sprites.Icon;
pub const Dash = svg_sprites.Dash;
pub const addIcon = svg_sprites.addIcon;
pub const addIconDashed = svg_sprites.addIconDashed;
pub const Svg = svg_sprites.Svg;
pub const addSvg = svg_sprites.addSvg;
pub const addSvgTiles = svg_sprites.addSvgTiles;
pub const finish = batching.finish;
pub const sortItems = batching.sortItems;
const sort_align = batching.sort_align;
pub const lowestDrawn = batching.lowestDrawn;
const areaOf = batching.areaOf;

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

/// The lists that say what a finished scene draws.
const drawn_lists = .{ "quads", "shadows", "mono_sprites", "poly_sprites", "stops", "transforms", "clips", "covers", "cover_parts", "batches", "layers", "backdrops" };

/// What a finished scene drew, to tell whether the next draws the same.
pub const Drawn = struct {
    quads: std.ArrayList(p.Quad) = .empty,
    shadows: std.ArrayList(p.Shadow) = .empty,
    mono_sprites: std.ArrayList(p.MonoSprite) = .empty,
    poly_sprites: std.ArrayList(p.PolySprite) = .empty,
    stops: std.ArrayList(p.Stop) = .empty,
    transforms: std.ArrayList(Transform) = .empty,
    clips: std.ArrayList(p.Clip) = .empty,
    covers: std.ArrayList(p.Cover) = .empty,
    cover_parts: std.ArrayList(p.Cover) = .empty,
    batches: std.ArrayList(Batch) = .empty,
    layers: std.ArrayList(Layer) = .empty,
    backdrops: std.ArrayList(Backdrop) = .empty,
    scale: f32 = 0,

    pub fn deinit(self: *Drawn, gpa: std.mem.Allocator) void {
        inline for (drawn_lists) |name| @field(self, name).deinit(gpa);
    }
};

/// Starts the next frame, giving `last` what this one drew for the room `last` has.
pub fn next(self: *Scene, last: *Drawn) void {
    inline for (drawn_lists) |name| std.mem.swap(@TypeOf(@field(self, name)), &@field(self, name), &@field(last, name));
    last.scale = self.scale;
    self.clear();
}

/// Whether this finished scene draws what `last` did. What fills surfaces is not known, so one
/// with any never does.
pub fn same(self: *const Scene, last: *const Drawn) bool {
    if (self.scale != last.scale or self.surfaces.items.len > 0) return false;
    inline for (drawn_lists) |name| if (@field(self, name).items.len != @field(last, name).items.len) return false;
    inline for (drawn_lists) |name| {
        const a = @field(self, name).items;
        const b = @field(last, name).items;
        if (@typeInfo(@TypeOf(a[0])).@"struct".layout == .@"extern") {
            if (!std.mem.eql(u8, std.mem.sliceAsBytes(a), std.mem.sliceAsBytes(b))) return false;
        } else for (a, b) |x, y| if (!std.meta.eql(x, y)) return false;
    }
    return true;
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
pub fn reserve(gpa: std.mem.Allocator, n: usize, lists: anytype) error{OutOfMemory}!void {
    inline for (lists) |list| try list.ensureUnusedCapacity(gpa, n);
}

// Index 0 of transforms and clips is the identity and "no clip".
pub fn ensureRoots(self: *Scene, gpa: std.mem.Allocator) error{OutOfMemory}!void {
    if (self.transforms.items.len > 0) return;
    try reserve(gpa, 1, .{ &self.transforms, &self.transform_moving, &self.clips, &self.clip_rects, &self.clip_solids, &self.layers });
    self.transforms.appendAssumeCapacity(.identity);
    self.transform_moving.appendAssumeCapacity(false);
    self.clips.appendAssumeCapacity(std.mem.zeroes(p.Clip));
    self.clip_rects.appendAssumeCapacity(.everything);
    self.clip_solids.appendAssumeCapacity(.everything);
    self.layers.appendAssumeCapacity(.{ .bounds = .everything, .opacity = 1, .parent_clip = 0, .clip_base = 0 });
}

pub fn currentLayer(self: *const Scene) u32 {
    var i = self.layer_stack.items.len;
    while (i > 0) {
        i -= 1;
        if (self.layer_stack.items[i].layer) |l| return l;
    }
    return 0;
}

pub fn currentTransform(self: *const Scene) u32 {
    return if (self.transform_stack.items.len == 0) 0 else self.transform_stack.items[self.transform_stack.items.len - 1];
}

// A layer starts a fresh clip chain; its composite carries the clip outside it.
pub fn currentClip(self: *const Scene) u32 {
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
pub fn solidPixels(self: *const Scene, t: Transform, box: p.Bounds, radii: p.Corners) p.Bounds {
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
pub const pixel_slack = 1.0 / 512.0;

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

pub fn placeScreen(self: *Scene, gpa: std.mem.Allocator, screen: p.Bounds, clip: u32) error{OutOfMemory}!?u32 {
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

pub const MaskOp = struct {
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

pub fn addMaskAt(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds, tile: Atlas.Tile, color: Color) error{OutOfMemory}!void {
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
    if (s.size[0] == 0 or s.size[1] == 0 or s.size[0] > max_surface or s.size[1] > max_surface) return false;
    const index: u32 = @intCast(self.surfaces.items.len);
    try self.surfaces.ensureUnusedCapacity(gpa, 1);
    const before = self.poly_sprites.items.len;
    try self.addPolySprite(gpa, bounds, .{ .kind = .poly, .texture = texture_ids.surface | index, .uv = .{ 0, 0, 1, 1 }, .size = s.size, .origin = .{ 0, 0 } }, opts);
    if (self.poly_sprites.items.len == before) return false;
    self.surfaces.appendAssumeCapacity(s);
    return true;
}

test "a shadow ends where it no longer shows" {
    try std.testing.expectApproxEqAbs(@as(f32, 0.5), gaussian_tail[0], 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 0.02275), gaussian_tail[2 * tail_steps], 1e-4);
    try std.testing.expectEqual(@as(f32, 0), shadowReach(1.0 / 512.0));
    try std.testing.expect(shadowReach(0.15) > 2.2 and shadowReach(0.15) < 2.3);
    try std.testing.expect(shadowReach(1) > 2.88 and shadowReach(1) < 3);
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

test "a scene draws the same as the last one until something in it differs" {
    const gpa = std.testing.allocator;
    var scene: Scene = .{};
    defer scene.deinit(gpa);
    var last: Drawn = .{};
    defer last.deinit(gpa);
    const Add = struct {
        fn all(s: *Scene, x: f32, blur: f32, opacity: f32) !void {
            const b: p.Bounds = .{ .x = x, .y = 0, .w = 40, .h = 40 };
            try s.addQuad(testing_gpa, b, .{ .background = .white });
            try s.addShadow(testing_gpa, .{ .bounds = b }, .{ .color = .black, .blur = blur });
            try s.pushLayer(testing_gpa, b, opacity);
            try s.addBackdropBlur(testing_gpa, b, .{}, 6);
            try s.popLayer(testing_gpa);
            try s.finish(testing_gpa);
        }
        const testing_gpa = std.testing.allocator;
    };
    try Add.all(&scene, 0, 4, 0.5);
    try std.testing.expect(!scene.same(&last));
    scene.next(&last);
    try Add.all(&scene, 0, 4, 0.5);
    try std.testing.expect(scene.same(&last));
    for ([_][3]f32{ .{ 1, 4, 0.5 }, .{ 0, 5, 0.5 }, .{ 0, 4, 0.6 } }) |with| {
        scene.clear();
        try Add.all(&scene, with[0], with[1], with[2]);
        try std.testing.expect(!scene.same(&last));
    }
    scene.clear();
    scene.scale = 2;
    try Add.all(&scene, 0, 4, 0.5);
    try std.testing.expect(!scene.same(&last));
    // One that draws nothing is not the last one either.
    scene.clear();
    scene.scale = 1;
    try scene.finish(gpa);
    try std.testing.expect(!scene.same(&last));
}

/// Remembers what is put in it, as the GPU atlas does.
pub const KeepingAtlas = struct {
    tiles: std.AutoHashMapUnmanaged(Atlas.Key, Atlas.Tile) = .empty,
    pixels: std.ArrayList([]u8) = .empty,
    largest: u32 = 0,

    pub fn deinit(self: *KeepingAtlas) void {
        for (self.pixels.items) |px| std.testing.allocator.free(px);
        self.pixels.deinit(std.testing.allocator);
        self.tiles.deinit(std.testing.allocator);
    }
    pub fn atlas(self: *KeepingAtlas) Atlas {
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
