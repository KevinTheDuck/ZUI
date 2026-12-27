//! Draws scenes into windows and textures with the platform's GPU backend.

const std = @import("std");
const Color = @import("core").Color;
const trace = @import("trace");
const scene_mod = @import("scene");
const Scene = scene_mod.Scene;
const Window = @import("platform").Window;
const Atlas = @import("Atlas.zig");
const Surfaces = @import("Surfaces.zig");
const root = @import("root.zig");
const told = @import("frame.zig");
const Output = root.Output;
pub const Device = root.Device;

const Renderer = @This();
const ids = Scene.texture_ids;

device: *Device,
/// Whether `deinit` destroys `device`: one `init` made for this renderer alone.
owns_device: bool,
out: Output,
/// The atlas pages the last frame drew from, held so other windows' glyphs cannot take them.
held: Atlas.Pages = 0,
frame: Target = .{},
frame_last_used: u64 = 0,
frozen: Target = .{},
frozen_last_used: u64 = 0,
frame_index: u64 = 0,
/// How long the last frame waited for the window's next image and to hand it back.
waited_ns: u64 = 0,
pool: TargetPool = .{},
/// Depth buffers, one for all layers of a size.
depths: TargetPool = .{},
surfaces: Surfaces = .{},
layer_slots: std.ArrayList(?usize) = .empty,
blur_slots: std.ArrayList([2]?usize) = .empty,

const target_evict_frames: u64 = 60;
const max_unused_bytes: u64 = 64 * 1024 * 1024;

const PoolEntry = struct {
    w: u32 = 0,
    h: u32 = 0,
    in_use: bool = false,
    last_used: u64 = 0,
    texture: ?Texture = null,
};

const TargetPool = struct {
    entries: std.ArrayList(PoolEntry) = .empty,

    fn beginFrame(self: *TargetPool) void {
        for (self.entries.items) |*e| e.in_use = false;
    }

    fn pickSlot(self: *TargetPool, gpa: std.mem.Allocator, w: u32, h: u32, frame: u64) error{OutOfMemory}!struct { idx: usize, reused: bool } {
        for (self.entries.items, 0..) |*e, i| {
            if (!e.in_use and e.w == w and e.h == h and e.w > 0) {
                e.in_use = true;
                e.last_used = frame;
                return .{ .idx = i, .reused = true };
            }
        }
        for (self.entries.items, 0..) |*e, i| {
            if (!e.in_use and e.w == 0) {
                e.* = .{ .w = w, .h = h, .in_use = true, .last_used = frame, .texture = null };
                return .{ .idx = i, .reused = false };
            }
        }
        const idx = self.entries.items.len;
        try self.entries.append(gpa, .{ .w = w, .h = h, .in_use = true, .last_used = frame, .texture = null });
        return .{ .idx = idx, .reused = false };
    }

    fn nextVictim(self: *const TargetPool, frame: u64) ?usize {
        var unused_bytes: u64 = 0;
        var oldest_idx: ?usize = null;
        var oldest_frame: u64 = std.math.maxInt(u64);
        for (self.entries.items, 0..) |e, i| {
            if (e.in_use or e.w == 0) continue;
            if (frame -| e.last_used >= target_evict_frames) return i;
            unused_bytes += @as(u64, e.w) * @as(u64, e.h) * 4;
            if (e.last_used < oldest_frame) {
                oldest_frame = e.last_used;
                oldest_idx = i;
            }
        }
        if (unused_bytes > max_unused_bytes) return oldest_idx;
        return null;
    }
};

pub const Error = Device.Error;

const Globals = told.Globals;
const Texture = Device.Texture;

/// Larger blurs run on a downsampled copy, so kernels stay under 25 taps a side.
const max_sigma = 8.0;
/// The largest offscreen target on a side, in pixels.
const max_target = 16384;

/// A renderer that presents to `window`, on a device of its own.
pub fn init(gpa: std.mem.Allocator, window: Window, opts: Device.Options) Error!Renderer {
    const device = try Device.create(gpa, opts);
    errdefer device.destroy();
    var self = try initShared(device, window);
    self.owns_device = true;
    return self;
}

/// A renderer without a window, for `snapshot` and `render`, on a device of its own.
pub fn initHeadless(gpa: std.mem.Allocator, opts: Device.Options) Error!Renderer {
    const device = try Device.create(gpa, opts);
    errdefer device.destroy();
    var self = try initShared(device, null);
    self.owns_device = true;
    return self;
}

/// A renderer drawing with `device`, which other renderers may share: to `window`, or
/// offscreen without one. Deinit it before destroying the device.
pub fn initShared(device: *Device, window: ?Window) Error!Renderer {
    return .{ .device = device, .owns_device = false, .out = try .init(device, window) };
}

pub fn deinit(self: *Renderer) void {
    const device = self.device;
    self.out.wait();
    self.frame.release(device);
    self.frozen.release(device);
    for ([_]*TargetPool{ &self.pool, &self.depths }) |pool| {
        for (pool.entries.items) |e| if (e.texture) |t| device.release(t);
        pool.entries.deinit(device.gpa);
    }
    self.surfaces.deinit(device.gpa, device);
    self.layer_slots.deinit(device.gpa);
    self.blur_slots.deinit(device.gpa);
    self.releaseHeld();
    self.out.deinit();
    if (self.owns_device) device.destroy();
}

fn releaseHeld(self: *Renderer) void {
    if (self.held != 0) {
        self.device.atlas_pages.hold(self.held, 0);
        self.held = 0;
    }
}

pub fn driverName(self: *const Renderer) [*:0]const u8 {
    return self.device.driverName();
}

pub fn deviceName(self: *const Renderer) [*:0]const u8 {
    return self.device.deviceName();
}

/// True on a CPU rasterizer (lavapipe, SwiftShader, WARP). Build scenes with
/// `reduced_effects` set then: layers draw inline and backdrop blur is skipped.
pub fn isSoftware(self: *const Renderer) bool {
    return self.device.isSoftware();
}

/// The sprite atlas, shared by every renderer on the device. Releases this renderer's
/// previous-frame page holds so building the next frame can evict its own stale pages
/// without disturbing pages held by other windows.
pub fn atlas(self: *Renderer) scene_mod.Atlas {
    self.releaseHeld();
    return self.device.atlas();
}

fn hasRootBackdrop(scene: *const Scene) bool {
    for (scene.backdrops.items) |bd| if (bd.layer == 0) return true;
    return false;
}

/// Draws a finished scene to the window at `scene.scale` and presents it; false when the window
/// has no room to draw in.
pub fn draw(self: *Renderer, scene: *const Scene, clear: Color) Error!bool {
    if (self.device.isLost()) return error.GpuDevice;
    var frame = try self.out.begin();
    errdefer frame.cancel();
    const screen = try frame.screen();
    self.waited_ns = frame.waited_ns;
    const z = trace.zone(@src(), "encode");
    defer z.end();
    const on = screen orelse {
        frame.cancel();
        return false;
    };
    if (hasRootBackdrop(scene)) {
        try self.frame.ensure(&self.out, on.size[0], on.size[1]);
        self.frame_last_used = self.frame_index + 1;
        try self.encode(&frame, scene, &self.frame, clear, true);
        frame.show(self.frame.texture.?, on.texture, on.size);
    } else {
        const window: Target = .{ .texture = on.texture, .w = on.size[0], .h = on.size[1] };
        try self.encode(&frame, scene, &window, clear, true);
    }
    try frame.submit();
    self.waited_ns = frame.waited_ns;
    return true;
}

/// Whether the window may go on showing its last frame instead of `scene`, which draws the same:
/// not when the atlas has tiles to upload. Holds the scene's pages, as drawing it does.
pub fn repeat(self: *Renderer, scene: *const Scene) bool {
    if (self.device.isLost() or self.device.atlas_pages.uploads.items.len > 0) return false;
    self.endFrame(scene);
    self.waited_ns = 0;
    return true;
}

fn endFrame(self: *Renderer, scene: *const Scene) void {
    const used = atlasPages(scene);
    self.device.atlas_pages.hold(self.held, used);
    self.held = used;
    self.device.atlas_pages.endFrame();
}

/// Renders `scene`, `size` device pixels, into the frame `Scene.addFrozenFrame` draws, as
/// for the theme reveal: the window's frame before a change, kept while the next grows over
/// it. Drawn offscreen first, as the scene may show the frozen frame itself.
pub fn freeze(self: *Renderer, scene: *const Scene, size: [2]u32, clear: Color) Error!void {
    try self.offscreen(scene, size, clear, true);
}

/// Renders `scene`, `size` device pixels, offscreen and keeps nothing: a frame drawn as a
/// window would draw it, atlas uploads and all, for headless runs that time frames.
pub fn render(self: *Renderer, scene: *const Scene, size: [2]u32, clear: Color) Error!void {
    try self.offscreen(scene, size, clear, false);
}

fn offscreen(self: *Renderer, scene: *const Scene, size: [2]u32, clear: Color, keep: bool) Error!void {
    if (size[0] == 0 or size[1] == 0) return;
    var frame = try self.out.begin();
    errdefer frame.cancel();
    try self.frame.ensure(&self.out, size[0], size[1]);
    self.frame_last_used = self.frame_index + 1;
    try self.encode(&frame, scene, &self.frame, clear, !keep);
    if (keep) {
        try self.frozen.ensure(&self.out, size[0], size[1]);
        self.frozen_last_used = self.frame_index + 1;
        try frame.copy(self.frame.texture.?, .{ 0, 0 }, self.frozen.texture.?, size);
    }
    try frame.submit();
}

/// Renders a finished scene offscreen and returns its pixels as straight RGBA8, row-major.
pub fn snapshot(self: *Renderer, gpa: std.mem.Allocator, scene: *const Scene, size: [2]u32, clear: Color) Error![]u8 {
    const pixels = try self.read(gpa, scene, size, clear);
    unpremultiply(pixels);
    return pixels;
}

/// As `snapshot`, with colors multiplied by their alpha, as windows take them.
pub fn read(self: *Renderer, gpa: std.mem.Allocator, scene: *const Scene, size: [2]u32, clear: Color) Error![]u8 {
    if (size[0] == 0 or size[1] == 0) return gpa.alloc(u8, 0);
    const bytes = std.math.cast(u32, std.math.mul(u64, @as(u64, size[0]) * size[1], 4) catch return error.Buffer) orelse return error.Buffer;
    const pixels = try gpa.alloc(u8, bytes);
    errdefer gpa.free(pixels);
    var frame = try self.out.begin();
    errdefer frame.cancel();
    try self.frame.ensure(&self.out, size[0], size[1]);
    self.frame_last_used = self.frame_index + 1;
    try self.encode(&frame, scene, &self.frame, clear, true);
    try frame.read(self.frame.texture.?, size, pixels);
    return pixels;
}

fn unpremultiply(pixels: []u8) void {
    var i: usize = 0;
    while (i < pixels.len) : (i += 4) {
        const a = pixels[i + 3];
        if (a == 0 or a == 255) continue;
        for (pixels[i..][0..3]) |*ch| ch.* = @intCast(@min(255, (@as(u32, ch.*) * 255 + a / 2) / a));
    }
}

fn acquireTarget(self: *Renderer, w: u32, h: u32) Error!usize {
    const picked = try self.pool.pickSlot(self.device.gpa, w, h, self.frame_index);
    const entry = &self.pool.entries.items[picked.idx];
    if (!picked.reused or entry.texture == null) {
        entry.texture = self.out.texture(.target, w, h) catch |err| {
            entry.* = .{};
            return err;
        };
    }
    return picked.idx;
}

/// A depth buffer for one layer, free for the next as soon as it is drawn.
fn depthBuffer(self: *Renderer, w: u32, h: u32) Error!Texture {
    const picked = try self.depths.pickSlot(self.device.gpa, w, h, self.frame_index);
    const entry = &self.depths.entries.items[picked.idx];
    entry.in_use = false;
    if (entry.texture == null) entry.texture = self.out.texture(.depth, w, h) catch |err| {
        entry.* = .{};
        return err;
    };
    return entry.texture.?;
}

fn evictUnusedTargets(self: *Renderer) void {
    for ([_]*TargetPool{ &self.pool, &self.depths }) |pool| while (pool.nextVictim(self.frame_index)) |i| {
        if (pool.entries.items[i].texture) |t| self.device.release(t);
        pool.entries.items[i] = .{};
    };
    self.surfaces.evict(self.device, self.frame_index);
    if (self.frame.texture != null and self.frame_index -| self.frame_last_used >= target_evict_frames) {
        self.frame.release(self.device);
    }
    if (self.frozen.texture != null and self.frame_index -| self.frozen_last_used >= target_evict_frames) {
        self.frozen.release(self.device);
    }
}

/// Renders the scene into `root_target`, layers first. Unless `fresh`, its surfaces show what
/// they last did: what fills them may be gone since the scene was built.
fn encode(self: *Renderer, frame: *Output.Frame, scene: *const Scene, root_target: *const Target, clear: Color, fresh: bool) Error!void {
    const scale = scene.scale;
    try frame.upload(scene);
    if (self.device.isLost()) return error.GpuDevice;
    self.frame_index += 1;
    if (fresh) try self.surfaces.fill(self.device, frame, scene.surfaces.items, scale, self.frame_index);
    self.pool.beginFrame();
    const layers = scene.layers.items;
    try self.layer_slots.resize(self.device.gpa, layers.len);
    @memset(self.layer_slots.items, null);
    try self.blur_slots.resize(self.device.gpa, scene.backdrops.items.len);
    @memset(self.blur_slots.items, .{ null, null });
    // A nested layer always has a higher index than its parent, so this draws children first.
    var l = layers.len;
    while (l > 1) {
        l -= 1;
        const b = layers[l].bounds;
        // One larger than any texture has no bounds to speak of: nothing said what it covers.
        const fw = @round(b.w * scale);
        const fh = @round(b.h * scale);
        if (!(fw >= 1 and fh >= 1 and fw <= max_target and fh <= max_target)) continue;
        const w: u32 = @intFromFloat(fw);
        const h: u32 = @intFromFloat(fh);
        const slot = try self.acquireTarget(w, h);
        self.layer_slots.items[l] = slot;
        const tgt: Target = .{ .texture = self.pool.entries.items[slot].texture, .w = w, .h = h };
        try self.renderLayer(frame, scene, @intCast(l), &tgt, .{ b.x, b.y }, .transparent, scale);
    }
    try self.renderLayer(frame, scene, 0, root_target, .{ 0, 0 }, clear, scale);
    self.evictUnusedTargets();
    self.endFrame(scene);
}

/// The atlas pages `scene` draws from.
fn atlasPages(scene: *const Scene) Atlas.Pages {
    var pages: Atlas.Pages = 0;
    for (scene.batches.items) |batch| {
        if (batch.kind != .mono_sprite and batch.kind != .poly_sprite) continue;
        const id = batch.texture;
        if (id == ids.frozen or id & (ids.layer | ids.backdrop | ids.surface) != 0) continue;
        pages |= @as(Atlas.Pages, 1) << @intCast(id);
    }
    return pages;
}

/// What a pass starts from: one color everywhere, over all of the scene up to order `order`.
const Fill = struct {
    color: Color,
    order: u32 = 0,
    /// Whether it is left to its cover. GPUs clear to black or nothing at no cost, but one
    /// cleared to another color pays for it wherever something else is drawn.
    drawn: bool = false,
};

/// The topmost of the covers from order `from` to before `to` that hides all of `target`.
fn backgroundOf(scene: *const Scene, target: *const Target, origin: [2]f32, from: u64, to: u64) ?Fill {
    const x = @round(origin[0] * scene.scale);
    const y = @round(origin[1] * scene.scale);
    const w: f32 = @floatFromInt(target.w);
    const h: f32 = @floatFromInt(target.h);
    var over: f32 = 0;
    for (scene.covers.items) |v| {
        if (v.order >= to) continue;
        if (v.order < from) return null;
        const r = v.rect;
        if (r[0] <= x and r[1] <= y and r[2] >= x + w and r[3] >= y + h)
            return .{ .color = .{ .r = v.color.r, .g = v.color.g, .b = v.color.b, .a = 1 }, .order = v.order, .drawn = over > w * h / 4 };
        over += (r[2] - r[0]) * (r[3] - r[1]);
    }
    return null;
}

/// Whether `batch` shows the blurred picture of what is under it, which ends the pass drawing that.
fn isBackdrop(batch: Scene.Batch) bool {
    return batch.kind == .poly_sprite and batch.texture != ids.frozen and batch.texture & ids.layer == 0 and batch.texture & ids.backdrop != 0;
}

/// The order of the next backdrop of `layer` in `batches`, or null after the last.
fn nextBackdrop(scene: *const Scene, batches: []const Scene.Batch, layer: u32) ?u32 {
    for (batches) |b| if (b.layer == layer and isBackdrop(b)) return scene.poly_sprites.items[b.start].order;
    return null;
}

/// Draws the covers of one pass, those from order `from` to before `to`: front to back, then
/// back to front those before `drawn`, the first order with anything else to draw.
fn drawCovers(pass: Output.Pass, scene: *const Scene, globals: *Globals, from: u64, to: u64, drawn: u64) void {
    const covers = scene.cover_parts.items;
    const start = std.sort.partitionPoint(scene_mod.Cover, covers, to, notBefore);
    const end = std.sort.partitionPoint(scene_mod.Cover, covers, from, notBefore);
    const bare = @max(start, std.sort.partitionPoint(scene_mod.Cover, covers[0..end], drawn + 1, notBefore));
    if (bare > start) {
        globals.first_instance = @intCast(start);
        pass.covers(globals, @intCast(bare - start), false);
    }
    if (end > bare) {
        globals.first_instance = @as(u32, @intCast(end - 1)) | 1 << 31;
        pass.covers(globals, @intCast(end - bare), true);
    }
}

fn notBefore(order: u64, cover: scene_mod.Cover) bool {
    return cover.order >= order;
}

fn renderLayer(self: *Renderer, frame: *Output.Frame, scene: *const Scene, layer: u32, target: *const Target, origin: [2]f32, clear: Color, scale: f32) Error!void {
    var from = @as(u64, layer) << Scene.layer_shift;
    const last = from + (1 << Scene.layer_shift);
    var next: ?u32 = nextBackdrop(scene, scene.batches.items, layer);
    const fill = backgroundOf(scene, target, origin, from, next orelse last) orelse Fill{ .color = clear };
    const depth = try self.depthBuffer(target.w, target.h);
    var pass = try frame.pass(target.texture.?, depth, if (fill.drawn) .transparent else fill.color, next != null);
    // SV_InstanceID ignores a draw's first instance on D3D12, so the batch offset is a uniform.
    var globals: Globals = .{ .viewport = .{ @floatFromInt(target.w), @floatFromInt(target.h) }, .scale = scale, .origin = origin, .hidden = -1 };
    if (fill.order > 0) {
        from = @as(u64, fill.order) + @intFromBool(!fill.drawn);
        globals.hidden = @floatFromInt((from - 1) & ((1 << Scene.layer_shift) - 1));
    }
    const drawn = scene.lowestDrawn(layer);
    drawCovers(pass, scene, &globals, from, next orelse last, drawn);
    for (scene.batches.items, 1..) |batch, after| {
        if (batch.layer != layer) continue;
        if (isBackdrop(batch)) {
            pass.end();
            try self.blurBackdrop(frame, scene, batch.texture & ~ids.backdrop, target, origin, scale);
            from = next.?;
            next = nextBackdrop(scene, scene.batches.items[after..], layer);
            pass = try frame.pass(target.texture.?, depth, null, next != null);
            drawCovers(pass, scene, &globals, from, next orelse last, drawn);
        }
        if (batch.kind == .poly_sprite and batch.texture == ids.frozen) self.frozen_last_used = self.frame_index + 1;
        const sprites: ?Texture = switch (batch.kind) {
            .shadow, .quad => null,
            .mono_sprite, .poly_sprite => self.resolve(scene, batch.texture) orelse continue,
        };
        const sharp = sprites != null and if (surfaceIn(scene, batch.texture)) |s| !s.smooth else false;
        globals.first_instance = batch.start;
        pass.batch(batch.kind, &globals, batch.count, sprites, if (sharp) .sharp else .smooth);
    }
    pass.end();
}

fn surfaceIn(scene: *const Scene, id: u32) ?*const scene_mod.Surface {
    if (id & (ids.layer | ids.backdrop) != 0 or id & ids.surface == 0) return null;
    return &scene.surfaces.items[id & ~ids.surface];
}

fn resolve(self: *const Renderer, scene: *const Scene, id: u32) ?Texture {
    if (id == ids.frozen) return self.frozen.texture;
    if (id & ids.layer != 0) {
        const slot = self.layer_slots.items[id & ~ids.layer] orelse return null;
        return self.pool.entries.items[slot].texture;
    }
    if (id & ids.backdrop != 0) {
        const slot = self.blur_slots.items[id & ~ids.backdrop][0] orelse return null;
        return self.pool.entries.items[slot].texture;
    }
    if (surfaceIn(scene, id)) |s| return self.surfaces.texture(s.id);
    return self.device.atlas_pages.texture(id);
}

/// Blurs the backdrop region of `source` into `blur_slots[index][0]`.
fn blurBackdrop(self: *Renderer, frame: *Output.Frame, scene: *const Scene, index: u32, source: *const Target, origin: [2]f32, scale: f32) Error!void {
    const bd = scene.backdrops.items[index];
    const x0 = edge((bd.region.x - origin[0]) * scale, source.w);
    const y0 = edge((bd.region.y - origin[1]) * scale, source.h);
    const x1 = edge((bd.region.x + bd.region.w - origin[0]) * scale, source.w);
    const y1 = edge((bd.region.y + bd.region.h - origin[1]) * scale, source.h);
    var w = x1 - x0;
    var h = y1 - y0;
    var sigma = if (bd.sigma * scale > 0) bd.sigma * scale else 0;
    const pair = &self.blur_slots.items[index];
    if (w == 0 or h == 0) {
        const slot0 = try self.acquireTarget(1, 1);
        pair[0] = slot0;
        const tex0 = self.pool.entries.items[slot0].texture.?;
        (try frame.pass(tex0, null, .transparent, false)).end();
        return;
    }
    const full = [2]u32{ w, h };
    while (sigma > max_sigma and w > 2 and h > 2) {
        w = (w + 1) / 2;
        h = (h + 1) / 2;
        sigma /= 2;
    }
    // A strip too thin to halve further: the shader takes no more samples than this.
    sigma = @min(sigma, 4 * max_sigma);
    const slot0 = try self.acquireTarget(w, h);
    const slot1 = try self.acquireTarget(w, h);
    pair.* = .{ slot0, slot1 };
    const tex = [2]Texture{
        self.pool.entries.items[slot0].texture.?,
        self.pool.entries.items[slot1].texture.?,
    };
    if (w == full[0] and h == full[1]) {
        try frame.copy(source.texture.?, .{ x0, y0 }, tex[0], full);
    } else {
        frame.stretch(source.texture.?, .{ x0, y0 }, full, tex[0], .{ w, h });
    }
    if (sigma < 0.3) return;
    try frame.blur(tex[0], tex[1], .{ 1 / @as(f32, @floatFromInt(w)), 0 }, sigma);
    try frame.blur(tex[1], tex[0], .{ 0, 1 / @as(f32, @floatFromInt(h)) }, sigma);
}

fn edge(v: f32, limit: u32) u32 {
    return @intFromFloat(std.math.clamp(@round(v), 0, @as(f32, @floatFromInt(limit))));
}

/// A texture the renderer draws into and samples.
const Target = struct {
    texture: ?Texture = null,
    w: u32 = 0,
    h: u32 = 0,

    fn ensure(self: *Target, out: *Output, w: u32, h: u32) Error!void {
        if (self.texture != null and self.w == w and self.h == h) return;
        self.release(out.device);
        self.* = .{ .texture = try out.texture(.target, w, h), .w = w, .h = h };
    }

    fn release(self: *Target, device: *Device) void {
        if (self.texture) |t| device.release(t);
        self.* = .{};
    }
};

test "hasRootBackdrop distinguishes layer-0 backdrops from nested-layer backdrops" {
    const gpa = std.testing.allocator;
    var sc: Scene = .{};
    defer sc.deinit(gpa);
    const b: scene_mod.Bounds = .{ .x = 0, .y = 0, .w = 40, .h = 40 };
    try sc.pushLayer(gpa, b, 0.5);
    try sc.addBackdropBlur(gpa, b, .{}, 6);
    try sc.popLayer(gpa);
    try std.testing.expect(!hasRootBackdrop(&sc));

    try sc.addBackdropBlur(gpa, b, .{}, 6);
    try std.testing.expect(hasRootBackdrop(&sc));
}

test "target pool reuses exact sizes across frames and evicts stale or over-budget targets" {
    const gpa = std.testing.allocator;
    var pool: TargetPool = .{};
    defer pool.entries.deinit(gpa);

    pool.beginFrame();
    const s0 = try pool.pickSlot(gpa, 100, 100, 1);
    try std.testing.expect(!s0.reused);
    const s1 = try pool.pickSlot(gpa, 100, 100, 1);
    try std.testing.expect(!s1.reused);
    try std.testing.expect(s0.idx != s1.idx);
    try std.testing.expectEqual(@as(?usize, null), pool.nextVictim(1));

    // Next frame: an idle slot of the exact size is reused.
    pool.beginFrame();
    const r0 = try pool.pickSlot(gpa, 100, 100, 2);
    try std.testing.expect(r0.reused);
    try std.testing.expectEqual(s0.idx, r0.idx);
    try std.testing.expectEqual(@as(?usize, null), pool.nextVictim(2));

    // Slot 1 goes stale after `target_evict_frames`.
    try std.testing.expectEqual(@as(?usize, s1.idx), pool.nextVictim(1 + target_evict_frames));
    pool.entries.items[s1.idx] = .{};
    try std.testing.expectEqual(@as(?usize, null), pool.nextVictim(1 + target_evict_frames));

    // Over-budget unused targets evict the oldest unused slot first.
    pool.beginFrame();
    const big1 = try pool.pickSlot(gpa, 4096, 4096, 10);
    pool.beginFrame();
    const big2 = try pool.pickSlot(gpa, 4096, 2048, 11);
    try std.testing.expect(big1.idx != big2.idx);
    pool.beginFrame();
    try std.testing.expectEqual(@as(?usize, r0.idx), pool.nextVictim(12));
    pool.entries.items[r0.idx] = .{};
    try std.testing.expectEqual(@as(?usize, big1.idx), pool.nextVictim(12));
}

test "per-side border colors render distinct edge colors" {
    const gpa = std.testing.allocator;
    var plat = @import("platform").Platform.init() catch return error.SkipZigTest;
    defer plat.deinit();
    var r = initHeadless(gpa, .{}) catch return error.SkipZigTest;
    defer r.deinit();
    var sc: Scene = .{};
    defer sc.deinit(gpa);
    try sc.addQuad(gpa, .{ .x = 0, .y = 0, .w = 40, .h = 40 }, .{
        .background = .black,
        .border_colors = .{ .hex("#ff0000"), .hex("#00ff00"), .hex("#0000ff"), .hex("#ffff00") },
        .border_widths = .all(4),
    });
    try sc.finish(gpa);
    const px = try r.snapshot(gpa, &sc, .{ 40, 40 }, .black);
    defer gpa.free(px);

    const pixel = struct {
        fn at(buf: []const u8, x: usize, y: usize) [3]u8 {
            const off = (y * 40 + x) * 4;
            return .{ buf[off], buf[off + 1], buf[off + 2] };
        }
    }.at;
    try std.testing.expectEqual([3]u8{ 255, 0, 0 }, pixel(px, 20, 1));
    try std.testing.expectEqual([3]u8{ 0, 255, 0 }, pixel(px, 38, 20));
    try std.testing.expectEqual([3]u8{ 0, 0, 255 }, pixel(px, 20, 38));
    try std.testing.expectEqual([3]u8{ 255, 255, 0 }, pixel(px, 1, 20));
    try std.testing.expectEqual([3]u8{ 0, 0, 0 }, pixel(px, 20, 20));
}

test "windows on one device share the atlas, and one window's glyphs cannot take a page another's last frame drew" {
    const gpa = std.testing.allocator;
    var plat = @import("platform").Platform.init() catch return error.SkipZigTest;
    defer plat.deinit();
    const device = Device.create(gpa, .{}) catch return error.SkipZigTest;
    defer device.destroy();
    var a = try initShared(device, null);
    defer a.deinit();
    var b = try initShared(device, null);
    defer b.deinit();
    if (@hasField(Output, "pipelines")) try std.testing.expectEqual(a.out.pipelines, b.out.pipelines);

    // A tile a page wide, so each insert takes a page of its own.
    const side = Atlas.page_size - 2;
    const pixels = try gpa.alloc(u8, side * side);
    defer gpa.free(pixels);
    @memset(pixels, 255);
    const bitmap: scene_mod.Atlas.Bitmap = .{ .width = side, .height = side, .pixels = pixels };
    const atlas_ = device.atlas();

    var sa: Scene = .{};
    defer sa.deinit(gpa);
    const tile = try atlas_.insert(.{ .kind = .mono, .id = 0 }, bitmap);
    try sa.addMonoSprite(gpa, .{ .x = 0, .y = 0, .w = 8, .h = 8 }, tile, .white);
    try sa.finish(gpa);
    try a.render(&sa, .{ 8, 8 }, .black);

    var empty: Scene = .{};
    defer empty.deinit(gpa);
    try empty.finish(gpa);
    for (0..3) |_| try b.render(&empty, .{ 8, 8 }, .black);

    // Every page is taken: the free ones were just drawn into, and window a holds the first.
    for (1..8) |i| _ = try atlas_.insert(.{ .kind = .mono, .id = i }, bitmap);
    try std.testing.expectError(error.AtlasFull, atlas_.insert(.{ .kind = .mono, .id = 8 }, bitmap));
    try std.testing.expect(atlas_.get(.{ .kind = .mono, .id = 0 }) != null);

    // Once window a draws without it, the page can go.
    try a.render(&empty, .{ 8, 8 }, .black);
    try b.render(&empty, .{ 8, 8 }, .black);
    _ = try atlas_.insert(.{ .kind = .mono, .id = 8 }, bitmap);
    try std.testing.expect(atlas_.get(.{ .kind = .mono, .id = 0 }) == null);
}

test "odd-sized mono tile followed by poly tile renders cleanly on any GPU" {
    const gpa = std.testing.allocator;
    var plat = @import("platform").Platform.init() catch return error.SkipZigTest;
    defer plat.deinit();
    var r = initHeadless(gpa, .{}) catch return error.SkipZigTest;
    defer r.deinit();

    const atlas_ = r.device.atlas();
    // 1x1 mono adds (1+2)^2 = 9 bytes; 3x3 mono adds (3+2)^2 = 25 bytes. Both leave staging
    // unaligned for RGBA8 unless Atlas pads offsets before queueing the poly upload.
    const mono1: [1]u8 = .{255};
    _ = try atlas_.insert(.{ .kind = .mono, .id = 1001 }, .{ .width = 1, .height = 1, .pixels = &mono1 });
    const poly1: [4]u8 = .{ 255, 255, 255, 255 };
    const t1 = try atlas_.insert(.{ .kind = .poly, .id = 1002 }, .{ .width = 1, .height = 1, .pixels = &poly1 });

    const mono3: [9]u8 = @splat(255);
    _ = try atlas_.insert(.{ .kind = .mono, .id = 1003 }, .{ .width = 3, .height = 3, .pixels = &mono3 });
    const poly2: [16]u8 = .{
        255, 0, 0, 255, 255, 0, 0, 255,
        255, 0, 0, 255, 255, 0, 0, 255,
    };
    const t2 = try atlas_.insert(.{ .kind = .poly, .id = 1004 }, .{ .width = 2, .height = 2, .pixels = &poly2 });

    var sc: Scene = .{};
    defer sc.deinit(gpa);
    try sc.addPolySprite(gpa, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, t1, .{});
    try sc.addPolySprite(gpa, .{ .x = 8, .y = 0, .w = 8, .h = 8 }, t2, .{});
    try sc.finish(gpa);

    const px = try r.snapshot(gpa, &sc, .{ 16, 8 }, .black);
    defer gpa.free(px);

    const pixel = struct {
        fn at(buf: []const u8, x: usize, y: usize) [4]u8 {
            const off = (y * 16 + x) * 4;
            return .{ buf[off], buf[off + 1], buf[off + 2], buf[off + 3] };
        }
    }.at;
    try std.testing.expectEqual([4]u8{ 255, 255, 255, 255 }, pixel(px, 0, 0));
    try std.testing.expectEqual([4]u8{ 255, 0, 0, 255 }, pixel(px, 12, 4));
}

test "single renderer can evict its own previous frame's full atlas pages on the next frame" {
    const gpa = std.testing.allocator;
    var plat = @import("platform").Platform.init() catch return error.SkipZigTest;
    defer plat.deinit();
    var r = initHeadless(gpa, .{}) catch return error.SkipZigTest;
    defer r.deinit();

    const side = Atlas.page_size - 2;
    const pixels = try gpa.alloc(u8, side * side);
    defer gpa.free(pixels);
    @memset(pixels, 255);
    const bitmap: scene_mod.Atlas.Bitmap = .{ .width = side, .height = side, .pixels = pixels };

    // Frame 1 fills all 8 mono pages and draws them.
    var s1: Scene = .{};
    defer s1.deinit(gpa);
    const a1 = r.atlas();
    for (0..8) |i| {
        const tile = try a1.insert(.{ .kind = .mono, .id = 2000 + i }, bitmap);
        try s1.addMonoSprite(gpa, .{ .x = 0, .y = 0, .w = 8, .h = 8 }, tile, .white);
    }
    try s1.finish(gpa);
    try r.render(&s1, .{ 8, 8 }, .black);

    // Frame 2 must be able to evict one of its own previous frame's pages instead of returning AtlasFull.
    const a2 = r.atlas();
    const next_tile = try a2.insert(.{ .kind = .mono, .id = 2008 }, bitmap);
    var s2: Scene = .{};
    defer s2.deinit(gpa);
    try s2.addMonoSprite(gpa, .{ .x = 0, .y = 0, .w = 8, .h = 8 }, next_tile, .white);
    try s2.finish(gpa);
    try r.render(&s2, .{ 8, 8 }, .black);
    try std.testing.expect(a2.get(.{ .kind = .mono, .id = 2008 }) != null);
}

test "skipping what covers hide changes no pixel" {
    const gpa = std.testing.allocator;
    var plat = @import("platform").Platform.init() catch return error.SkipZigTest;
    defer plat.deinit();
    var renderer = initHeadless(gpa, .{}) catch return error.SkipZigTest;
    defer renderer.deinit();
    // CPU rasterizers place slanted edges less finely.
    const near: u8 = if (renderer.isSoftware()) 8 else 2;
    var prng: std.Random.DefaultPrng = .init(7);
    const r = prng.random();
    // Large enough for covers to be cut to what shows of them.
    const size = [2]u32{ 960, 720 };
    var hidden: usize = 0;
    for ([_]f32{ 1, 1.25, 2 }) |scale| for (0..8) |round| {
        var sc: Scene = .{ .scale = scale, .view = .{ .x = 0, .y = 0, .w = 960 / scale, .h = 720 / scale } };
        defer sc.deinit(gpa);
        for (0..40) |i| {
            // Half of them on whole pixels, as layout leaves most boxes.
            const whole = r.boolean();
            const b: scene_mod.Bounds = .{ .x = spot(r, 760, whole, scale), .y = spot(r, 560, whole, scale), .w = 8 + spot(r, 700, whole, scale), .h = 8 + spot(r, 700, whole, scale) };
            const radii: scene_mod.Corners = if (r.boolean()) .all(r.float(f32) * 24) else .{};
            const clips = r.uintLessThan(u8, 4) == 0;
            if (clips) try sc.pushClip(gpa, b.outset(-4), radii);
            const turns = r.uintLessThan(u8, 4) == 0;
            if (turns) try sc.pushTransform(gpa, if (r.boolean()) .rotate(r.float(f32)) else .{ .a = -1, .d = 1.5 - r.float(f32), .tx = 300 / scale });
            const layered = r.uintLessThan(u8, 8) == 0;
            if (layered) try sc.pushLayer(gpa, b.outset(30), 0.7);
            const color: Color = .{ .r = r.float(f32), .g = r.float(f32), .b = r.float(f32), .a = switch (r.uintLessThan(u8, 6)) {
                0 => 0,
                1 => 0.5,
                else => 1,
            } };
            // At times over the whole window, hiding all before it.
            if (i == 20 and round % 2 == 0) try sc.addQuad(gpa, sc.view, .{ .background = color.withAlpha(1) });
            try sc.addShadow(gpa, .{ .bounds = b, .radii = radii }, .{ .color = .black, .blur = r.float(f32) * 20, .offset_y = 3 });
            if (round % 4 < 2 and i % 13 == 12) try sc.addBackdropBlur(gpa, b, radii, 4);
            try sc.addQuad(gpa, b, .{ .background = color, .corner_radii = radii, .border_widths = .all(@as(f32, @floatFromInt(r.uintLessThan(u8, 3))) / if (whole) scale else 1), .border_color = .{ .r = 0, .g = 0.4, .b = 0, .a = 0.6 } });
            if (layered) try sc.popLayer(gpa);
            if (turns) sc.popTransform();
            if (clips) sc.popClip();
        }
        try sc.finish(gpa);
        hidden += sc.covers.items.len;
        const with = try renderer.snapshot(gpa, &sc, size, .white);
        defer gpa.free(with);
        sc.covers.clearRetainingCapacity();
        sc.cover_parts.clearRetainingCapacity();
        for (sc.quads.items) |*q| q.hole = @splat(0);
        const without = try renderer.snapshot(gpa, &sc, size, .white);
        defer gpa.free(without);
        for (with, without, 0..) |a, b, i| if (@max(a, b) - @min(a, b) > near) {
            std.debug.print("scale {d}, round {d}: pixel {d},{d} is {d}, not {d}\n", .{ scale, round, i / 4 % size[0], i / 4 / size[0], a, b });
            return error.TestUnexpectedResult;
        };
    };
    try std.testing.expect(hidden > 100);
}

fn spot(r: std.Random, span: f32, whole: bool, scale: f32) f32 {
    const at = r.float(f32) * span;
    return if (whole) @round(at * scale) / scale else at;
}
