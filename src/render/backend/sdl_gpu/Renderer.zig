const std = @import("std");
const c = @import("sdl3");
const Color = @import("core").Color;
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
frozen: Target = .{},
layer_targets: std.ArrayList(Target) = .empty,
blur_targets: std.ArrayList([2]Target) = .empty,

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

/// A renderer that presents to `window`.
pub fn init(gpa: std.mem.Allocator, window: Window) Error!Renderer {
    const device = c.SDL_CreateGPUDevice(shaders.formats, false, null) orelse return error.GpuDevice;
    errdefer c.SDL_DestroyGPUDevice(device);
    if (!c.SDL_ClaimWindowForGPUDevice(device, window.handle)) return error.ClaimWindow;
    errdefer c.SDL_ReleaseWindowFromGPUDevice(device, window.handle);
    return create(gpa, device, window.handle, c.SDL_GetGPUSwapchainTextureFormat(device, window.handle));
}

/// A renderer without a window, for `snapshot`.
pub fn initHeadless(gpa: std.mem.Allocator) Error!Renderer {
    const device = c.SDL_CreateGPUDevice(shaders.formats, false, null) orelse return error.GpuDevice;
    errdefer c.SDL_DestroyGPUDevice(device);
    return create(gpa, device, null, c.SDL_GPU_TEXTUREFORMAT_R8G8B8A8_UNORM);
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
    for (self.layer_targets.items) |*t| t.release(self.device);
    for (self.blur_targets.items) |*pair| for (pair) |*t| t.release(self.device);
    self.layer_targets.deinit(self.gpa);
    self.blur_targets.deinit(self.gpa);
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

/// Draws a finished scene to the window at `scene.scale` and presents it.
pub fn draw(self: *Renderer, scene: *const Scene, clear: Color) Error!void {
    const cmd = c.SDL_AcquireGPUCommandBuffer(self.device) orelse return error.Frame;
    var target: ?*c.SDL_GPUTexture = null;
    var width: u32 = 0;
    var height: u32 = 0;
    if (!c.SDL_WaitAndAcquireGPUSwapchainTexture(cmd, self.window, &target, &width, &height)) {
        _ = c.SDL_CancelGPUCommandBuffer(cmd);
        return error.Frame;
    }
    const swapchain = target orelse {
        _ = c.SDL_SubmitGPUCommandBuffer(cmd);
        return;
    };
    try self.encode(cmd, scene, .{ width, height }, clear);
    var blit = std.mem.zeroes(c.SDL_GPUBlitInfo);
    blit.source = region(self.frame.texture.?, 0, 0, width, height);
    blit.destination = region(swapchain, 0, 0, width, height);
    blit.load_op = c.SDL_GPU_LOADOP_DONT_CARE;
    blit.filter = c.SDL_GPU_FILTER_NEAREST;
    c.SDL_BlitGPUTexture(cmd, &blit);
    if (!c.SDL_SubmitGPUCommandBuffer(cmd)) return error.Frame;
}

/// Keeps the last drawn frame for `Scene.addFrozenFrame`, as for the theme reveal.
pub fn freezeFrame(self: *Renderer) Error!void {
    const tex = self.frame.texture orelse return error.Frame;
    try self.frozen.ensure(self.device, self.format, self.frame.w, self.frame.h);
    const cmd = c.SDL_AcquireGPUCommandBuffer(self.device) orelse return error.Frame;
    const copy = c.SDL_BeginGPUCopyPass(cmd) orelse return error.Frame;
    c.SDL_CopyGPUTextureToTexture(copy, &location(tex, 0, 0), &location(self.frozen.texture.?, 0, 0), self.frame.w, self.frame.h, 1, false);
    c.SDL_EndGPUCopyPass(copy);
    if (!c.SDL_SubmitGPUCommandBuffer(cmd)) return error.Frame;
}

/// Renders a finished scene offscreen and returns its pixels as straight RGBA8, row-major.
pub fn snapshot(self: *Renderer, gpa: std.mem.Allocator, scene: *const Scene, size: [2]u32, clear: Color) Error![]u8 {
    const bytes = size[0] * size[1] * 4;
    const dl_info: c.SDL_GPUTransferBufferCreateInfo = .{ .usage = c.SDL_GPU_TRANSFERBUFFERUSAGE_DOWNLOAD, .size = bytes, .props = 0 };
    const download = c.SDL_CreateGPUTransferBuffer(self.device, &dl_info) orelse return error.Buffer;
    defer c.SDL_ReleaseGPUTransferBuffer(self.device, download);

    const cmd = c.SDL_AcquireGPUCommandBuffer(self.device) orelse return error.Frame;
    try self.encode(cmd, scene, size, clear);
    const copy = c.SDL_BeginGPUCopyPass(cmd) orelse return error.Frame;
    var src = std.mem.zeroes(c.SDL_GPUTextureRegion);
    src.texture = self.frame.texture;
    src.w = size[0];
    src.h = size[1];
    src.d = 1;
    const dst: c.SDL_GPUTextureTransferInfo = .{ .transfer_buffer = download, .offset = 0, .pixels_per_row = size[0], .rows_per_layer = size[1] };
    c.SDL_DownloadFromGPUTexture(copy, &src, &dst);
    c.SDL_EndGPUCopyPass(copy);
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

/// Renders the scene into `self.frame`, layers first.
fn encode(self: *Renderer, cmd: *c.SDL_GPUCommandBuffer, scene: *const Scene, size: [2]u32, clear: Color) Error!void {
    const scale = scene.scale;
    try self.uploadScene(cmd, scene);
    try self.frame.ensure(self.device, self.format, size[0], size[1]);
    const layers = scene.layers.items;
    if (layers.len > self.layer_targets.items.len) try self.layer_targets.appendNTimes(self.gpa, .{}, layers.len - self.layer_targets.items.len);
    if (scene.backdrops.items.len > self.blur_targets.items.len) try self.blur_targets.appendNTimes(self.gpa, .{ .{}, .{} }, scene.backdrops.items.len - self.blur_targets.items.len);
    // A nested layer always has a higher index than its parent, so this draws children first.
    var l = layers.len;
    while (l > 1) {
        l -= 1;
        const b = layers[l].bounds;
        const w: u32 = @intFromFloat(@round(b.w * scale));
        const h: u32 = @intFromFloat(@round(b.h * scale));
        if (w == 0 or h == 0) continue;
        const target = &self.layer_targets.items[l];
        try target.ensure(self.device, self.format, w, h);
        try self.renderLayer(cmd, scene, @intCast(l), target, .{ b.x, b.y }, .transparent, scale);
    }
    try self.renderLayer(cmd, scene, 0, &self.frame, .{ 0, 0 }, clear, scale);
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
    if (id & ids.layer != 0) return self.layer_targets.items[id & ~ids.layer].texture;
    if (id & ids.backdrop != 0) return self.blur_targets.items[id & ~ids.backdrop][0].texture;
    return self.atlas_pages.texture(id);
}

/// Blurs the backdrop region of `source` into `blur_targets[index][0]`.
fn blurBackdrop(self: *Renderer, cmd: *c.SDL_GPUCommandBuffer, scene: *const Scene, index: u32, source: *const Target, origin: [2]f32, scale: f32) Error!void {
    const bd = scene.backdrops.items[index];
    const x0 = edge((bd.region.x - origin[0]) * scale, source.w);
    const y0 = edge((bd.region.y - origin[1]) * scale, source.h);
    const x1 = edge((bd.region.x + bd.region.w - origin[0]) * scale, source.w);
    const y1 = edge((bd.region.y + bd.region.h - origin[1]) * scale, source.h);
    var w = x1 - x0;
    var h = y1 - y0;
    var sigma = bd.sigma * scale;
    const pair = &self.blur_targets.items[index];
    if (w == 0 or h == 0) {
        try pair[0].ensure(self.device, self.format, 1, 1);
        c.SDL_EndGPURenderPass(try beginPass(cmd, pair[0].texture.?, .transparent));
        return;
    }
    const full = [2]u32{ w, h };
    while (sigma > max_sigma and w > 2 and h > 2) {
        w = (w + 1) / 2;
        h = (h + 1) / 2;
        sigma /= 2;
    }
    for (pair) |*t| try t.ensure(self.device, self.format, w, h);
    if (w == full[0] and h == full[1]) {
        const copy = c.SDL_BeginGPUCopyPass(cmd) orelse return error.Frame;
        c.SDL_CopyGPUTextureToTexture(copy, &location(source.texture.?, x0, y0), &location(pair[0].texture.?, 0, 0), w, h, 1, false);
        c.SDL_EndGPUCopyPass(copy);
    } else {
        var blit = std.mem.zeroes(c.SDL_GPUBlitInfo);
        blit.source = region(source.texture.?, x0, y0, full[0], full[1]);
        blit.destination = region(pair[0].texture.?, 0, 0, w, h);
        blit.load_op = c.SDL_GPU_LOADOP_DONT_CARE;
        blit.filter = c.SDL_GPU_FILTER_LINEAR;
        c.SDL_BlitGPUTexture(cmd, &blit);
    }
    if (sigma < 0.3) return;
    const steps = [2][2]f32{ .{ 1 / @as(f32, @floatFromInt(w)), 0 }, .{ 0, 1 / @as(f32, @floatFromInt(h)) } };
    for (steps, 0..) |step, i| {
        const from = pair[i].texture.?;
        const to = pair[1 - i].texture.?;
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

/// A texture the renderer draws into and samples.
const Target = struct {
    texture: ?*c.SDL_GPUTexture = null,
    w: u32 = 0,
    h: u32 = 0,

    fn ensure(self: *Target, device: *c.SDL_GPUDevice, format: c.SDL_GPUTextureFormat, w: u32, h: u32) Error!void {
        if (self.texture != null and self.w == w and self.h == h) return;
        self.release(device);
        var info = std.mem.zeroes(c.SDL_GPUTextureCreateInfo);
        info.type = c.SDL_GPU_TEXTURETYPE_2D;
        info.format = format;
        info.usage = c.SDL_GPU_TEXTUREUSAGE_COLOR_TARGET | c.SDL_GPU_TEXTUREUSAGE_SAMPLER;
        info.width = w;
        info.height = h;
        info.layer_count_or_depth = 1;
        info.num_levels = 1;
        self.texture = c.SDL_CreateGPUTexture(device, &info) orelse return error.Texture;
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
    if (self.upload) |u| c.SDL_ReleaseGPUTransferBuffer(self.device, u);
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
