//! A GPU and what every window drawn with it shares: pipelines, samplers and the sprite atlas,
//! so a glyph rasterized for one window is drawn from the same page in all of them.
//! `Renderer.init` makes one for a single window; apps with several windows make one and pass
//! it to `Renderer.initShared` for each.

const std = @import("std");
const builtin = @import("builtin");
const c = @import("sdl3");
const environ = @import("core").environ;
const scene_mod = @import("scene");
const Scene = scene_mod.Scene;
const shaders = @import("../../shaders.zig");
const Atlas = @import("../../Atlas.zig");
const told = @import("../../frame.zig");
const options = @import("../../options.zig");

const Device = @This();

pub const Gpu = options.Gpu;
pub const Options = options.Options;
pub const Error = options.Error;
pub const Texture = *c.SDL_GPUTexture;

gpa: std.mem.Allocator,
handle: *c.SDL_GPUDevice,
software: bool,
sampler: *c.SDL_GPUSampler,
mirror_sampler: *c.SDL_GPUSampler,
/// Takes the nearest pixel: sharp squares when stretched.
sharp_sampler: *c.SDL_GPUSampler,
atlas_pages: Atlas,
tiles: ?*c.SDL_GPUTransferBuffer = null,
tiles_capacity: u32 = 0,
/// One set per target format the device has drawn to.
sets: std.ArrayList(*Pipelines) = .empty,
/// The apps' own shaders, by where they are kept.
custom: std.AutoHashMapUnmanaged(*const scene_mod.Shader, *c.SDL_GPUGraphicsPipeline) = .empty,
/// Of work long done, which reads as not done once the device is lost.
fences: Fences,
lost: bool = false,
/// How many devices the app lost before this one.
restarts: u32 = 0,

/// What everything but windows is drawn to.
pub const rgba = c.SDL_GPU_TEXTUREFORMAT_R8G8B8A8_UNORM;
/// Tells what a cover hides from what is over it: every GPU has it.
const depth_format = c.SDL_GPU_TEXTUREFORMAT_D16_UNORM;

/// The pipelines drawing to one target format.
pub const Pipelines = struct {
    format: c.SDL_GPUTextureFormat,
    kinds: std.EnumArray(Scene.Kind, *c.SDL_GPUGraphicsPipeline),
    cover: *c.SDL_GPUGraphicsPipeline,
    /// For covers with nothing under them to hide: remembering where they are costs time.
    bare_cover: *c.SDL_GPUGraphicsPipeline,
    blur: *c.SDL_GPUGraphicsPipeline,
};

pub const Layout = struct {
    program: shaders.Program,
    primitives: told.Table = .quads,
    vertices: u32 = 6,
    vert_storage: u32 = 2,
    vert_uniforms: u32 = 1,
    frag_storage: u32 = 0,
    frag_uniforms: u32 = 0,
    samplers: u32 = 0,
    blend: bool = true,
    depth: Depth = .none,

    /// Whether it draws where no cover is over it, or is one.
    const Depth = enum { none, tests, writes };
};

pub const layouts = std.EnumArray(Scene.Kind, Layout).init(.{
    .shadow = .{ .program = shaders.shadow, .primitives = .shadows, .vertices = 24, .frag_storage = 1, .depth = .tests },
    .quad = .{ .program = shaders.quad, .primitives = .quads, .vertices = 24, .frag_storage = 2, .depth = .tests },
    .mono_sprite = .{ .program = shaders.mono_sprite, .primitives = .mono_sprites, .frag_storage = 1, .samplers = 1, .depth = .tests },
    .poly_sprite = .{ .program = shaders.poly_sprite, .primitives = .poly_sprites, .frag_storage = 1, .samplers = 1, .depth = .tests },
});

const cover_layout: Layout = .{ .program = shaders.cover, .vert_storage = 1, .blend = false, .depth = .writes };
const bare_cover_layout: Layout = .{ .program = shaders.cover, .vert_storage = 1, .blend = false, .depth = .tests };
const blur_layout: Layout = .{ .program = shaders.blur, .vert_storage = 0, .vert_uniforms = 0, .frag_uniforms = 1, .samplers = 1, .blend = false };

/// Opens the GPU `opts` picks. Destroy it after the renderers drawing with it.
pub fn create(gpa: std.mem.Allocator, opts: Options) Error!*Device {
    const handle = try createDevice(opts);
    errdefer c.SDL_DestroyGPUDevice(handle);
    const sampler = try createSampler(handle, c.SDL_GPU_SAMPLERADDRESSMODE_CLAMP_TO_EDGE, c.SDL_GPU_FILTER_LINEAR);
    errdefer c.SDL_ReleaseGPUSampler(handle, sampler);
    // Chromium blurs backdrops with mirrored edges.
    const mirror = try createSampler(handle, c.SDL_GPU_SAMPLERADDRESSMODE_MIRRORED_REPEAT, c.SDL_GPU_FILTER_LINEAR);
    errdefer c.SDL_ReleaseGPUSampler(handle, mirror);
    const sharp = try createSampler(handle, c.SDL_GPU_SAMPLERADDRESSMODE_CLAMP_TO_EDGE, c.SDL_GPU_FILTER_NEAREST);
    errdefer c.SDL_ReleaseGPUSampler(handle, sharp);
    const fences = try finished(handle);
    errdefer letGo(handle, fences);
    const self = try gpa.create(Device);
    self.* = .{
        .gpa = gpa,
        .handle = handle,
        .software = isSoftwareName(deviceNameOf(handle)),
        .sampler = sampler,
        .mirror_sampler = mirror,
        .sharp_sampler = sharp,
        .atlas_pages = .init(gpa, self),
        .fences = fences,
    };
    return self;
}

pub fn destroy(self: *Device) void {
    _ = c.SDL_WaitForGPUIdle(self.handle);
    for (self.sets.items) |set| {
        for (set.kinds.values) |pl| c.SDL_ReleaseGPUGraphicsPipeline(self.handle, pl);
        c.SDL_ReleaseGPUGraphicsPipeline(self.handle, set.cover);
        c.SDL_ReleaseGPUGraphicsPipeline(self.handle, set.bare_cover);
        c.SDL_ReleaseGPUGraphicsPipeline(self.handle, set.blur);
        self.gpa.destroy(set);
    }
    self.sets.deinit(self.gpa);
    var custom = self.custom.valueIterator();
    while (custom.next()) |pl| c.SDL_ReleaseGPUGraphicsPipeline(self.handle, pl.*);
    self.custom.deinit(self.gpa);
    self.atlas_pages.deinit();
    if (self.tiles) |t| c.SDL_ReleaseGPUTransferBuffer(self.handle, t);
    if (!self.lost) letGo(self.handle, self.fences);
    c.SDL_ReleaseGPUSampler(self.handle, self.sampler);
    c.SDL_ReleaseGPUSampler(self.handle, self.mirror_sampler);
    c.SDL_ReleaseGPUSampler(self.handle, self.sharp_sampler);
    c.SDL_DestroyGPUDevice(self.handle);
    self.gpa.destroy(self);
}

/// Whether the system took the GPU away, as when its driver restarts. To be asked before drawing:
/// on Direct3D 12, SDL crashes when it is given uniforms with the device gone.
pub fn isLost(self: *Device) bool {
    if (self.lost) return true;
    if (c.SDL_QueryGPUFence(self.handle, self.fences[0])) return false;
    // SDL takes fences to let go of the device, which can make no more. While something holds a
    // lost one, Direct3D gives no other.
    letGo(self.handle, self.fences);
    self.lost = true;
    return true;
}

/// One to ask, one to submit the frame under way with, and one to wait for the end with.
const Fences = [3]*c.SDL_GPUFence;

fn finished(handle: *c.SDL_GPUDevice) Error!Fences {
    var fences: Fences = undefined;
    for (&fences, 0..) |*f, n| {
        errdefer for (fences[0..n]) |made| c.SDL_ReleaseGPUFence(handle, made);
        const cmd = c.SDL_AcquireGPUCommandBuffer(handle) orelse return error.GpuDevice;
        f.* = c.SDL_SubmitGPUCommandBufferAndAcquireFence(cmd) orelse return error.GpuDevice;
    }
    errdefer letGo(handle, fences);
    if (!c.SDL_WaitForGPUFences(handle, true, &fences, fences.len)) return error.GpuDevice;
    return fences;
}

fn letGo(handle: *c.SDL_GPUDevice, fences: Fences) void {
    for (fences) |f| c.SDL_ReleaseGPUFence(handle, f);
}

pub fn texture(self: *Device, use: told.Use, w: u32, h: u32) Error!Texture {
    return self.formatted(switch (use) {
        .target, .surface, .poly => rgba,
        .mono => c.SDL_GPU_TEXTUREFORMAT_R8_UNORM,
        .depth => depth_format,
    }, use, w, h);
}

pub fn formatted(self: *Device, format: c.SDL_GPUTextureFormat, use: told.Use, w: u32, h: u32) Error!Texture {
    var info = std.mem.zeroes(c.SDL_GPUTextureCreateInfo);
    info.type = c.SDL_GPU_TEXTURETYPE_2D;
    info.format = format;
    info.usage = switch (use) {
        .target, .surface => c.SDL_GPU_TEXTUREUSAGE_COLOR_TARGET | c.SDL_GPU_TEXTUREUSAGE_SAMPLER,
        .depth => c.SDL_GPU_TEXTUREUSAGE_DEPTH_STENCIL_TARGET,
        .mono, .poly => c.SDL_GPU_TEXTUREUSAGE_SAMPLER,
    };
    info.width = w;
    info.height = h;
    info.layer_count_or_depth = 1;
    info.num_levels = 1;
    return c.SDL_CreateGPUTexture(self.handle, &info) orelse error.Texture;
}

/// Gone once the GPU is done with it.
pub fn release(self: *Device, old: Texture) void {
    c.SDL_ReleaseGPUTexture(self.handle, old);
}

/// Uploads the atlas's staged tiles in the frame's copy pass, before drawing.
pub fn uploadTiles(self: *Device, copy: *c.SDL_GPUCopyPass) Error!void {
    const pages = &self.atlas_pages;
    if (pages.uploads.items.len == 0) return;
    const bytes = std.math.cast(u32, pages.staging.items.len) orelse return error.Buffer;
    if (bytes > self.tiles_capacity) {
        if (self.tiles) |t| c.SDL_ReleaseGPUTransferBuffer(self.handle, t);
        self.tiles = null;
        self.tiles_capacity = 0;
        const capacity = std.math.ceilPowerOfTwo(u32, @max(bytes, 1 << 16)) catch bytes;
        const info: c.SDL_GPUTransferBufferCreateInfo = .{ .usage = c.SDL_GPU_TRANSFERBUFFERUSAGE_UPLOAD, .size = capacity, .props = 0 };
        self.tiles = c.SDL_CreateGPUTransferBuffer(self.handle, &info) orelse return error.Buffer;
        self.tiles_capacity = capacity;
    }
    const mapped: [*]u8 = @ptrCast(c.SDL_MapGPUTransferBuffer(self.handle, self.tiles, true) orelse return error.Buffer);
    @memcpy(mapped[0..bytes], pages.staging.items);
    c.SDL_UnmapGPUTransferBuffer(self.handle, self.tiles);
    for (pages.uploads.items) |u| {
        const src: c.SDL_GPUTextureTransferInfo = .{ .transfer_buffer = self.tiles, .offset = u.offset, .pixels_per_row = u.w, .rows_per_layer = u.h };
        var dst = std.mem.zeroes(c.SDL_GPUTextureRegion);
        dst.texture = pages.texture(u.page);
        dst.x = u.x;
        dst.y = u.y;
        dst.w = u.w;
        dst.h = u.h;
        dst.d = 1;
        c.SDL_UploadToGPUTexture(copy, &src, &dst, false);
    }
}

/// The sprite atlas every renderer on this device draws from.
pub fn atlas(self: *Device) scene_mod.Atlas {
    return self.atlas_pages.interface();
}

pub fn driverName(self: *const Device) [*:0]const u8 {
    return c.SDL_GetGPUDeviceDriver(self.handle);
}

pub fn deviceName(self: *const Device) [*:0]const u8 {
    return deviceNameOf(self.handle);
}

/// True on a CPU rasterizer (lavapipe, SwiftShader, WARP). Build scenes with
/// `reduced_effects` set then: layers draw inline and backdrop blur is skipped.
pub fn isSoftware(self: *const Device) bool {
    return self.software;
}

/// The pipelines drawing to `format`, made on first use. Valid until `destroy`.
pub fn pipelines(self: *Device, format: c.SDL_GPUTextureFormat) Error!*const Pipelines {
    for (self.sets.items) |set| if (set.format == format) return set;
    try self.sets.ensureUnusedCapacity(self.gpa, 1);
    const set = try self.gpa.create(Pipelines);
    errdefer self.gpa.destroy(set);
    set.format = format;
    var made: usize = 0;
    errdefer for (set.kinds.values[0..made]) |pl| c.SDL_ReleaseGPUGraphicsPipeline(self.handle, pl);
    for (std.enums.values(Scene.Kind)) |kind| {
        set.kinds.set(kind, try createPipeline(self.handle, format, layouts.get(kind)));
        made += 1;
    }
    set.cover = try createPipeline(self.handle, format, cover_layout);
    errdefer c.SDL_ReleaseGPUGraphicsPipeline(self.handle, set.cover);
    set.bare_cover = try createPipeline(self.handle, format, bare_cover_layout);
    errdefer c.SDL_ReleaseGPUGraphicsPipeline(self.handle, set.bare_cover);
    set.blur = try createPipeline(self.handle, format, blur_layout);
    self.sets.appendAssumeCapacity(set);
    return set;
}

/// The pipeline coloring a whole texture of `format` with an app's `shader`, made at its first use.
pub fn shaderPipeline(self: *Device, shader: *const scene_mod.Shader, format: c.SDL_GPUTextureFormat) Error!*c.SDL_GPUGraphicsPipeline {
    const slot = try self.custom.getOrPut(self.gpa, shader);
    if (!slot.found_existing) {
        errdefer _ = self.custom.remove(shader);
        slot.value_ptr.* = try createPipeline(self.handle, format, .{
            .program = .{ .vert = shaders.blur.vert, .frag = shader.* },
            .vert_storage = 0,
            .vert_uniforms = 0,
            .frag_uniforms = 1,
            .blend = false,
        });
    }
    return slot.value_ptr.*;
}

fn createDevice(opts: Options) Error!*c.SDL_GPUDevice {
    // SDL ranks devices by kind alone. Mesa's layer, asked for the desktop's device only,
    // leaves SDL that one to pick.
    environ.lock();
    defer environ.unlock();
    const ask_mesa = opts.gpu == .auto and builtin.os.tag == .linux and c.SDL_getenv_unsafe(default_device_env) == null;
    if (ask_mesa) _ = c.SDL_setenv_unsafe(default_device_env, "1", 1);
    defer if (ask_mesa) {
        _ = c.SDL_unsetenv_unsafe(default_device_env);
    };
    const props = c.SDL_CreateProperties();
    if (props == 0) return error.GpuDevice;
    defer c.SDL_DestroyProperties(props);
    const set = [_]struct { [*:0]const u8, bool }{
        .{ c.SDL_PROP_GPU_DEVICE_CREATE_PREFERLOWPOWER_BOOLEAN, opts.gpu == .low_power },
        .{ c.SDL_PROP_GPU_DEVICE_CREATE_DEBUGMODE_BOOLEAN, opts.debug },
        .{ c.SDL_PROP_GPU_DEVICE_CREATE_SHADERS_SPIRV_BOOLEAN, true },
        .{ c.SDL_PROP_GPU_DEVICE_CREATE_SHADERS_MSL_BOOLEAN, true },
        .{ c.SDL_PROP_GPU_DEVICE_CREATE_SHADERS_DXIL_BOOLEAN, true },
    };
    for (set) |kv| if (!c.SDL_SetBooleanProperty(props, kv[0], kv[1])) return error.GpuDevice;
    return c.SDL_CreateGPUDeviceWithProperties(props) orelse error.GpuDevice;
}

const default_device_env = "MESA_VK_DEVICE_SELECT_FORCE_DEFAULT_DEVICE";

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

fn createSampler(device: *c.SDL_GPUDevice, mode: c.SDL_GPUSamplerAddressMode, filter: c.SDL_GPUFilter) Error!*c.SDL_GPUSampler {
    var info = std.mem.zeroes(c.SDL_GPUSamplerCreateInfo);
    info.min_filter = filter;
    info.mag_filter = filter;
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
    if (layout.depth != .none) {
        info.target_info.has_depth_stencil_target = true;
        info.target_info.depth_stencil_format = depth_format;
        info.depth_stencil_state.enable_depth_test = true;
        info.depth_stencil_state.enable_depth_write = layout.depth == .writes;
        info.depth_stencil_state.compare_op = c.SDL_GPU_COMPAREOP_LESS;
    }
    return c.SDL_CreateGPUGraphicsPipeline(device, &info) orelse error.Pipeline;
}

fn createShader(device: *c.SDL_GPUDevice, stage: scene_mod.Shader, kind: c.SDL_GPUShaderStage, storage_buffers: u32, uniform_buffers: u32, samplers: u32) Error!*c.SDL_GPUShader {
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
    if (code.len == 0) return error.Shader;
    info.code = code.ptr;
    info.code_size = code.len;
    info.entrypoint = if (kind == c.SDL_GPU_SHADERSTAGE_VERTEX) "vs_main" else "ps_main";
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
