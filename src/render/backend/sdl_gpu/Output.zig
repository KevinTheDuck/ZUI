//! What a renderer has of its own on the GPU: its window's images, and the buffers its scenes are
//! drawn from.

const std = @import("std");
const c = @import("sdl3");
const Color = @import("core").Color;
const trace = @import("trace");
const scene_mod = @import("scene");
const Scene = scene_mod.Scene;
const Window = @import("platform").Window;
const Device = @import("Device.zig");
const told = @import("../../frame.zig");

const Output = @This();
const Error = Device.Error;
const Texture = Device.Texture;
const Table = told.Table;

device: *Device,
window: ?*c.SDL_Window,
format: c.SDL_GPUTextureFormat,
pipelines: *const Device.Pipelines,
buffers: [told.table_count]Storage = @splat(.{}),
upload: ?*c.SDL_GPUTransferBuffer = null,
upload_capacity: u32 = 0,

const BlurParams = extern struct {
    step: [2]f32,
    sigma: f32,
    _pad: f32 = 0,
};

pub fn init(device: *Device, window: ?Window) Error!Output {
    const handle = if (window) |w| w.handle else null;
    if (handle) |h| if (!c.SDL_ClaimWindowForGPUDevice(device.handle, h)) return error.ClaimWindow;
    errdefer if (handle) |h| c.SDL_ReleaseWindowFromGPUDevice(device.handle, h);
    const format = if (handle) |h| c.SDL_GetGPUSwapchainTextureFormat(device.handle, h) else Device.rgba;
    return .{ .device = device, .window = handle, .format = format, .pipelines = try device.pipelines(format) };
}

/// Waits until the GPU is done with all it was given.
pub fn wait(self: *Output) void {
    _ = c.SDL_WaitForGPUIdle(self.device.handle);
}

pub fn deinit(self: *Output) void {
    const gpu = self.device.handle;
    for (&self.buffers) |*b| b.release(gpu);
    if (self.upload) |u| c.SDL_ReleaseGPUTransferBuffer(gpu, u);
    if (self.window) |w| c.SDL_ReleaseWindowFromGPUDevice(gpu, w);
}

pub fn texture(self: *Output, use: told.Use, w: u32, h: u32) Error!Texture {
    return if (use == .target) self.device.formatted(self.format, use, w, h) else self.device.texture(use, w, h);
}

/// Starts a frame: `submit` or `cancel` it.
pub fn begin(self: *Output) Error!Frame {
    return .{ .out = self, .cmd = c.SDL_AcquireGPUCommandBuffer(self.device.handle) orelse return error.Frame };
}

pub const Frame = struct {
    out: *Output,
    /// Null once handed to the GPU or given up.
    cmd: ?*c.SDL_GPUCommandBuffer,
    /// With a window's image taken it can no longer be canceled, only submitted as it is.
    taken: bool = false,
    /// How long it waited for the window's next image and to be handed over.
    waited_ns: u64 = 0,

    pub fn cancel(self: *Frame) void {
        const cmd = self.cmd orelse return;
        self.cmd = null;
        _ = if (self.taken) c.SDL_SubmitGPUCommandBuffer(cmd) else c.SDL_CancelGPUCommandBuffer(cmd);
    }

    /// Hands the GPU the frame, and with it the atlas's uploads.
    pub fn submit(self: *Frame) Error!void {
        const cmd = self.cmd.?;
        self.cmd = null;
        const asked = c.SDL_GetTicksNS();
        if (!c.SDL_SubmitGPUCommandBuffer(cmd)) return error.Frame;
        self.out.device.atlas_pages.uploaded();
        // Some drivers hold a frame back here instead.
        self.waited_ns += c.SDL_GetTicksNS() - asked;
    }

    /// As `submit`, then waits and copies `size` pixels of `from` to `pixels`, as RGBA.
    pub fn read(self: *Frame, from: Texture, size: [2]u32, pixels: []u8) Error!void {
        const device = self.out.device.handle;
        const info: c.SDL_GPUTransferBufferCreateInfo = .{ .usage = c.SDL_GPU_TRANSFERBUFFERUSAGE_DOWNLOAD, .size = @intCast(pixels.len), .props = 0 };
        const download = c.SDL_CreateGPUTransferBuffer(device, &info) orelse return error.Buffer;
        defer c.SDL_ReleaseGPUTransferBuffer(device, download);
        const copying = c.SDL_BeginGPUCopyPass(self.cmd) orelse return error.Frame;
        var src = std.mem.zeroes(c.SDL_GPUTextureRegion);
        src.texture = from;
        src.w = size[0];
        src.h = size[1];
        src.d = 1;
        const dst: c.SDL_GPUTextureTransferInfo = .{ .transfer_buffer = download, .offset = 0, .pixels_per_row = size[0], .rows_per_layer = size[1] };
        c.SDL_DownloadFromGPUTexture(copying, &src, &dst);
        c.SDL_EndGPUCopyPass(copying);
        const cmd = self.cmd.?;
        self.cmd = null;
        const fence = c.SDL_SubmitGPUCommandBufferAndAcquireFence(cmd) orelse return error.Frame;
        self.out.device.atlas_pages.uploaded();
        defer c.SDL_ReleaseGPUFence(device, fence);
        if (!c.SDL_WaitForGPUFences(device, true, &fence, 1)) return error.Frame;
        const mapped: [*]const u8 = @ptrCast(c.SDL_MapGPUTransferBuffer(device, download, false) orelse return error.Buffer);
        @memcpy(pixels, mapped[0..pixels.len]);
        c.SDL_UnmapGPUTransferBuffer(device, download);
        if (self.out.format == c.SDL_GPU_TEXTUREFORMAT_B8G8R8A8_UNORM) {
            var i: usize = 0;
            while (i < pixels.len) : (i += 4) std.mem.swap(u8, &pixels[i], &pixels[i + 2]);
        }
    }

    /// The window's next image and its size, or null when it has no room to draw in. Waits for the
    /// display's refresh, and the frame before last done on the GPU.
    pub fn screen(self: *Frame) Error!?struct { texture: Texture, size: [2]u32, age: u32 } {
        const z = trace.zone(@src(), "acquire");
        defer z.end();
        var target: ?Texture = null;
        var size: [2]u32 = .{ 0, 0 };
        const asked = c.SDL_GetTicksNS();
        const acquired = c.SDL_WaitAndAcquireGPUSwapchainTexture(self.cmd, self.out.window, &target, &size[0], &size[1]);
        self.waited_ns += c.SDL_GetTicksNS() - asked;
        if (!acquired) return error.Frame;
        self.taken = true;
        // Only Vulkan's images keep what they showed (see tools/sdl_vulkan.zig).
        const age = c.SDL_GetNumberProperty(c.SDL_GetWindowProperties(self.out.window), "zui.image_age", 0);
        return .{ .texture = target orelse return null, .size = size, .age = @intCast(age) };
    }

    /// Uploads the atlas's new tiles and the scene.
    pub fn upload(self: *Frame, scene: *const Scene) Error!void {
        const out = self.out;
        const device = out.device.handle;
        const data = told.tables(scene);
        var total: u32 = 0;
        for (data, &out.buffers) |bytes, *storage| {
            // Every binding needs a buffer, even for a kind the scene does not use.
            try storage.ensure(device, @intCast(@max(bytes.len, 1)));
            total += @intCast(bytes.len);
        }
        const copying = c.SDL_BeginGPUCopyPass(self.cmd) orelse return error.Buffer;
        defer c.SDL_EndGPUCopyPass(copying);
        try out.device.uploadTiles(copying);
        if (total == 0) return;
        try out.ensureUpload(total);

        const mapped: [*]u8 = @ptrCast(c.SDL_MapGPUTransferBuffer(device, out.upload, true) orelse return error.Buffer);
        var offset: u32 = 0;
        for (data) |bytes| {
            @memcpy(mapped[offset..][0..bytes.len], bytes);
            offset += @intCast(bytes.len);
        }
        c.SDL_UnmapGPUTransferBuffer(device, out.upload);

        offset = 0;
        for (data, out.buffers) |bytes, storage| {
            if (bytes.len > 0) {
                const src: c.SDL_GPUTransferBufferLocation = .{ .transfer_buffer = out.upload, .offset = offset };
                const dst: c.SDL_GPUBufferRegion = .{ .buffer = storage.buffer, .offset = 0, .size = @intCast(bytes.len) };
                c.SDL_UploadToGPUBuffer(copying, &src, &dst, true);
            }
            offset += @intCast(bytes.len);
        }
    }

    /// Starts or, without `clear`, resumes drawing on `on`. `depth` is kept for the pass after
    /// this one only when it `resumes`.
    pub fn pass(self: *Frame, on: Texture, depth: ?Texture, clear: ?Color, resumes: bool) Error!Pass {
        var info = std.mem.zeroes(c.SDL_GPUColorTargetInfo);
        info.texture = on;
        if (clear) |k| {
            info.clear_color = .{ .r = k.r * k.a, .g = k.g * k.a, .b = k.b * k.a, .a = k.a };
            info.load_op = c.SDL_GPU_LOADOP_CLEAR;
        } else info.load_op = c.SDL_GPU_LOADOP_LOAD;
        info.store_op = c.SDL_GPU_STOREOP_STORE;
        const cmd = self.cmd.?;
        const d = depth orelse return .{ .out = self.out, .cmd = cmd, .handle = c.SDL_BeginGPURenderPass(cmd, &info, 1, null) orelse return error.Frame };
        var depth_info = std.mem.zeroes(c.SDL_GPUDepthStencilTargetInfo);
        depth_info.texture = d;
        depth_info.clear_depth = 1;
        depth_info.load_op = if (clear != null) c.SDL_GPU_LOADOP_CLEAR else c.SDL_GPU_LOADOP_LOAD;
        depth_info.store_op = if (resumes) c.SDL_GPU_STOREOP_STORE else c.SDL_GPU_STOREOP_DONT_CARE;
        depth_info.stencil_load_op = c.SDL_GPU_LOADOP_DONT_CARE;
        depth_info.stencil_store_op = c.SDL_GPU_STOREOP_DONT_CARE;
        return .{ .out = self.out, .cmd = cmd, .handle = c.SDL_BeginGPURenderPass(cmd, &info, 1, &depth_info) orelse return error.Frame };
    }

    /// Copies `size` pixels at `at` of `from` to the top left of `to`.
    pub fn copy(self: *Frame, from: Texture, at: [2]u32, to: Texture, size: [2]u32) Error!void {
        const copying = c.SDL_BeginGPUCopyPass(self.cmd) orelse return error.Frame;
        c.SDL_CopyGPUTextureToTexture(copying, &location(from, at), &location(to, .{ 0, 0 }), size[0], size[1], 1, false);
        c.SDL_EndGPUCopyPass(copying);
    }

    /// Stretches `size` pixels at `at` of `from` over all of `to`, which is `to_size`.
    pub fn stretch(self: *Frame, from: Texture, at: [2]u32, size: [2]u32, to: Texture, to_size: [2]u32) void {
        var blit = std.mem.zeroes(c.SDL_GPUBlitInfo);
        blit.source = region(from, at, size);
        blit.destination = region(to, .{ 0, 0 }, to_size);
        blit.load_op = c.SDL_GPU_LOADOP_DONT_CARE;
        blit.filter = c.SDL_GPU_FILTER_LINEAR;
        c.SDL_BlitGPUTexture(self.cmd, &blit);
    }

    /// Puts all of `from`, which is `size`, at `at` of `to`, the window's image, and leaves the rest
    /// of that as it is.
    pub fn show(self: *Frame, from: Texture, to: Texture, at: [2]u32, size: [2]u32) void {
        var blit = std.mem.zeroes(c.SDL_GPUBlitInfo);
        blit.source = region(from, .{ 0, 0 }, size);
        blit.destination = region(to, at, size);
        blit.load_op = c.SDL_GPU_LOADOP_LOAD;
        blit.filter = c.SDL_GPU_FILTER_NEAREST;
        c.SDL_BlitGPUTexture(self.cmd, &blit);
    }

    /// Blurs all of `from` into `to` along `step`, one of its pixels.
    pub fn blur(self: *Frame, from: Texture, to: Texture, step: [2]f32, sigma: f32) Error!void {
        const on = try self.over(to);
        c.SDL_BindGPUGraphicsPipeline(on, self.out.pipelines.blur);
        const binding: c.SDL_GPUTextureSamplerBinding = .{ .texture = from, .sampler = self.out.device.mirror_sampler };
        c.SDL_BindGPUFragmentSamplers(on, 0, &binding, 1);
        const params: BlurParams = .{ .step = step, .sigma = sigma };
        c.SDL_PushGPUFragmentUniformData(self.cmd, 0, &params, @sizeOf(BlurParams));
        c.SDL_DrawGPUPrimitives(on, 3, 1, 0, 0);
        c.SDL_EndGPURenderPass(on);
    }

    /// Colors all of `to` with an app's shader.
    pub fn shade(self: *Frame, to: Texture, shader: *const scene_mod.Shader, box: told.ShaderBox) Error!void {
        const pipeline = try self.out.device.shaderPipeline(shader, Device.rgba);
        const on = try self.over(to);
        c.SDL_BindGPUGraphicsPipeline(on, pipeline);
        c.SDL_PushGPUFragmentUniformData(self.cmd, 0, &box, @sizeOf(told.ShaderBox));
        c.SDL_DrawGPUPrimitives(on, 3, 1, 0, 0);
        c.SDL_EndGPURenderPass(on);
    }

    fn over(self: *Frame, to: Texture) Error!*c.SDL_GPURenderPass {
        var info = std.mem.zeroes(c.SDL_GPUColorTargetInfo);
        info.texture = to;
        info.load_op = c.SDL_GPU_LOADOP_DONT_CARE;
        info.store_op = c.SDL_GPU_STOREOP_STORE;
        return c.SDL_BeginGPURenderPass(self.cmd, &info, 1, null) orelse error.Frame;
    }

    /// Has the app draw on `to` itself.
    pub fn hand(self: *Frame, to: Texture, s: *const scene_mod.Surface, scale: f32) void {
        const d = s.source.draw;
        const device = self.out.device;
        var gpu: scene_mod.Gpu = .{ .device = device.handle, .commands = self.cmd.?, .texture = to, .width = s.size[0], .height = s.size[1], .scale = scale, .now_ms = d.now_ms, .restarts = device.restarts };
        d.f(d.ctx, &gpu);
    }

    /// Replaces all of `to`.
    pub fn write(self: *Frame, to: Texture, size: [2]u32, rgba: []const u8) Error!void {
        const device = self.out.device.handle;
        const info: c.SDL_GPUTransferBufferCreateInfo = .{ .usage = c.SDL_GPU_TRANSFERBUFFERUSAGE_UPLOAD, .size = @intCast(rgba.len), .props = 0 };
        const buffer = c.SDL_CreateGPUTransferBuffer(device, &info) orelse return error.Buffer;
        // Kept by the GPU until the copy is done.
        defer c.SDL_ReleaseGPUTransferBuffer(device, buffer);
        const mapped: [*]u8 = @ptrCast(c.SDL_MapGPUTransferBuffer(device, buffer, false) orelse return error.Buffer);
        @memcpy(mapped[0..rgba.len], rgba);
        c.SDL_UnmapGPUTransferBuffer(device, buffer);
        const copying = c.SDL_BeginGPUCopyPass(self.cmd) orelse return error.Buffer;
        defer c.SDL_EndGPUCopyPass(copying);
        const from: c.SDL_GPUTextureTransferInfo = .{ .transfer_buffer = buffer, .offset = 0, .pixels_per_row = size[0], .rows_per_layer = size[1] };
        var into = std.mem.zeroes(c.SDL_GPUTextureRegion);
        into.texture = to;
        into.w = size[0];
        into.h = size[1];
        into.d = 1;
        c.SDL_UploadToGPUTexture(copying, &from, &into, true);
    }
};

pub const Pass = struct {
    out: *const Output,
    cmd: *c.SDL_GPUCommandBuffer,
    handle: *c.SDL_GPURenderPass,

    pub fn end(self: Pass) void {
        c.SDL_EndGPURenderPass(self.handle);
    }

    /// Draws `count` covers, those that hide something or `bare` ones, from `globals.first_instance`.
    pub fn covers(self: Pass, globals: *const told.Globals, count: u32, bare: bool) void {
        const vert = [_]?*c.SDL_GPUBuffer{self.buffer(.covers)};
        c.SDL_BindGPUVertexStorageBuffers(self.handle, 0, &vert, vert.len);
        c.SDL_BindGPUGraphicsPipeline(self.handle, if (bare) self.out.pipelines.bare_cover else self.out.pipelines.cover);
        c.SDL_PushGPUVertexUniformData(self.cmd, 0, globals, @sizeOf(told.Globals));
        c.SDL_DrawGPUPrimitives(self.handle, 6, count, 0, 0);
    }

    /// Draws `count` primitives from `globals.first_instance`; sprites from `sprites`.
    pub fn batch(self: Pass, kind: Scene.Kind, globals: *const told.Globals, count: u32, sprites: ?Texture, sampling: told.Sampling) void {
        const layout = Device.layouts.get(kind);
        c.SDL_BindGPUGraphicsPipeline(self.handle, self.out.pipelines.kinds.get(kind));
        const vert = [_]?*c.SDL_GPUBuffer{ self.buffer(layout.primitives), self.buffer(.transforms) };
        c.SDL_BindGPUVertexStorageBuffers(self.handle, 0, &vert, vert.len);
        const frag = [_]?*c.SDL_GPUBuffer{ self.buffer(.clips), self.buffer(.stops) };
        c.SDL_BindGPUFragmentStorageBuffers(self.handle, 0, &frag, layout.frag_storage);
        if (layout.samplers > 0) {
            const binding: c.SDL_GPUTextureSamplerBinding = .{ .texture = sprites, .sampler = switch (sampling) {
                .smooth => self.out.device.sampler,
                .sharp => self.out.device.sharp_sampler,
            } };
            c.SDL_BindGPUFragmentSamplers(self.handle, 0, &binding, 1);
        }
        c.SDL_PushGPUVertexUniformData(self.cmd, 0, globals, @sizeOf(told.Globals));
        c.SDL_DrawGPUPrimitives(self.handle, layout.vertices, count, 0, 0);
    }

    fn buffer(self: Pass, which: Table) ?*c.SDL_GPUBuffer {
        return self.out.buffers[@backingInt(which)].buffer;
    }
};

fn region(texture_: Texture, at: [2]u32, size: [2]u32) c.SDL_GPUBlitRegion {
    var r = std.mem.zeroes(c.SDL_GPUBlitRegion);
    r.texture = texture_;
    r.x, r.y = at;
    r.w, r.h = size;
    return r;
}

fn location(texture_: Texture, at: [2]u32) c.SDL_GPUTextureLocation {
    var l = std.mem.zeroes(c.SDL_GPUTextureLocation);
    l.texture = texture_;
    l.x, l.y = at;
    return l;
}

fn ensureUpload(self: *Output, bytes: u32) Error!void {
    if (bytes <= self.upload_capacity) return;
    const capacity = growTo(bytes);
    if (self.upload) |u| {
        c.SDL_ReleaseGPUTransferBuffer(self.device.handle, u);
        self.upload = null;
        self.upload_capacity = 0;
    }
    const info: c.SDL_GPUTransferBufferCreateInfo = .{ .usage = c.SDL_GPU_TRANSFERBUFFERUSAGE_UPLOAD, .size = capacity, .props = 0 };
    self.upload = c.SDL_CreateGPUTransferBuffer(self.device.handle, &info) orelse return error.Buffer;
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
