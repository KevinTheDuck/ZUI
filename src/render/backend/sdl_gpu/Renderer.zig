const std = @import("std");
const c = @import("sdl3");
const Color = @import("core").Color;
const trace = @import("trace");
const scene_mod = @import("scene");
const Scene = scene_mod.Scene;
const Window = @import("platform").Window;
const shaders = @import("shaders.zig");
const Atlas = @import("Atlas.zig");

const Renderer = @This();
const ids = Scene.texture_ids;

gpa: std.mem.Allocator,
device: *c.SDL_GPUDevice,
window: ?*c.SDL_Window,
format: c.SDL_GPUTextureFormat,
software: bool,
pipelines: std.EnumArray(Scene.Kind, *c.SDL_GPUGraphicsPipeline),
blur_pipeline: *c.SDL_GPUGraphicsPipeline,
sampler: *c.SDL_GPUSampler,
mirror_sampler: *c.SDL_GPUSampler,
atlas_pages: Atlas,
buffers: [buffer_count]Storage = @splat(.{}),
upload: ?*c.SDL_GPUTransferBuffer = null,
upload_capacity: u32 = 0,
frame: Target = .{},
frame_last_used: u64 = 0,
frozen: Target = .{},
frame_index: u64 = 0,
pool: TargetPool = .{},
layer_slots: std.ArrayList(?usize) = .empty,
blur_slots: std.ArrayList([2]?usize) = .empty,

const target_evict_frames: u64 = 60;
const max_unused_bytes: u64 = 64 * 1024 * 1024;

const PoolEntry = struct {
    w: u32 = 0,
    h: u32 = 0,
    in_use: bool = false,
    last_used: u64 = 0,
    texture: ?*c.SDL_GPUTexture = null,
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

pub const Error = error{ GpuDevice, ClaimWindow, Shader, Pipeline, Buffer, Texture, Frame, OutOfMemory };

const Buffer = enum { shadows, quads, mono_sprites, poly_sprites, transforms, clips, stops };
const buffer_count = @typeInfo(Buffer).@"enum".field_names.len;

const Globals = extern struct {
    viewport: [2]f32,
    scale: f32,
    first_instance: u32 = 0,
    origin: [2]f32 = .{ 0, 0 },
    _pad: [2]f32 = .{ 0, 0 },
};

const BlurParams = extern struct {
    step: [2]f32,
    sigma: f32,
    _pad: f32 = 0,
};

/// Larger blurs run on a downsampled copy, so kernels stay under 25 taps a side.
const max_sigma = 8.0;

const Layout = struct {
    program: shaders.Program,
    primitives: Buffer = .quads,
    vert_storage: u32 = 2,
    vert_uniforms: u32 = 1,
    frag_storage: u32 = 0,
    frag_uniforms: u32 = 0,
    samplers: u32 = 0,
    blend: bool = true,
};

const layouts = std.EnumArray(Scene.Kind, Layout).init(.{
    .shadow = .{ .program = shaders.shadow, .primitives = .shadows, .frag_storage = 1 },
    .quad = .{ .program = shaders.quad, .primitives = .quads, .frag_storage = 2 },
    .mono_sprite = .{ .program = shaders.mono_sprite, .primitives = .mono_sprites, .frag_storage = 1, .samplers = 1 },
    .poly_sprite = .{ .program = shaders.poly_sprite, .primitives = .poly_sprites, .frag_storage = 1, .samplers = 1 },
});

const blur_layout: Layout = .{ .program = shaders.blur, .vert_storage = 0, .vert_uniforms = 0, .frag_uniforms = 1, .samplers = 1, .blend = false };

/// Which GPU draws on a machine with two.
pub const Gpu = enum {
    /// The integrated one, as browsers draw pages: a discrete GPU stays asleep, and its
    /// wake-up stays out of the first frame after a pause (20 to 30 ms), as does copying each
    /// frame to the GPU the display hangs off.
    low_power,
    /// The discrete one, for apps whose scenes need it.
    high_performance,
};

pub const Options = struct {
    gpu: Gpu = .low_power,
};

/// A renderer that presents to `window`.
pub fn init(gpa: std.mem.Allocator, window: Window, opts: Options) Error!Renderer {
    const device = try createDevice(opts);
    errdefer c.SDL_DestroyGPUDevice(device);
    if (!c.SDL_ClaimWindowForGPUDevice(device, window.handle)) return error.ClaimWindow;
    errdefer c.SDL_ReleaseWindowFromGPUDevice(device, window.handle);
    return create(gpa, device, window.handle, c.SDL_GetGPUSwapchainTextureFormat(device, window.handle));
}

/// A renderer without a window, for `snapshot`.
pub fn initHeadless(gpa: std.mem.Allocator, opts: Options) Error!Renderer {
    const device = try createDevice(opts);
    errdefer c.SDL_DestroyGPUDevice(device);
    return create(gpa, device, null, c.SDL_GPU_TEXTUREFORMAT_R8G8B8A8_UNORM);
}

fn createDevice(opts: Options) Error!*c.SDL_GPUDevice {
    const props = c.SDL_CreateProperties();
    if (props == 0) return error.GpuDevice;
    defer c.SDL_DestroyProperties(props);
    const set = [_]struct { [*:0]const u8, bool }{
        .{ c.SDL_PROP_GPU_DEVICE_CREATE_PREFERLOWPOWER_BOOLEAN, opts.gpu == .low_power },
        .{ c.SDL_PROP_GPU_DEVICE_CREATE_DEBUGMODE_BOOLEAN, false },
        .{ c.SDL_PROP_GPU_DEVICE_CREATE_SHADERS_SPIRV_BOOLEAN, shaders.formats & c.SDL_GPU_SHADERFORMAT_SPIRV != 0 },
        .{ c.SDL_PROP_GPU_DEVICE_CREATE_SHADERS_MSL_BOOLEAN, shaders.formats & c.SDL_GPU_SHADERFORMAT_MSL != 0 },
        .{ c.SDL_PROP_GPU_DEVICE_CREATE_SHADERS_DXIL_BOOLEAN, shaders.formats & c.SDL_GPU_SHADERFORMAT_DXIL != 0 },
    };
    for (set) |kv| if (!c.SDL_SetBooleanProperty(props, kv[0], kv[1])) return error.GpuDevice;
    return c.SDL_CreateGPUDeviceWithProperties(props) orelse error.GpuDevice;
}

fn create(gpa: std.mem.Allocator, device: *c.SDL_GPUDevice, window: ?*c.SDL_Window, format: c.SDL_GPUTextureFormat) Error!Renderer {
    var pipelines: std.EnumArray(Scene.Kind, *c.SDL_GPUGraphicsPipeline) = undefined;
    var made: usize = 0;
    errdefer for (pipelines.values[0..made]) |pl| c.SDL_ReleaseGPUGraphicsPipeline(device, pl);
    for (std.enums.values(Scene.Kind)) |kind| {
        pipelines.set(kind, try createPipeline(device, format, layouts.get(kind)));
        made += 1;
    }
    const blur = try createPipeline(device, format, blur_layout);
    errdefer c.SDL_ReleaseGPUGraphicsPipeline(device, blur);
    const sampler = try createSampler(device, c.SDL_GPU_SAMPLERADDRESSMODE_CLAMP_TO_EDGE);
    errdefer c.SDL_ReleaseGPUSampler(device, sampler);
    // Chromium blurs backdrops with mirrored edges.
    const mirror = try createSampler(device, c.SDL_GPU_SAMPLERADDRESSMODE_MIRRORED_REPEAT);
    return .{
        .gpa = gpa,
        .device = device,
        .window = window,
        .format = format,
        .software = isSoftwareName(deviceNameOf(device)),
        .pipelines = pipelines,
        .blur_pipeline = blur,
        .sampler = sampler,
        .mirror_sampler = mirror,
        .atlas_pages = .init(gpa, device),
    };
}

pub fn deinit(self: *Renderer) void {
    _ = c.SDL_WaitForGPUIdle(self.device);
    for (&self.buffers) |*b| b.release(self.device);
    if (self.upload) |u| c.SDL_ReleaseGPUTransferBuffer(self.device, u);
    self.frame.release(self.device);
    self.frozen.release(self.device);
    for (self.pool.entries.items) |*e| {
        if (e.texture) |t| c.SDL_ReleaseGPUTexture(self.device, t);
    }
    self.pool.entries.deinit(self.gpa);
    self.layer_slots.deinit(self.gpa);
    self.blur_slots.deinit(self.gpa);
    self.atlas_pages.deinit();
    c.SDL_ReleaseGPUSampler(self.device, self.sampler);
    c.SDL_ReleaseGPUSampler(self.device, self.mirror_sampler);
    c.SDL_ReleaseGPUGraphicsPipeline(self.device, self.blur_pipeline);
    for (self.pipelines.values) |pl| c.SDL_ReleaseGPUGraphicsPipeline(self.device, pl);
    if (self.window) |w| c.SDL_ReleaseWindowFromGPUDevice(self.device, w);
    c.SDL_DestroyGPUDevice(self.device);
}

pub fn driverName(self: *const Renderer) [*:0]const u8 {
    return c.SDL_GetGPUDeviceDriver(self.device);
}

pub fn deviceName(self: *const Renderer) [*:0]const u8 {
    return deviceNameOf(self.device);
}

/// True on a CPU rasterizer (lavapipe, SwiftShader, WARP). Build scenes with
/// `reduced_effects` set then: layers draw inline and backdrop blur is skipped.
pub fn isSoftware(self: *const Renderer) bool {
    return self.software;
}

fn deviceNameOf(device: *c.SDL_GPUDevice) [*:0]const u8 {
    return c.SDL_GetStringProperty(c.SDL_GetGPUDeviceProperties(device), c.SDL_PROP_GPU_DEVICE_NAME_STRING, "");
}

fn isSoftwareName(name: [*:0]const u8) bool {
    const n = std.mem.span(name);
    for ([_][]const u8{ "llvmpipe", "lavapipe", "swiftshader", "basic render", "warp" }) |s| {
        if (std.ascii.findIgnoreCase(n, s) != null) return true;
    }
    return false;
}

/// The sprite atlas. Valid while the renderer stays at this address.
pub fn atlas(self: *Renderer) scene_mod.Atlas {
    return self.atlas_pages.interface();
}

fn hasRootBackdrop(scene: *const Scene) bool {
    for (scene.backdrops.items) |bd| if (bd.layer == 0) return true;
    return false;
}

/// Draws a finished scene to the window at `scene.scale` and presents it.
pub fn draw(self: *Renderer, scene: *const Scene, clear: Color) Error!void {
    const cmd = c.SDL_AcquireGPUCommandBuffer(self.device) orelse return error.Frame;
    var pending_cmd: ?*c.SDL_GPUCommandBuffer = cmd;
    errdefer if (pending_cmd) |cb| {
        _ = c.SDL_CancelGPUCommandBuffer(cb);
    };
    var target: ?*c.SDL_GPUTexture = null;
    var width: u32 = 0;
    var height: u32 = 0;
    // Waits for the window's next image: the display's refresh, and the frame before last
    // done on the GPU.
    const za = trace.zone(@src(), "acquire");
    const acquired = c.SDL_WaitAndAcquireGPUSwapchainTexture(cmd, self.window, &target, &width, &height);
    za.end();
    if (!acquired) return error.Frame;
    const ze = trace.zone(@src(), "encode");
    defer ze.end();
    const swapchain = target orelse {
        pending_cmd = null;
        _ = c.SDL_SubmitGPUCommandBuffer(cmd);
        return;
    };
    if (hasRootBackdrop(scene)) {
        try self.frame.ensure(self.device, self.format, width, height);
        self.frame_last_used = self.frame_index + 1;
        try self.encode(cmd, scene, &self.frame, clear);
        var blit = std.mem.zeroes(c.SDL_GPUBlitInfo);
        blit.source = region(self.frame.texture.?, 0, 0, width, height);
        blit.destination = region(swapchain, 0, 0, width, height);
        blit.load_op = c.SDL_GPU_LOADOP_DONT_CARE;
        blit.filter = c.SDL_GPU_FILTER_NEAREST;
        c.SDL_BlitGPUTexture(cmd, &blit);
    } else {
        var sw: Target = .{ .texture = swapchain, .w = width, .h = height };
        try self.encode(cmd, scene, &sw, clear);
    }
    pending_cmd = null;
    if (!c.SDL_SubmitGPUCommandBuffer(cmd)) return error.Frame;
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
    const cmd = c.SDL_AcquireGPUCommandBuffer(self.device) orelse return error.Frame;
    var pending_cmd: ?*c.SDL_GPUCommandBuffer = cmd;
    errdefer if (pending_cmd) |cb| {
        _ = c.SDL_CancelGPUCommandBuffer(cb);
    };
    try self.frame.ensure(self.device, self.format, size[0], size[1]);
    self.frame_last_used = self.frame_index + 1;
    try self.encode(cmd, scene, &self.frame, clear);
    if (!keep) {
        pending_cmd = null;
        if (!c.SDL_SubmitGPUCommandBuffer(cmd)) return error.Frame;
        return;
    }
    const tex = self.frame.texture.?;
    try self.frozen.ensure(self.device, self.format, size[0], size[1]);
    const copy = c.SDL_BeginGPUCopyPass(cmd) orelse return error.Frame;
    c.SDL_CopyGPUTextureToTexture(copy, &location(tex, 0, 0), &location(self.frozen.texture.?, 0, 0), self.frame.w, self.frame.h, 1, false);
    c.SDL_EndGPUCopyPass(copy);
    pending_cmd = null;
    if (!c.SDL_SubmitGPUCommandBuffer(cmd)) return error.Frame;
}

/// Renders a finished scene offscreen and returns its pixels as straight RGBA8, row-major.
pub fn snapshot(self: *Renderer, gpa: std.mem.Allocator, scene: *const Scene, size: [2]u32, clear: Color) Error![]u8 {
    const bytes = size[0] * size[1] * 4;
    const dl_info: c.SDL_GPUTransferBufferCreateInfo = .{ .usage = c.SDL_GPU_TRANSFERBUFFERUSAGE_DOWNLOAD, .size = bytes, .props = 0 };
    const download = c.SDL_CreateGPUTransferBuffer(self.device, &dl_info) orelse return error.Buffer;
    defer c.SDL_ReleaseGPUTransferBuffer(self.device, download);

    const cmd = c.SDL_AcquireGPUCommandBuffer(self.device) orelse return error.Frame;
    var pending_cmd: ?*c.SDL_GPUCommandBuffer = cmd;
    errdefer if (pending_cmd) |cb| {
        _ = c.SDL_CancelGPUCommandBuffer(cb);
    };
    try self.frame.ensure(self.device, self.format, size[0], size[1]);
    self.frame_last_used = self.frame_index + 1;
    try self.encode(cmd, scene, &self.frame, clear);
    const copy = c.SDL_BeginGPUCopyPass(cmd) orelse return error.Frame;
    var src = std.mem.zeroes(c.SDL_GPUTextureRegion);
    src.texture = self.frame.texture;
    src.w = size[0];
    src.h = size[1];
    src.d = 1;
    const dst: c.SDL_GPUTextureTransferInfo = .{ .transfer_buffer = download, .offset = 0, .pixels_per_row = size[0], .rows_per_layer = size[1] };
    c.SDL_DownloadFromGPUTexture(copy, &src, &dst);
    c.SDL_EndGPUCopyPass(copy);
    pending_cmd = null;
    const fence = c.SDL_SubmitGPUCommandBufferAndAcquireFence(cmd) orelse return error.Frame;
    defer c.SDL_ReleaseGPUFence(self.device, fence);
    if (!c.SDL_WaitForGPUFences(self.device, true, &fence, 1)) return error.Frame;

    const pixels = try gpa.alloc(u8, bytes);
    errdefer gpa.free(pixels);
    const mapped: [*]const u8 = @ptrCast(c.SDL_MapGPUTransferBuffer(self.device, download, false) orelse return error.Buffer);
    @memcpy(pixels, mapped[0..bytes]);
    c.SDL_UnmapGPUTransferBuffer(self.device, download);
    if (self.format == c.SDL_GPU_TEXTUREFORMAT_B8G8R8A8_UNORM) {
        var i: usize = 0;
        while (i < bytes) : (i += 4) std.mem.swap(u8, &pixels[i], &pixels[i + 2]);
    }
    unpremultiply(pixels);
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

fn buffer(self: *const Renderer, which: Buffer) ?*c.SDL_GPUBuffer {
    return self.buffers[@backingInt(which)].buffer;
}

fn acquireTarget(self: *Renderer, w: u32, h: u32) Error!usize {
    const picked = try self.pool.pickSlot(self.gpa, w, h, self.frame_index);
    const entry = &self.pool.entries.items[picked.idx];
    if (!picked.reused or entry.texture == null) {
        entry.texture = createColorTexture(self.device, self.format, w, h) catch |err| {
            entry.* = .{};
            return err;
        };
    }
    return picked.idx;
}

fn evictUnusedTargets(self: *Renderer) void {
    while (self.pool.nextVictim(self.frame_index)) |i| {
        if (self.pool.entries.items[i].texture) |t| c.SDL_ReleaseGPUTexture(self.device, t);
        self.pool.entries.items[i] = .{};
    }
    if (self.frame.texture != null and self.frame_index -| self.frame_last_used >= target_evict_frames) {
        self.frame.release(self.device);
    }
}

/// Renders the scene into `root_target`, layers first.
fn encode(self: *Renderer, cmd: *c.SDL_GPUCommandBuffer, scene: *const Scene, root_target: *Target, clear: Color) Error!void {
    const scale = scene.scale;
    try self.uploadScene(cmd, scene);
    self.frame_index += 1;
    self.pool.beginFrame();
    const layers = scene.layers.items;
    try self.layer_slots.resize(self.gpa, layers.len);
    @memset(self.layer_slots.items, null);
    try self.blur_slots.resize(self.gpa, scene.backdrops.items.len);
    @memset(self.blur_slots.items, .{ null, null });
    // A nested layer always has a higher index than its parent, so this draws children first.
    var l = layers.len;
    while (l > 1) {
        l -= 1;
        const b = layers[l].bounds;
        const w: u32 = @intFromFloat(@round(b.w * scale));
        const h: u32 = @intFromFloat(@round(b.h * scale));
        if (w == 0 or h == 0) continue;
        const slot = try self.acquireTarget(w, h);
        self.layer_slots.items[l] = slot;
        var tgt: Target = .{ .texture = self.pool.entries.items[slot].texture, .w = w, .h = h };
        try self.renderLayer(cmd, scene, @intCast(l), &tgt, .{ b.x, b.y }, .transparent, scale);
    }
    try self.renderLayer(cmd, scene, 0, root_target, .{ 0, 0 }, clear, scale);
    self.evictUnusedTargets();
    self.atlas_pages.endFrame();
}

fn beginPass(cmd: *c.SDL_GPUCommandBuffer, texture: *c.SDL_GPUTexture, clear: ?Color) Error!*c.SDL_GPURenderPass {
    var info = std.mem.zeroes(c.SDL_GPUColorTargetInfo);
    info.texture = texture;
    if (clear) |k| {
        info.clear_color = .{ .r = k.r * k.a, .g = k.g * k.a, .b = k.b * k.a, .a = k.a };
        info.load_op = c.SDL_GPU_LOADOP_CLEAR;
    } else info.load_op = c.SDL_GPU_LOADOP_LOAD;
    info.store_op = c.SDL_GPU_STOREOP_STORE;
    return c.SDL_BeginGPURenderPass(cmd, &info, 1, null) orelse error.Frame;
}

fn renderLayer(self: *Renderer, cmd: *c.SDL_GPUCommandBuffer, scene: *const Scene, layer: u32, target: *Target, origin: [2]f32, clear: Color, scale: f32) Error!void {
    var pass = try beginPass(cmd, target.texture.?, clear);
    // SV_InstanceID ignores a draw's first instance on D3D12, so the batch offset is a uniform.
    var globals: Globals = .{ .viewport = .{ @floatFromInt(target.w), @floatFromInt(target.h) }, .scale = scale, .origin = origin };
    const frag = [_]?*c.SDL_GPUBuffer{ self.buffer(.clips), self.buffer(.stops) };
    for (scene.batches.items) |batch| {
        if (batch.layer != layer) continue;
        if (batch.kind == .poly_sprite and batch.texture != ids.frozen and batch.texture & ids.layer == 0 and batch.texture & ids.backdrop != 0) {
            c.SDL_EndGPURenderPass(pass);
            try self.blurBackdrop(cmd, scene, batch.texture & ~ids.backdrop, target, origin, scale);
            pass = try beginPass(cmd, target.texture.?, null);
        }
        const layout = layouts.get(batch.kind);
        var binding: c.SDL_GPUTextureSamplerBinding = .{ .sampler = self.sampler };
        if (layout.samplers > 0) binding.texture = self.resolve(batch.texture) orelse continue;
        c.SDL_BindGPUGraphicsPipeline(pass, self.pipelines.get(batch.kind));
        const vert = [_]?*c.SDL_GPUBuffer{ self.buffer(layout.primitives), self.buffer(.transforms) };
        c.SDL_BindGPUVertexStorageBuffers(pass, 0, &vert, vert.len);
        c.SDL_BindGPUFragmentStorageBuffers(pass, 0, &frag, layout.frag_storage);
        if (layout.samplers > 0) c.SDL_BindGPUFragmentSamplers(pass, 0, &binding, 1);
        globals.first_instance = batch.start;
        c.SDL_PushGPUVertexUniformData(cmd, 0, &globals, @sizeOf(Globals));
        c.SDL_DrawGPUPrimitives(pass, 6, batch.count, 0, 0);
    }
    c.SDL_EndGPURenderPass(pass);
}

fn resolve(self: *const Renderer, id: u32) ?*c.SDL_GPUTexture {
    if (id == ids.frozen) return self.frozen.texture;
    if (id & ids.layer != 0) {
        const slot = self.layer_slots.items[id & ~ids.layer] orelse return null;
        return self.pool.entries.items[slot].texture;
    }
    if (id & ids.backdrop != 0) {
        const slot = self.blur_slots.items[id & ~ids.backdrop][0] orelse return null;
        return self.pool.entries.items[slot].texture;
    }
    return self.atlas_pages.texture(id);
}

/// Blurs the backdrop region of `source` into `blur_slots[index][0]`.
fn blurBackdrop(self: *Renderer, cmd: *c.SDL_GPUCommandBuffer, scene: *const Scene, index: u32, source: *const Target, origin: [2]f32, scale: f32) Error!void {
    const bd = scene.backdrops.items[index];
    const x0 = edge((bd.region.x - origin[0]) * scale, source.w);
    const y0 = edge((bd.region.y - origin[1]) * scale, source.h);
    const x1 = edge((bd.region.x + bd.region.w - origin[0]) * scale, source.w);
    const y1 = edge((bd.region.y + bd.region.h - origin[1]) * scale, source.h);
    var w = x1 - x0;
    var h = y1 - y0;
    var sigma = bd.sigma * scale;
    const pair = &self.blur_slots.items[index];
    if (w == 0 or h == 0) {
        const slot0 = try self.acquireTarget(1, 1);
        pair[0] = slot0;
        const tex0 = self.pool.entries.items[slot0].texture.?;
        c.SDL_EndGPURenderPass(try beginPass(cmd, tex0, .transparent));
        return;
    }
    const full = [2]u32{ w, h };
    while (sigma > max_sigma and w > 2 and h > 2) {
        w = (w + 1) / 2;
        h = (h + 1) / 2;
        sigma /= 2;
    }
    const slot0 = try self.acquireTarget(w, h);
    const slot1 = try self.acquireTarget(w, h);
    pair.* = .{ slot0, slot1 };
    const tex = [2]*c.SDL_GPUTexture{
        self.pool.entries.items[slot0].texture.?,
        self.pool.entries.items[slot1].texture.?,
    };
    if (w == full[0] and h == full[1]) {
        const copy = c.SDL_BeginGPUCopyPass(cmd) orelse return error.Frame;
        c.SDL_CopyGPUTextureToTexture(copy, &location(source.texture.?, x0, y0), &location(tex[0], 0, 0), w, h, 1, false);
        c.SDL_EndGPUCopyPass(copy);
    } else {
        var blit = std.mem.zeroes(c.SDL_GPUBlitInfo);
        blit.source = region(source.texture.?, x0, y0, full[0], full[1]);
        blit.destination = region(tex[0], 0, 0, w, h);
        blit.load_op = c.SDL_GPU_LOADOP_DONT_CARE;
        blit.filter = c.SDL_GPU_FILTER_LINEAR;
        c.SDL_BlitGPUTexture(cmd, &blit);
    }
    if (sigma < 0.3) return;
    const steps = [2][2]f32{ .{ 1 / @as(f32, @floatFromInt(w)), 0 }, .{ 0, 1 / @as(f32, @floatFromInt(h)) } };
    for (steps, 0..) |step, i| {
        const from = tex[i];
        const to = tex[1 - i];
        var info = std.mem.zeroes(c.SDL_GPUColorTargetInfo);
        info.texture = to;
        info.load_op = c.SDL_GPU_LOADOP_DONT_CARE;
        info.store_op = c.SDL_GPU_STOREOP_STORE;
        const pass = c.SDL_BeginGPURenderPass(cmd, &info, 1, null) orelse return error.Frame;
        c.SDL_BindGPUGraphicsPipeline(pass, self.blur_pipeline);
        const binding: c.SDL_GPUTextureSamplerBinding = .{ .texture = from, .sampler = self.mirror_sampler };
        c.SDL_BindGPUFragmentSamplers(pass, 0, &binding, 1);
        const params: BlurParams = .{ .step = step, .sigma = sigma };
        c.SDL_PushGPUFragmentUniformData(cmd, 0, &params, @sizeOf(BlurParams));
        c.SDL_DrawGPUPrimitives(pass, 3, 1, 0, 0);
        c.SDL_EndGPURenderPass(pass);
    }
}

fn edge(v: f32, limit: u32) u32 {
    return @intFromFloat(std.math.clamp(@round(v), 0, @as(f32, @floatFromInt(limit))));
}

fn region(texture: *c.SDL_GPUTexture, x: u32, y: u32, w: u32, h: u32) c.SDL_GPUBlitRegion {
    var r = std.mem.zeroes(c.SDL_GPUBlitRegion);
    r.texture = texture;
    r.x = x;
    r.y = y;
    r.w = w;
    r.h = h;
    return r;
}

fn location(texture: *c.SDL_GPUTexture, x: u32, y: u32) c.SDL_GPUTextureLocation {
    var l = std.mem.zeroes(c.SDL_GPUTextureLocation);
    l.texture = texture;
    l.x = x;
    l.y = y;
    return l;
}

fn createColorTexture(device: *c.SDL_GPUDevice, format: c.SDL_GPUTextureFormat, w: u32, h: u32) Error!*c.SDL_GPUTexture {
    var info = std.mem.zeroes(c.SDL_GPUTextureCreateInfo);
    info.type = c.SDL_GPU_TEXTURETYPE_2D;
    info.format = format;
    info.usage = c.SDL_GPU_TEXTUREUSAGE_COLOR_TARGET | c.SDL_GPU_TEXTUREUSAGE_SAMPLER;
    info.width = w;
    info.height = h;
    info.layer_count_or_depth = 1;
    info.num_levels = 1;
    return c.SDL_CreateGPUTexture(device, &info) orelse error.Texture;
}

/// A texture the renderer draws into and samples.
const Target = struct {
    texture: ?*c.SDL_GPUTexture = null,
    w: u32 = 0,
    h: u32 = 0,

    fn ensure(self: *Target, device: *c.SDL_GPUDevice, format: c.SDL_GPUTextureFormat, w: u32, h: u32) Error!void {
        if (self.texture != null and self.w == w and self.h == h) return;
        self.release(device);
        self.texture = try createColorTexture(device, format, w, h);
        self.w = w;
        self.h = h;
    }

    fn release(self: *Target, device: *c.SDL_GPUDevice) void {
        if (self.texture) |t| c.SDL_ReleaseGPUTexture(device, t);
        self.* = .{};
    }
};

fn uploadScene(self: *Renderer, cmd: *c.SDL_GPUCommandBuffer, scene: *const Scene) Error!void {
    var data: [buffer_count][]const u8 = undefined;
    data[@backingInt(Buffer.shadows)] = std.mem.sliceAsBytes(scene.shadows.items);
    data[@backingInt(Buffer.quads)] = std.mem.sliceAsBytes(scene.quads.items);
    data[@backingInt(Buffer.mono_sprites)] = std.mem.sliceAsBytes(scene.mono_sprites.items);
    data[@backingInt(Buffer.poly_sprites)] = std.mem.sliceAsBytes(scene.poly_sprites.items);
    data[@backingInt(Buffer.transforms)] = std.mem.sliceAsBytes(scene.transforms.items);
    data[@backingInt(Buffer.clips)] = std.mem.sliceAsBytes(scene.clips.items);
    data[@backingInt(Buffer.stops)] = std.mem.sliceAsBytes(scene.stops.items);

    var total: u32 = 0;
    for (data, &self.buffers) |bytes, *storage| {
        // Every binding needs a buffer, even for a kind the scene does not use.
        try storage.ensure(self.device, @intCast(@max(bytes.len, 1)));
        total += @intCast(bytes.len);
    }

    const copy = c.SDL_BeginGPUCopyPass(cmd) orelse return error.Buffer;
    defer c.SDL_EndGPUCopyPass(copy);
    self.atlas_pages.flush(copy) catch return error.Buffer;
    if (total == 0) return;
    try self.ensureUpload(total);

    const mapped: [*]u8 = @ptrCast(c.SDL_MapGPUTransferBuffer(self.device, self.upload, true) orelse return error.Buffer);
    var offset: u32 = 0;
    for (data) |bytes| {
        @memcpy(mapped[offset..][0..bytes.len], bytes);
        offset += @intCast(bytes.len);
    }
    c.SDL_UnmapGPUTransferBuffer(self.device, self.upload);

    offset = 0;
    for (data, self.buffers) |bytes, storage| {
        if (bytes.len > 0) {
            const src: c.SDL_GPUTransferBufferLocation = .{ .transfer_buffer = self.upload, .offset = offset };
            const dst: c.SDL_GPUBufferRegion = .{ .buffer = storage.buffer, .offset = 0, .size = @intCast(bytes.len) };
            c.SDL_UploadToGPUBuffer(copy, &src, &dst, true);
        }
        offset += @intCast(bytes.len);
    }
}

fn ensureUpload(self: *Renderer, bytes: u32) Error!void {
    if (bytes <= self.upload_capacity) return;
    const capacity = growTo(bytes);
    if (self.upload) |u| {
        c.SDL_ReleaseGPUTransferBuffer(self.device, u);
        self.upload = null;
        self.upload_capacity = 0;
    }
    const info: c.SDL_GPUTransferBufferCreateInfo = .{ .usage = c.SDL_GPU_TRANSFERBUFFERUSAGE_UPLOAD, .size = capacity, .props = 0 };
    self.upload = c.SDL_CreateGPUTransferBuffer(self.device, &info) orelse return error.Buffer;
    self.upload_capacity = capacity;
}

const Storage = struct {
    buffer: ?*c.SDL_GPUBuffer = null,
    capacity: u32 = 0,

    fn ensure(self: *Storage, device: *c.SDL_GPUDevice, bytes: u32) Error!void {
        if (bytes <= self.capacity) return;
        const capacity = growTo(bytes);
        self.release(device);
        const info: c.SDL_GPUBufferCreateInfo = .{ .usage = c.SDL_GPU_BUFFERUSAGE_GRAPHICS_STORAGE_READ, .size = capacity, .props = 0 };
        self.buffer = c.SDL_CreateGPUBuffer(device, &info) orelse return error.Buffer;
        self.capacity = capacity;
    }

    fn release(self: *Storage, device: *c.SDL_GPUDevice) void {
        if (self.buffer) |b| c.SDL_ReleaseGPUBuffer(device, b);
        self.* = .{};
    }
};

fn growTo(bytes: u32) u32 {
    return @max(std.math.ceilPowerOfTwoAssert(u32, bytes), 4096);
}

fn createSampler(device: *c.SDL_GPUDevice, mode: c.SDL_GPUSamplerAddressMode) Error!*c.SDL_GPUSampler {
    var info = std.mem.zeroes(c.SDL_GPUSamplerCreateInfo);
    info.min_filter = c.SDL_GPU_FILTER_LINEAR;
    info.mag_filter = c.SDL_GPU_FILTER_LINEAR;
    info.mipmap_mode = c.SDL_GPU_SAMPLERMIPMAPMODE_NEAREST;
    info.address_mode_u = mode;
    info.address_mode_v = mode;
    info.address_mode_w = mode;
    return c.SDL_CreateGPUSampler(device, &info) orelse error.Pipeline;
}

fn createPipeline(device: *c.SDL_GPUDevice, format: c.SDL_GPUTextureFormat, layout: Layout) Error!*c.SDL_GPUGraphicsPipeline {
    const vert = try createShader(device, layout.program.vert, c.SDL_GPU_SHADERSTAGE_VERTEX, layout.vert_storage, layout.vert_uniforms, 0);
    defer c.SDL_ReleaseGPUShader(device, vert);
    const frag = try createShader(device, layout.program.frag, c.SDL_GPU_SHADERSTAGE_FRAGMENT, layout.frag_storage, layout.frag_uniforms, layout.samplers);
    defer c.SDL_ReleaseGPUShader(device, frag);

    var target = std.mem.zeroes(c.SDL_GPUColorTargetDescription);
    target.format = format;
    target.blend_state.enable_blend = layout.blend;
    target.blend_state.src_color_blendfactor = c.SDL_GPU_BLENDFACTOR_ONE;
    target.blend_state.dst_color_blendfactor = c.SDL_GPU_BLENDFACTOR_ONE_MINUS_SRC_ALPHA;
    target.blend_state.color_blend_op = c.SDL_GPU_BLENDOP_ADD;
    target.blend_state.src_alpha_blendfactor = c.SDL_GPU_BLENDFACTOR_ONE;
    target.blend_state.dst_alpha_blendfactor = c.SDL_GPU_BLENDFACTOR_ONE_MINUS_SRC_ALPHA;
    target.blend_state.alpha_blend_op = c.SDL_GPU_BLENDOP_ADD;

    var info = std.mem.zeroes(c.SDL_GPUGraphicsPipelineCreateInfo);
    info.vertex_shader = vert;
    info.fragment_shader = frag;
    info.primitive_type = c.SDL_GPU_PRIMITIVETYPE_TRIANGLELIST;
    info.rasterizer_state.fill_mode = c.SDL_GPU_FILLMODE_FILL;
    info.rasterizer_state.cull_mode = c.SDL_GPU_CULLMODE_NONE;
    info.target_info.color_target_descriptions = &target;
    info.target_info.num_color_targets = 1;
    return c.SDL_CreateGPUGraphicsPipeline(device, &info) orelse error.Pipeline;
}

fn createShader(device: *c.SDL_GPUDevice, stage: shaders.Stage, kind: c.SDL_GPUShaderStage, storage_buffers: u32, uniform_buffers: u32, samplers: u32) Error!*c.SDL_GPUShader {
    const available = c.SDL_GetGPUShaderFormats(device);
    var info = std.mem.zeroes(c.SDL_GPUShaderCreateInfo);
    const code = if (available & c.SDL_GPU_SHADERFORMAT_SPIRV != 0) blk: {
        info.format = c.SDL_GPU_SHADERFORMAT_SPIRV;
        break :blk stage.spv;
    } else if (available & c.SDL_GPU_SHADERFORMAT_MSL != 0) blk: {
        info.format = c.SDL_GPU_SHADERFORMAT_MSL;
        break :blk stage.msl;
    } else if (available & c.SDL_GPU_SHADERFORMAT_DXIL != 0) blk: {
        info.format = c.SDL_GPU_SHADERFORMAT_DXIL;
        break :blk stage.dxil;
    } else return error.Shader;
    info.code = code.ptr;
    info.code_size = code.len;
    info.entrypoint = stage.entry;
    info.stage = kind;
    info.num_storage_buffers = storage_buffers;
    info.num_uniform_buffers = uniform_buffers;
    info.num_samplers = samplers;
    return c.SDL_CreateGPUShader(device, &info) orelse error.Shader;
}

test "software adapters are recognized by name" {
    try std.testing.expect(isSoftwareName("llvmpipe (LLVM 19.1.7, 256 bits)"));
    try std.testing.expect(isSoftwareName("Microsoft Basic Render Driver"));
    try std.testing.expect(!isSoftwareName("NVIDIA GeForce RTX 3060"));
}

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
