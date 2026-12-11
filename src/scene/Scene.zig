const std = @import("std");
const Color = @import("core").Color;
const p = @import("primitives.zig");
const Transform = @import("Transform.zig");
const BoundsGrid = @import("BoundsGrid.zig");
const Atlas = @import("Atlas.zig");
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
transform_stack: std.ArrayList(u32) = .empty,
clip_stack: std.ArrayList(u32) = .empty,
layers: std.ArrayList(Layer) = .empty,
layer_stack: std.ArrayList(LayerFrame) = .empty,
backdrops: std.ArrayList(Backdrop) = .empty,
grid: BoundsGrid = .{},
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
    pub const backdrop: u32 = 0x4000_0000;
    pub const layer: u32 = 0x8000_0000;
    pub const frozen: u32 = 0xffff_ffff;
};

const layer_shift = 24;

pub fn deinit(self: *Scene, gpa: std.mem.Allocator) void {
    self.quads.deinit(gpa);
    self.shadows.deinit(gpa);
    self.mono_sprites.deinit(gpa);
    self.poly_sprites.deinit(gpa);
    self.stops.deinit(gpa);
    self.transforms.deinit(gpa);
    self.clips.deinit(gpa);
    self.batches.deinit(gpa);
    self.clip_rects.deinit(gpa);
    self.transform_stack.deinit(gpa);
    self.clip_stack.deinit(gpa);
    self.layers.deinit(gpa);
    self.layer_stack.deinit(gpa);
    self.backdrops.deinit(gpa);
    self.grid.deinit(gpa);
}

pub fn clear(self: *Scene) void {
    self.quads.clearRetainingCapacity();
    self.shadows.clearRetainingCapacity();
    self.mono_sprites.clearRetainingCapacity();
    self.poly_sprites.clearRetainingCapacity();
    self.stops.clearRetainingCapacity();
    self.transforms.clearRetainingCapacity();
    self.clips.clearRetainingCapacity();
    self.batches.clearRetainingCapacity();
    self.clip_rects.clearRetainingCapacity();
    self.transform_stack.clearRetainingCapacity();
    self.clip_stack.clearRetainingCapacity();
    self.layers.clearRetainingCapacity();
    self.layer_stack.clearRetainingCapacity();
    self.backdrops.clearRetainingCapacity();
    self.opacity = 1;
    self.grid.clear();
}

// Index 0 of transforms and clips is the identity and "no clip".
fn ensureRoots(self: *Scene, gpa: std.mem.Allocator) !void {
    if (self.transforms.items.len > 0) return;
    try self.transforms.append(gpa, .identity);
    try self.clips.append(gpa, std.mem.zeroes(p.Clip));
    try self.clip_rects.append(gpa, .everything);
    try self.layers.append(gpa, .{ .bounds = .everything, .opacity = 1, .parent_clip = 0, .clip_base = 0 });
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
    const s = self.scale;
    const x0 = @floor(b.x * s) / s;
    const y0 = @floor(b.y * s) / s;
    return .{ .x = x0, .y = y0, .w = @ceil((b.x + b.w) * s) / s - x0, .h = @ceil((b.y + b.h) * s) / s - y0 };
}

/// Draws everything added until the matching `popLayer` offscreen, then composites it with
/// `opacity`, as CSS group opacity. `bounds` must cover the content, shadows included.
pub fn pushLayer(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds, opacity: f32) !void {
    try self.ensureRoots(gpa);
    if (self.reduced_effects or self.layers.items.len >= 1 << (32 - layer_shift - 1)) {
        try self.layer_stack.append(gpa, .{ .layer = null, .opacity = self.opacity });
        self.opacity *= opacity;
        return;
    }
    const t = self.transforms.items[self.currentTransform()];
    const parent = self.layers.items[self.currentLayer()].bounds;
    const parent_clip = self.currentClip();
    const screen = t.mapBounds(bounds).intersect(self.clip_rects.items[parent_clip]).intersect(parent);
    try self.layers.append(gpa, .{
        .bounds = self.snapOut(screen),
        .opacity = opacity,
        .parent_clip = parent_clip,
        .clip_base = self.clip_stack.items.len,
    });
    try self.layer_stack.append(gpa, .{ .layer = @intCast(self.layers.items.len - 1), .opacity = self.opacity });
}

pub fn popLayer(self: *Scene, gpa: std.mem.Allocator) !void {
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
pub fn addFrozenFrame(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds) !void {
    try self.ensureRoots(gpa);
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
/// after it.
pub fn addBackdropBlur(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds, radii: p.Corners, sigma: f32) !void {
    try self.ensureRoots(gpa);
    if (self.reduced_effects) return;
    const t = self.transforms.items[self.currentTransform()];
    const layer = self.currentLayer();
    const region = self.snapOut(t.mapBounds(bounds).intersect(self.layers.items[layer].bounds));
    if (region.isEmpty()) return;
    const order = try self.placeScreen(gpa, region, self.currentClip()) orelse return;
    try self.backdrops.append(gpa, .{ .region = region, .sigma = sigma, .layer = layer });
    try self.poly_sprites.append(gpa, .{
        .bounds = region,
        .corner_radii = radii.fit(region.w, region.h),
        .uv = .{ 0, 0, 1, 1 },
        .clip = self.currentClip(),
        .order = order,
        .texture = texture_ids.backdrop | @as(u32, @intCast(self.backdrops.items.len - 1)),
    });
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

/// The draw order for a primitive covering `local`, or null when it is clipped away. The layer
/// index sits in the high bits, so sorting by order also groups by layer.
fn place(self: *Scene, gpa: std.mem.Allocator, local: p.Bounds) !?u32 {
    const t = self.transforms.items[self.currentTransform()];
    const pad = 1 / @max(t.scaleFactor(), 1e-3);
    return self.placeScreen(gpa, t.mapBounds(local.outset(pad)), self.currentClip());
}

fn placeScreen(self: *Scene, gpa: std.mem.Allocator, screen: p.Bounds, clip: u32) !?u32 {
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
        .opacity = opts.opacity * self.opacity,
        .order = order,
    };
    if (opts.gradient) |g| if (g.stops.len > 0) {
        quad.paint = @backingInt(g.paint) | if (g.repeating) p.repeating_flag else 0;
        quad.paint_geometry = g.geometry;
        if (opts.tile) |t| quad.tile = t;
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
    shadow.color.a *= self.opacity;
    shadow.transform = self.currentTransform();
    shadow.clip = self.currentClip();
    shadow.order = try self.place(gpa, covered) orelse return;
    try self.shadows.append(gpa, shadow);
}

/// Atlas coverage in `tile` tinted with `color`, as a glyph or a mask icon.
pub fn addMonoSprite(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds, tile: Atlas.Tile, color: Color) !void {
    std.debug.assert(tile.kind == .mono);
    try self.ensureRoots(gpa);
    try self.mono_sprites.append(gpa, .{
        .bounds = bounds,
        .color = .from(color.withAlpha(color.a * self.opacity)),
        .uv = tile.uv,
        .transform = self.currentTransform(),
        .clip = self.currentClip(),
        .order = try self.place(gpa, bounds) orelse return,
        .texture = tile.texture,
    });
}

pub const PathFill = struct {
    color: Color,
    rule: Path.FillRule = .nonzero,
};

pub const PathStroke = struct {
    color: Color,
    style: stroke.Style = .{},
};

/// Fills `path`, in local coordinates, with a solid color.
pub fn fillPath(self: *Scene, gpa: std.mem.Allocator, atlas: Atlas, path: *const Path, opts: PathFill) !void {
    try self.addPath(gpa, atlas, path, .{ .fill = opts.rule }, opts.color);
}

/// Strokes `path`, in local coordinates; the width scales with the transform.
pub fn strokePath(self: *Scene, gpa: std.mem.Allocator, atlas: Atlas, path: *const Path, opts: PathStroke) !void {
    try self.addPath(gpa, atlas, path, .{ .stroke = opts.style }, opts.color);
}

const PathStyle = union(enum) {
    fill: Path.FillRule,
    stroke: stroke.Style,
};

// Paths rasterize to coverage masks in device pixels, cached in the mono atlas by shape, style,
// transform and position within a sixteenth of a pixel, and draw as mono sprites.
fn addPath(self: *Scene, gpa: std.mem.Allocator, atlas: Atlas, path: *const Path, style: PathStyle, color: Color) !void {
    try self.ensureRoots(gpa);
    if (path.verbs.items.len == 0) return;
    const ops = [_]MaskOp{.{ .path = path, .style = style }};
    try self.addPathMask(gpa, atlas, &ops, .identity, color);
}

/// An icon: path parts in a `view` × `view` box, in one color with round caps and joins, as
/// SVG icons draw with `currentColor`. A cut part erases what the parts before it covered,
/// as a mask does.
pub const Icon = struct {
    view: f32 = 24,
    parts: []const Part,

    pub const Part = struct {
        /// SVG path data.
        d: []const u8,
        fill: bool = false,
        /// Stroke width in view units; 0 for none.
        stroke: f32 = 0,
        cut: bool = false,
    };
};

/// Draws `icon` scaled to `bounds`.
pub fn addIcon(self: *Scene, gpa: std.mem.Allocator, atlas: Atlas, icon: *const Icon, bounds: p.Bounds, color: Color) !void {
    try self.ensureRoots(gpa);
    if (bounds.w <= 0 or bounds.h <= 0) return;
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
        if (part.stroke > 0) try ops.append(arena, .{ .path = path, .style = .{ .stroke = .{ .width = part.stroke, .cap = .round, .join = .round } }, .cut = part.cut });
    }
    const local = Transform.translate(bounds.x, bounds.y).mul(.scale(bounds.w / icon.view, bounds.h / icon.view));
    try self.addPathMask(gpa, atlas, ops.items, local, color);
}

/// A parsed SVG image; see `svg.parseDocument`.
pub const Svg = svg.Document;

/// Draws `doc` fitted into `bounds`.
pub fn addSvg(self: *Scene, gpa: std.mem.Allocator, atlas: Atlas, doc: *const Svg, bounds: p.Bounds) !void {
    try self.addSvgTiles(gpa, atlas, doc, bounds, bounds);
}

/// Draws `doc` fitted into `tile`, repeated across and down by the tile's size to cover
/// `area`, as a repeating background image. Shapes painted one after another in the same
/// color draw as one mask.
pub fn addSvgTiles(self: *Scene, gpa: std.mem.Allocator, atlas: Atlas, doc: *const Svg, tile: p.Bounds, area: p.Bounds) !void {
    try self.ensureRoots(gpa);
    if (tile.w <= 0 or tile.h <= 0 or area.w <= 0 or area.h <= 0) return;
    if (doc.view[2] <= 0 or doc.view[3] <= 0) return;
    var arena_state: std.heap.ArenaAllocator = .init(gpa);
    defer arena_state.deinit();
    const arena = arena_state.allocator();

    const Group = struct { ops: []const MaskOp, color: Color };
    var groups: std.ArrayList(Group) = .empty;
    var ops: std.ArrayList(MaskOp) = .empty;
    var color: ?Color = null;
    for (doc.parts) |part| {
        const path = try arena.create(Path);
        path.* = .{};
        svg.parse(arena, part.d, path) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            error.InvalidPath => continue,
        };
        const paints = [2]struct { c: ?Color, style: PathStyle }{
            .{ .c = part.fill, .style = .{ .fill = part.rule } },
            .{ .c = part.stroke, .style = .{ .stroke = part.style } },
        };
        for (paints) |k| {
            const c = k.c orelse continue;
            if (c.a <= 0) continue;
            if (color) |prev| if (!prev.eql8(c)) {
                try groups.append(arena, .{ .ops = try ops.toOwnedSlice(arena), .color = prev });
            };
            try ops.append(arena, .{ .path = path, .style = k.style });
            color = c;
        }
    }
    if (color) |c| try groups.append(arena, .{ .ops = ops.items, .color = c });

    // Fitted and centered in the tile, as preserveAspectRatio's default.
    const k = @min(tile.w / doc.view[2], tile.h / doc.view[3]);
    const fit = Transform.translate((tile.w - doc.view[2] * k) / 2, (tile.h - doc.view[3] * k) / 2)
        .mul(.scale(k, k)).mul(.translate(-doc.view[0], -doc.view[1]));
    // The first tile at or before the area's top left, then every tile that reaches into it.
    const x0 = tile.x + @floor((area.x - tile.x) / tile.w) * tile.w;
    const y0 = tile.y + @floor((area.y - tile.y) / tile.h) * tile.h;
    var y = y0;
    while (y < area.y + area.h) : (y += tile.h) {
        var x = x0;
        while (x < area.x + area.w) : (x += tile.w) {
            const local = Transform.translate(x, y).mul(fit);
            for (groups.items) |g| try self.addPathMask(gpa, atlas, g.ops, local, g.color);
        }
    }
}

const MaskOp = struct {
    path: *const Path,
    style: PathStyle,
    cut: bool = false,
};

fn addPathMask(self: *Scene, gpa: std.mem.Allocator, atlas: Atlas, ops: []const MaskOp, local: Transform, color: Color) !void {
    const t = Transform.scale(self.scale, self.scale).mul(self.transforms.items[self.currentTransform()]).mul(local);
    const ix = @floor(t.tx);
    const iy = @floor(t.ty);
    var m = t;
    m.tx = @round((t.tx - ix) * 16) / 16;
    m.ty = @round((t.ty - iy) * 16) / 16;
    const key: Atlas.Key = .{ .kind = .mono, .id = maskKey(ops, m) };
    const tile = atlas.get(key) orelse try rasterizeMask(gpa, atlas, key, ops, m) orelse return;
    const s = self.scale;
    const bounds: p.Bounds = .{
        .x = (ix + @as(f32, @floatFromInt(tile.origin[0]))) / s,
        .y = (iy + @as(f32, @floatFromInt(tile.origin[1]))) / s,
        .w = @as(f32, @floatFromInt(tile.size[0])) / s,
        .h = @as(f32, @floatFromInt(tile.size[1])) / s,
    };
    try self.addMaskAt(gpa, bounds, tile, color);
}

/// Where local (0, 0) lands in device pixels, when the current transform is a translation.
pub fn deviceOrigin(self: *Scene) ?[2]f32 {
    if (self.transforms.items.len == 0) return .{ 0, 0 };
    const t = self.transforms.items[self.currentTransform()];
    if (!t.isTranslation()) return null;
    return .{ t.tx * self.scale, t.ty * self.scale };
}

/// A mono tile drawn pixel for pixel with its origin at whole device pixel `at`, as glyphs are.
pub fn addMask(self: *Scene, gpa: std.mem.Allocator, at: [2]f32, tile: Atlas.Tile, color: Color) !void {
    try self.ensureRoots(gpa);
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
pub fn addColorMask(self: *Scene, gpa: std.mem.Allocator, at: [2]f32, tile: Atlas.Tile, opacity: f32) !void {
    std.debug.assert(tile.kind == .poly);
    try self.ensureRoots(gpa);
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
        .clip = clip,
        .order = try self.placeScreen(gpa, bounds, clip) orelse return,
        .texture = tile.texture,
    });
}

fn addMaskAt(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds, tile: Atlas.Tile, color: Color) !void {
    const clip = self.currentClip();
    try self.mono_sprites.append(gpa, .{
        .bounds = bounds,
        .color = .from(color.withAlpha(color.a * self.opacity)),
        .uv = tile.uv,
        .transform = 0,
        .clip = clip,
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
fn outlineOf(gpa: std.mem.Allocator, op: MaskOp, m: Transform, tolerance: f32, lines: *Path.Polylines) !Path.FillRule {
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
fn rasterizeMask(gpa: std.mem.Allocator, atlas: Atlas, key: Atlas.Key, ops: []const MaskOp, m: Transform) !?Atlas.Tile {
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
    const b = bounds orelse return null;
    const x0 = @floor(b[0]);
    const y0 = @floor(b[1]);
    const fw = @ceil(b[2]) - x0;
    const fh = @ceil(b[3]) - y0;
    if (!(fw >= 1 and fh >= 1 and fw <= max_path_size and fh <= max_path_size)) return null;
    const w: u32 = @intFromFloat(fw);
    const h: u32 = @intFromFloat(fh);
    const mask = try gpa.alloc(u8, w * h);
    defer gpa.free(mask);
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
    return atlas.insert(key, .{ .width = w, .height = h, .pixels = mask, .origin = .{ @intFromFloat(x0), @intFromFloat(y0) } }) catch |err| switch (err) {
        error.AtlasFull => null,
        else => |e| e,
    };
}

pub const ImageOptions = struct {
    corner_radii: p.Corners = .{},
    opacity: f32 = 1,
    grayscale: bool = false,
};

/// The image in `tile` stretched over `bounds`.
pub fn addPolySprite(self: *Scene, gpa: std.mem.Allocator, bounds: p.Bounds, tile: Atlas.Tile, opts: ImageOptions) !void {
    std.debug.assert(tile.kind == .poly);
    try self.ensureRoots(gpa);
    try self.poly_sprites.append(gpa, .{
        .bounds = bounds,
        .corner_radii = opts.corner_radii.fit(bounds.w, bounds.h),
        .uv = tile.uv,
        .opacity = opts.opacity * self.opacity,
        .grayscale = @intFromBool(opts.grayscale),
        .transform = self.currentTransform(),
        .clip = self.currentClip(),
        .order = try self.place(gpa, bounds) orelse return,
        .texture = tile.texture,
    });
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

fn items(self: *Scene, comptime kind: Kind) []Item(kind) {
    return switch (kind) {
        .shadow => self.shadows.items,
        .quad => self.quads.items,
        .mono_sprite => self.mono_sprites.items,
        .poly_sprite => self.poly_sprites.items,
    };
}

/// Sorts primitives by draw order and groups them into batches. Call once after the last add.
pub fn finish(self: *Scene, gpa: std.mem.Allocator) !void {
    inline for (kinds) |kind| std.mem.sortUnstable(Item(kind), self.items(kind), {}, less(Item(kind)));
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
