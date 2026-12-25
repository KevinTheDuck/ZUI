//! The textures of a renderer's surfaces (see `scene.Surface`): kept between frames by id, filled
//! before the frame draws, and let go when no scene has shown one for a while.

const std = @import("std");
const c = @import("sdl3");
const scene = @import("scene");
const Device = @import("Device.zig");

const Surfaces = @This();

/// What an app's own drawing targets: `SDL_GPU_TEXTUREFORMAT_R8G8B8A8_UNORM`.
pub const format = c.SDL_GPU_TEXTUREFORMAT_R8G8B8A8_UNORM;
const evict_frames = 60;

entries: std.AutoHashMapUnmanaged(u64, Entry) = .empty,

const Entry = struct {
    texture: *c.SDL_GPUTexture,
    size: [2]u32,
    /// Of the pixels in it.
    version: ?u64 = null,
    last_used: u64,
};

pub fn deinit(self: *Surfaces, gpa: std.mem.Allocator, device: *c.SDL_GPUDevice) void {
    var it = self.entries.valueIterator();
    while (it.next()) |e| c.SDL_ReleaseGPUTexture(device, e.texture);
    self.entries.deinit(gpa);
}

pub fn texture(self: *const Surfaces, id: u64) ?*c.SDL_GPUTexture {
    return if (self.entries.get(id)) |e| e.texture else null;
}

/// Fills the textures of `list`: with new pixels, by a shader, or by the app's drawing on `cmd`.
pub fn fill(self: *Surfaces, on: *Device, cmd: *c.SDL_GPUCommandBuffer, list: []const scene.Surface, scale: f32, frame: u64) Device.Error!void {
    const gpa = on.gpa;
    const device = on.handle;
    for (list) |*s| {
        const slot = try self.entries.getOrPut(gpa, s.id);
        if (!slot.found_existing or !std.meta.eql(slot.value_ptr.size, s.size)) {
            const made = create(device, s) orelse {
                if (!slot.found_existing) _ = self.entries.remove(s.id);
                return error.Texture;
            };
            if (slot.found_existing) c.SDL_ReleaseGPUTexture(device, slot.value_ptr.texture);
            slot.value_ptr.* = .{ .texture = made, .size = s.size, .last_used = frame };
        }
        const e = slot.value_ptr;
        e.last_used = frame;
        switch (s.source) {
            .pixels => |px| if (e.version != px.version) {
                try upload(device, cmd, e, px.rgba);
                e.version = px.version;
            },
            .draw => |d| {
                e.version = null;
                var gpu: scene.Gpu = .{ .device = device, .commands = cmd, .texture = e.texture, .width = s.size[0], .height = s.size[1], .scale = scale, .now_ms = d.now_ms, .restarts = on.restarts };
                d.f(d.ctx, &gpu);
            },
            .shader => |sh| {
                e.version = null;
                shade(cmd, e, try on.shaderPipeline(sh.shader, format), .{
                    .size = .{ @floatFromInt(s.size[0]), @floatFromInt(s.size[1]) },
                    .time = @as(f32, @floatFromInt(sh.now_ms)) / 1000,
                    .scale = scale,
                    .params = sh.params,
                });
            },
        }
    }
}

/// Lets go of what no scene has shown lately.
pub fn evict(self: *Surfaces, device: *c.SDL_GPUDevice, frame: u64) void {
    var it = self.entries.iterator();
    while (it.next()) |kv| if (frame -| kv.value_ptr.last_used >= evict_frames) {
        c.SDL_ReleaseGPUTexture(device, kv.value_ptr.texture);
        self.entries.removeByPtr(kv.key_ptr);
        // Removing ends the walk; the rest go in the next frames.
        return;
    };
}

fn create(device: *c.SDL_GPUDevice, s: *const scene.Surface) ?*c.SDL_GPUTexture {
    var info = std.mem.zeroes(c.SDL_GPUTextureCreateInfo);
    info.type = c.SDL_GPU_TEXTURETYPE_2D;
    info.format = format;
    info.usage = c.SDL_GPU_TEXTUREUSAGE_COLOR_TARGET | c.SDL_GPU_TEXTUREUSAGE_SAMPLER;
    info.width = s.size[0];
    info.height = s.size[1];
    info.layer_count_or_depth = 1;
    info.num_levels = 1;
    return c.SDL_CreateGPUTexture(device, &info);
}

/// A shader's `cbuffer`.
const Uniforms = extern struct { size: [2]f32, time: f32, scale: f32, params: [scene.Shader.max_params]f32 };

fn shade(cmd: *c.SDL_GPUCommandBuffer, e: *const Entry, pipeline: *c.SDL_GPUGraphicsPipeline, uniforms: Uniforms) void {
    var target = std.mem.zeroes(c.SDL_GPUColorTargetInfo);
    target.texture = e.texture;
    target.load_op = c.SDL_GPU_LOADOP_DONT_CARE;
    target.store_op = c.SDL_GPU_STOREOP_STORE;
    const pass = c.SDL_BeginGPURenderPass(cmd, &target, 1, null) orelse return;
    defer c.SDL_EndGPURenderPass(pass);
    c.SDL_BindGPUGraphicsPipeline(pass, pipeline);
    c.SDL_PushGPUFragmentUniformData(cmd, 0, &uniforms, @sizeOf(Uniforms));
    c.SDL_DrawGPUPrimitives(pass, 3, 1, 0, 0);
}

fn upload(device: *c.SDL_GPUDevice, cmd: *c.SDL_GPUCommandBuffer, e: *const Entry, rgba: []const u8) error{Buffer}!void {
    const info: c.SDL_GPUTransferBufferCreateInfo = .{ .usage = c.SDL_GPU_TRANSFERBUFFERUSAGE_UPLOAD, .size = @intCast(rgba.len), .props = 0 };
    const buffer = c.SDL_CreateGPUTransferBuffer(device, &info) orelse return error.Buffer;
    // Kept by the GPU until the copy is done.
    defer c.SDL_ReleaseGPUTransferBuffer(device, buffer);
    const mapped: [*]u8 = @ptrCast(c.SDL_MapGPUTransferBuffer(device, buffer, false) orelse return error.Buffer);
    @memcpy(mapped[0..rgba.len], rgba);
    c.SDL_UnmapGPUTransferBuffer(device, buffer);
    const copy = c.SDL_BeginGPUCopyPass(cmd) orelse return error.Buffer;
    defer c.SDL_EndGPUCopyPass(copy);
    const from: c.SDL_GPUTextureTransferInfo = .{ .transfer_buffer = buffer, .offset = 0, .pixels_per_row = e.size[0], .rows_per_layer = e.size[1] };
    var to = std.mem.zeroes(c.SDL_GPUTextureRegion);
    to.texture = e.texture;
    to.w = e.size[0];
    to.h = e.size[1];
    to.d = 1;
    c.SDL_UploadToGPUTexture(copy, &from, &to, true);
}

const testing = std.testing;

fn pixel(px: []const u8, width: usize, x: usize, y: usize) [3]u8 {
    return px[(y * width + x) * 4 ..][0..3].*;
}

test "a surface shows its pixels, takes new ones only with a new version, and goes when unused" {
    const Renderer = @import("Renderer.zig");
    const gpa = testing.allocator;
    var plat = @import("platform").Platform.init() catch return error.SkipZigTest;
    defer plat.deinit();
    var r = Renderer.initHeadless(gpa, .{}) catch return error.SkipZigTest;
    defer r.deinit();
    var sc: scene.Scene = .{};
    defer sc.deinit(gpa);
    var rgba = [_]u8{ 255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255 };
    const show = struct {
        fn f(to: *scene.Scene, rend: *Renderer, bytes: []const u8, version: u64) ![]u8 {
            to.clear();
            _ = try to.addSurface(testing.allocator, .{ .x = 0, .y = 0, .w = 40, .h = 40 }, .{ .id = 7, .size = .{ 2, 2 }, .smooth = false, .source = .{ .pixels = .{ .width = 2, .height = 2, .rgba = bytes, .version = version } } }, .{});
            try to.finish(testing.allocator);
            return rend.snapshot(testing.allocator, to, .{ 40, 40 }, .black);
        }
    }.f;
    {
        const px = try show(&sc, &r, &rgba, 1);
        defer gpa.free(px);
        // Sharp to the edge between two of its pixels.
        try testing.expectEqual([3]u8{ 255, 0, 0 }, pixel(px, 40, 19, 19));
        try testing.expectEqual([3]u8{ 0, 255, 0 }, pixel(px, 40, 20, 19));
        try testing.expectEqual([3]u8{ 0, 0, 255 }, pixel(px, 40, 19, 20));
        try testing.expectEqual([3]u8{ 255, 255, 255 }, pixel(px, 40, 20, 20));
    }
    rgba[0..4].* = .{ 0, 255, 255, 255 };
    for ([_]u64{ 1, 2 }, [_][3]u8{ .{ 255, 0, 0 }, .{ 0, 255, 255 } }) |version, want| {
        const px = try show(&sc, &r, &rgba, version);
        defer gpa.free(px);
        try testing.expectEqual(want, pixel(px, 40, 5, 5));
    }
    try testing.expectEqual(@as(u32, 1), r.surfaces.entries.count());
    sc.clear();
    try sc.finish(gpa);
    for (0..evict_frames + 1) |_| gpa.free(try r.snapshot(gpa, &sc, .{ 40, 40 }, .black));
    try testing.expectEqual(@as(u32, 0), r.surfaces.entries.count());
}

test "a surface shows what the app draws on it with the GPU" {
    const Renderer = @import("Renderer.zig");
    const gpa = testing.allocator;
    var plat = @import("platform").Platform.init() catch return error.SkipZigTest;
    defer plat.deinit();
    var r = Renderer.initHeadless(gpa, .{}) catch return error.SkipZigTest;
    defer r.deinit();
    var sc: scene.Scene = .{};
    defer sc.deinit(gpa);
    const Drawn = struct {
        times: u32 = 0,

        fn draw(ctx: *anyopaque, gpu: *scene.Gpu) void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.times += 1;
            var target = std.mem.zeroes(c.SDL_GPUColorTargetInfo);
            target.texture = @ptrCast(gpu.texture);
            target.clear_color = .{ .r = 0, .g = 1, .b = if (gpu.width == 20) 1 else 0, .a = 1 };
            target.load_op = c.SDL_GPU_LOADOP_CLEAR;
            target.store_op = c.SDL_GPU_STOREOP_STORE;
            c.SDL_EndGPURenderPass(c.SDL_BeginGPURenderPass(@ptrCast(gpu.commands), &target, 1, null));
        }
    };
    var drawn: Drawn = .{};
    _ = try sc.addSurface(gpa, .{ .x = 10, .y = 10, .w = 20, .h = 20 }, .{ .id = 1, .size = .{ 20, 20 }, .source = .{ .draw = .{ .ctx = &drawn, .f = Drawn.draw, .now_ms = 0 } } }, .{});
    try sc.finish(gpa);
    const px = try r.snapshot(gpa, &sc, .{ 40, 40 }, .black);
    defer gpa.free(px);
    try testing.expectEqual(@as(u32, 1), drawn.times);
    try testing.expectEqual([3]u8{ 0, 255, 255 }, pixel(px, 40, 20, 20));
    try testing.expectEqual([3]u8{ 0, 0, 0 }, pixel(px, 40, 5, 5));
}

test "a surface shows what an app's shader colors, with its numbers" {
    const Renderer = @import("Renderer.zig");
    const gpa = testing.allocator;
    var plat = @import("platform").Platform.init() catch return error.SkipZigTest;
    defer plat.deinit();
    var r = Renderer.initHeadless(gpa, .{}) catch return error.SkipZigTest;
    defer r.deinit();
    var sc: scene.Scene = .{};
    defer sc.deinit(gpa);
    // Its `uv` in red and green, its first number in blue.
    const probe: scene.Shader = .{
        .spv = @embedFile("shaders/bin/probe.frag.spv"),
        .msl = @embedFile("shaders/bin/probe.frag.msl"),
        .dxil = @embedFile("shaders/bin/probe.frag.dxil"),
    };
    var params: [scene.Shader.max_params]f32 = @splat(0);
    params[0] = 1;
    _ = try sc.addSurface(gpa, .{ .x = 10, .y = 10, .w = 20, .h = 20 }, .{ .id = 1, .size = .{ 20, 20 }, .source = .{ .shader = .{ .shader = &probe, .params = params, .now_ms = 0 } } }, .{});
    try sc.finish(gpa);
    const px = try r.snapshot(gpa, &sc, .{ 40, 40 }, .black);
    defer gpa.free(px);
    try testing.expectEqual([3]u8{ 0, 0, 0 }, pixel(px, 40, 5, 5));
    const near = pixel(px, 40, 10, 29);
    try testing.expect(near[0] < 12 and near[1] > 243 and near[2] == 255);
    const far = pixel(px, 40, 29, 10);
    try testing.expect(far[0] > 243 and far[1] < 12 and far[2] == 255);
}
