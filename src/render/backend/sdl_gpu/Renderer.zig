const std = @import("std");
const c = @import("sdl3");
const Color = @import("core").Color;
const scene_mod = @import("scene");
const Scene = scene_mod.Scene;
const Window = @import("platform").Window;
const shaders = @import("shaders.zig");
const Atlas = @import("Atlas.zig");

const Renderer = @This();

device: *c.SDL_GPUDevice,
window: ?*c.SDL_Window,
format: c.SDL_GPUTextureFormat,
pipelines: std.EnumArray(Scene.Kind, *c.SDL_GPUGraphicsPipeline),
sampler: *c.SDL_GPUSampler,
atlas_pages: Atlas,
buffers: [buffer_count]Storage = @splat(.{}),
upload: ?*c.SDL_GPUTransferBuffer = null,
upload_capacity: u32 = 0,

pub const Error = error{ GpuDevice, ClaimWindow, Shader, Pipeline, Buffer, Texture, Frame };

const Buffer = enum { shadows, quads, mono_sprites, poly_sprites, transforms, clips, stops };
const buffer_count = @typeInfo(Buffer).@"enum".field_names.len;

const Globals = extern struct {
    viewport: [2]f32,
    scale: f32,
    first_instance: u32 = 0,
};

const Layout = struct { program: shaders.Program, primitives: Buffer, frag_storage: u32, samplers: u32 };

const layouts = std.EnumArray(Scene.Kind, Layout).init(.{
    .shadow = .{ .program = shaders.shadow, .primitives = .shadows, .frag_storage = 1, .samplers = 0 },
    .quad = .{ .program = shaders.quad, .primitives = .quads, .frag_storage = 2, .samplers = 0 },
    .mono_sprite = .{ .program = shaders.mono_sprite, .primitives = .mono_sprites, .frag_storage = 1, .samplers = 1 },
    .poly_sprite = .{ .program = shaders.poly_sprite, .primitives = .poly_sprites, .frag_storage = 1, .samplers = 1 },
});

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
    var info = std.mem.zeroes(c.SDL_GPUSamplerCreateInfo);
    info.min_filter = c.SDL_GPU_FILTER_LINEAR;
    info.mag_filter = c.SDL_GPU_FILTER_LINEAR;
    info.mipmap_mode = c.SDL_GPU_SAMPLERMIPMAPMODE_NEAREST;
    info.address_mode_u = c.SDL_GPU_SAMPLERADDRESSMODE_CLAMP_TO_EDGE;
    info.address_mode_v = c.SDL_GPU_SAMPLERADDRESSMODE_CLAMP_TO_EDGE;
    info.address_mode_w = c.SDL_GPU_SAMPLERADDRESSMODE_CLAMP_TO_EDGE;
    const sampler = c.SDL_CreateGPUSampler(device, &info) orelse return error.Pipeline;
    return .{
        .device = device,
        .window = window,
        .format = format,
        .pipelines = pipelines,
        .sampler = sampler,
        .atlas_pages = .init(gpa, device),
    };
}

pub fn deinit(self: *Renderer) void {
    _ = c.SDL_WaitForGPUIdle(self.device);
    for (&self.buffers) |*b| b.release(self.device);
    if (self.upload) |u| c.SDL_ReleaseGPUTransferBuffer(self.device, u);
    self.atlas_pages.deinit();
    c.SDL_ReleaseGPUSampler(self.device, self.sampler);
    for (self.pipelines.values) |pl| c.SDL_ReleaseGPUGraphicsPipeline(self.device, pl);
    if (self.window) |w| c.SDL_ReleaseWindowFromGPUDevice(self.device, w);
    c.SDL_DestroyGPUDevice(self.device);
}

pub fn driverName(self: *const Renderer) [*:0]const u8 {
    return c.SDL_GetGPUDeviceDriver(self.device);
}

/// The sprite atlas. Valid while the renderer stays at this address.
pub fn atlas(self: *Renderer) scene_mod.Atlas {
    return self.atlas_pages.interface();
}

/// Draws a finished scene to the window and presents it.
pub fn draw(self: *Renderer, scene: *const Scene, clear: Color, scale: f32) Error!void {
    const cmd = c.SDL_AcquireGPUCommandBuffer(self.device) orelse return error.Frame;
    var target: ?*c.SDL_GPUTexture = null;
    var width: u32 = 0;
    var height: u32 = 0;
    if (!c.SDL_WaitAndAcquireGPUSwapchainTexture(cmd, self.window, &target, &width, &height)) {
        _ = c.SDL_CancelGPUCommandBuffer(cmd);
        return error.Frame;
    }
    const texture = target orelse {
        _ = c.SDL_SubmitGPUCommandBuffer(cmd);
        return;
    };
    try self.encode(cmd, scene, texture, .{ width, height }, clear, scale);
    if (!c.SDL_SubmitGPUCommandBuffer(cmd)) return error.Frame;
}

/// Renders a finished scene offscreen and returns its pixels as straight RGBA8, row-major.
pub fn snapshot(self: *Renderer, gpa: std.mem.Allocator, scene: *const Scene, size: [2]u32, clear: Color, scale: f32) (Error || std.mem.Allocator.Error)![]u8 {
    var tex_info = std.mem.zeroes(c.SDL_GPUTextureCreateInfo);
    tex_info.type = c.SDL_GPU_TEXTURETYPE_2D;
    tex_info.format = self.format;
    tex_info.usage = c.SDL_GPU_TEXTUREUSAGE_COLOR_TARGET;
    tex_info.width = size[0];
    tex_info.height = size[1];
    tex_info.layer_count_or_depth = 1;
    tex_info.num_levels = 1;
    const texture = c.SDL_CreateGPUTexture(self.device, &tex_info) orelse return error.Texture;
    defer c.SDL_ReleaseGPUTexture(self.device, texture);

    const bytes = size[0] * size[1] * 4;
    const dl_info: c.SDL_GPUTransferBufferCreateInfo = .{ .usage = c.SDL_GPU_TRANSFERBUFFERUSAGE_DOWNLOAD, .size = bytes, .props = 0 };
    const download = c.SDL_CreateGPUTransferBuffer(self.device, &dl_info) orelse return error.Buffer;
    defer c.SDL_ReleaseGPUTransferBuffer(self.device, download);

    const cmd = c.SDL_AcquireGPUCommandBuffer(self.device) orelse return error.Frame;
    try self.encode(cmd, scene, texture, size, clear, scale);
    const copy = c.SDL_BeginGPUCopyPass(cmd) orelse return error.Frame;
    var region = std.mem.zeroes(c.SDL_GPUTextureRegion);
    region.texture = texture;
    region.w = size[0];
    region.h = size[1];
    region.d = 1;
    const dst: c.SDL_GPUTextureTransferInfo = .{ .transfer_buffer = download, .offset = 0, .pixels_per_row = size[0], .rows_per_layer = size[1] };
    c.SDL_DownloadFromGPUTexture(copy, &region, &dst);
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

fn encode(self: *Renderer, cmd: *c.SDL_GPUCommandBuffer, scene: *const Scene, texture: *c.SDL_GPUTexture, size: [2]u32, clear: Color, scale: f32) Error!void {
    try self.uploadScene(cmd, scene);

    var color = std.mem.zeroes(c.SDL_GPUColorTargetInfo);
    color.texture = texture;
    const k = clear;
    color.clear_color = .{ .r = k.r * k.a, .g = k.g * k.a, .b = k.b * k.a, .a = k.a };
    color.load_op = c.SDL_GPU_LOADOP_CLEAR;
    color.store_op = c.SDL_GPU_STOREOP_STORE;
    const pass = c.SDL_BeginGPURenderPass(cmd, &color, 1, null) orelse return error.Frame;

    // SV_InstanceID ignores a draw's first instance on D3D12, so the batch offset is a uniform.
    var globals: Globals = .{ .viewport = .{ @floatFromInt(size[0]), @floatFromInt(size[1]) }, .scale = scale };
    const frag = [_]?*c.SDL_GPUBuffer{ self.buffer(.clips), self.buffer(.stops) };
    for (scene.batches.items) |batch| {
        const layout = layouts.get(batch.kind);
        c.SDL_BindGPUGraphicsPipeline(pass, self.pipelines.get(batch.kind));
        const vert = [_]?*c.SDL_GPUBuffer{ self.buffer(layout.primitives), self.buffer(.transforms) };
        c.SDL_BindGPUVertexStorageBuffers(pass, 0, &vert, vert.len);
        c.SDL_BindGPUFragmentStorageBuffers(pass, 0, &frag, layout.frag_storage);
        if (layout.samplers > 0) {
            const binding: c.SDL_GPUTextureSamplerBinding = .{ .texture = self.atlas_pages.texture(batch.texture), .sampler = self.sampler };
            c.SDL_BindGPUFragmentSamplers(pass, 0, &binding, 1);
        }
        globals.first_instance = batch.start;
        c.SDL_PushGPUVertexUniformData(cmd, 0, &globals, @sizeOf(Globals));
        c.SDL_DrawGPUPrimitives(pass, 6, batch.count, 0, 0);
    }
    c.SDL_EndGPURenderPass(pass);
    self.atlas_pages.endFrame();
}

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

fn createPipeline(device: *c.SDL_GPUDevice, format: c.SDL_GPUTextureFormat, layout: Layout) Error!*c.SDL_GPUGraphicsPipeline {
    const vert = try createShader(device, layout.program.vert, c.SDL_GPU_SHADERSTAGE_VERTEX, 2, 1, 0);
    defer c.SDL_ReleaseGPUShader(device, vert);
    const frag = try createShader(device, layout.program.frag, c.SDL_GPU_SHADERSTAGE_FRAGMENT, layout.frag_storage, 0, layout.samplers);
    defer c.SDL_ReleaseGPUShader(device, frag);

    var target = std.mem.zeroes(c.SDL_GPUColorTargetDescription);
    target.format = format;
    target.blend_state.enable_blend = true;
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
