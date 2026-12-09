const std = @import("std");
const c = @import("sdl3");
const Color = @import("core").Color;
const Scene = @import("scene").Scene;
const Window = @import("platform").Window;
const shaders = @import("shaders.zig");

const Renderer = @This();

device: *c.SDL_GPUDevice,
window: *c.SDL_Window,
quad_pipeline: *c.SDL_GPUGraphicsPipeline,
shadow_pipeline: *c.SDL_GPUGraphicsPipeline,
quads: Storage = .{},
shadows: Storage = .{},
upload: ?*c.SDL_GPUTransferBuffer = null,
upload_capacity: u32 = 0,

pub const Error = error{ GpuDevice, ClaimWindow, Shader, Pipeline, Buffer, Frame };

const Globals = extern struct {
    viewport: [2]f32,
    scale: f32,
    first_instance: u32 = 0,
};

pub fn init(window: Window) Error!Renderer {
    const device = c.SDL_CreateGPUDevice(shaders.formats, false, null) orelse return error.GpuDevice;
    errdefer c.SDL_DestroyGPUDevice(device);
    if (!c.SDL_ClaimWindowForGPUDevice(device, window.handle)) return error.ClaimWindow;
    errdefer c.SDL_ReleaseWindowFromGPUDevice(device, window.handle);
    const format = c.SDL_GetGPUSwapchainTextureFormat(device, window.handle);
    const quad = try createPipeline(device, format, shaders.quad);
    errdefer c.SDL_ReleaseGPUGraphicsPipeline(device, quad);
    const shadow = try createPipeline(device, format, shaders.shadow);
    return .{ .device = device, .window = window.handle, .quad_pipeline = quad, .shadow_pipeline = shadow };
}

pub fn deinit(self: *Renderer) void {
    _ = c.SDL_WaitForGPUIdle(self.device);
    self.quads.release(self.device);
    self.shadows.release(self.device);
    if (self.upload) |u| c.SDL_ReleaseGPUTransferBuffer(self.device, u);
    c.SDL_ReleaseGPUGraphicsPipeline(self.device, self.quad_pipeline);
    c.SDL_ReleaseGPUGraphicsPipeline(self.device, self.shadow_pipeline);
    c.SDL_ReleaseWindowFromGPUDevice(self.device, self.window);
    c.SDL_DestroyGPUDevice(self.device);
}

pub fn driverName(self: *const Renderer) [*:0]const u8 {
    return c.SDL_GetGPUDeviceDriver(self.device);
}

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

    try self.uploadScene(cmd, scene);

    var color = std.mem.zeroes(c.SDL_GPUColorTargetInfo);
    color.texture = texture;
    color.clear_color = .{ .r = clear.r, .g = clear.g, .b = clear.b, .a = clear.a };
    color.load_op = c.SDL_GPU_LOADOP_CLEAR;
    color.store_op = c.SDL_GPU_STOREOP_STORE;
    const pass = c.SDL_BeginGPURenderPass(cmd, &color, 1, null) orelse return error.Frame;

    // SV_InstanceID ignores a draw's first instance on D3D12, so the batch offset is a uniform.
    var globals: Globals = .{ .viewport = .{ @floatFromInt(width), @floatFromInt(height) }, .scale = scale };
    for (scene.batches.items) |batch| {
        const pipeline, const buffer = switch (batch.kind) {
            .quad => .{ self.quad_pipeline, self.quads.buffer },
            .shadow => .{ self.shadow_pipeline, self.shadows.buffer },
        };
        globals.first_instance = batch.start;
        c.SDL_BindGPUGraphicsPipeline(pass, pipeline);
        c.SDL_BindGPUVertexStorageBuffers(pass, 0, &buffer, 1);
        c.SDL_PushGPUVertexUniformData(cmd, 0, &globals, @sizeOf(Globals));
        c.SDL_DrawGPUPrimitives(pass, 6, batch.count, 0, 0);
    }

    c.SDL_EndGPURenderPass(pass);
    if (!c.SDL_SubmitGPUCommandBuffer(cmd)) return error.Frame;
}

fn uploadScene(self: *Renderer, cmd: *c.SDL_GPUCommandBuffer, scene: *const Scene) Error!void {
    const shadow_bytes = std.mem.sliceAsBytes(scene.shadows.items);
    const quad_bytes = std.mem.sliceAsBytes(scene.quads.items);
    const total: u32 = @intCast(shadow_bytes.len + quad_bytes.len);
    if (total == 0) return;

    try self.shadows.ensure(self.device, @intCast(shadow_bytes.len));
    try self.quads.ensure(self.device, @intCast(quad_bytes.len));
    try self.ensureUpload(total);

    const mapped: [*]u8 = @ptrCast(c.SDL_MapGPUTransferBuffer(self.device, self.upload, true) orelse return error.Buffer);
    @memcpy(mapped[0..shadow_bytes.len], shadow_bytes);
    @memcpy(mapped[shadow_bytes.len..total], quad_bytes);
    c.SDL_UnmapGPUTransferBuffer(self.device, self.upload);

    const copy = c.SDL_BeginGPUCopyPass(cmd) orelse return error.Buffer;
    copyRegion(copy, self.upload.?, 0, self.shadows.buffer, shadow_bytes.len);
    copyRegion(copy, self.upload.?, @intCast(shadow_bytes.len), self.quads.buffer, quad_bytes.len);
    c.SDL_EndGPUCopyPass(copy);
}

fn copyRegion(copy: *c.SDL_GPUCopyPass, upload: *c.SDL_GPUTransferBuffer, offset: u32, buffer: ?*c.SDL_GPUBuffer, len: usize) void {
    if (len == 0) return;
    const src: c.SDL_GPUTransferBufferLocation = .{ .transfer_buffer = upload, .offset = offset };
    const dst: c.SDL_GPUBufferRegion = .{ .buffer = buffer, .offset = 0, .size = @intCast(len) };
    c.SDL_UploadToGPUBuffer(copy, &src, &dst, true);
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

fn createPipeline(device: *c.SDL_GPUDevice, format: c.SDL_GPUTextureFormat, program: shaders.Program) Error!*c.SDL_GPUGraphicsPipeline {
    const vert = try createShader(device, program.vert, c.SDL_GPU_SHADERSTAGE_VERTEX, 1, 1);
    defer c.SDL_ReleaseGPUShader(device, vert);
    const frag = try createShader(device, program.frag, c.SDL_GPU_SHADERSTAGE_FRAGMENT, 0, 0);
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

fn createShader(device: *c.SDL_GPUDevice, stage: shaders.Stage, kind: c.SDL_GPUShaderStage, storage_buffers: u32, uniform_buffers: u32) Error!*c.SDL_GPUShader {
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
    return c.SDL_CreateGPUShader(device, &info) orelse error.Shader;
}
