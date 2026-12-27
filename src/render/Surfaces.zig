//! The textures of a renderer's surfaces (see `scene.Surface`): kept between frames by id, filled
//! before the frame draws, and let go when no scene has shown one for a while.

const std = @import("std");
const scene = @import("scene");
const root = @import("root.zig");
const Device = root.Device;
const Frame = root.Output.Frame;

const Surfaces = @This();

const evict_frames = 60;

entries: std.AutoHashMapUnmanaged(u64, Entry) = .empty,

const Entry = struct {
    texture: Device.Texture,
    size: [2]u32,
    /// Of the pixels in it.
    version: ?u64 = null,
    last_used: u64,
};

pub fn deinit(self: *Surfaces, gpa: std.mem.Allocator, device: *Device) void {
    var it = self.entries.valueIterator();
    while (it.next()) |e| device.release(e.texture);
    self.entries.deinit(gpa);
}

pub fn texture(self: *const Surfaces, id: u64) ?Device.Texture {
    return if (self.entries.get(id)) |e| e.texture else null;
}

/// Fills the textures of `list`: with new pixels, by a shader, or by the app's drawing.
pub fn fill(self: *Surfaces, device: *Device, on: *Frame, list: []const scene.Surface, scale: f32, frame: u64) Device.Error!void {
    const gpa = device.gpa;
    for (list) |*s| {
        const slot = try self.entries.getOrPut(gpa, s.id);
        if (!slot.found_existing or !std.meta.eql(slot.value_ptr.size, s.size)) {
            const made = device.texture(.surface, s.size[0], s.size[1]) catch |err| {
                if (!slot.found_existing) _ = self.entries.remove(s.id);
                return err;
            };
            if (slot.found_existing) device.release(slot.value_ptr.texture);
            slot.value_ptr.* = .{ .texture = made, .size = s.size, .last_used = frame };
        }
        const e = slot.value_ptr;
        e.last_used = frame;
        switch (s.source) {
            .pixels => |px| if (e.version != px.version) {
                try on.write(e.texture, e.size, px.rgba);
                e.version = px.version;
            },
            .draw => {
                e.version = null;
                on.hand(e.texture, s, scale);
            },
            .shader => |sh| {
                e.version = null;
                try on.shade(e.texture, sh.shader, .{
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
pub fn evict(self: *Surfaces, device: *Device, frame: u64) void {
    var it = self.entries.iterator();
    while (it.next()) |kv| if (frame -| kv.value_ptr.last_used >= evict_frames) {
        device.release(kv.value_ptr.texture);
        self.entries.removeByPtr(kv.key_ptr);
        // Removing ends the walk; the rest go in the next frames.
        return;
    };
}

const testing = std.testing;
const Renderer = @import("Renderer.zig");

fn pixel(px: []const u8, width: usize, x: usize, y: usize) [3]u8 {
    return px[(y * width + x) * 4 ..][0..3].*;
}

test "a surface shows its pixels, takes new ones only with a new version, and goes when unused" {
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
    if (root.sdl == void) return error.SkipZigTest;
    const gpa = testing.allocator;
    var plat = @import("platform").Platform.init() catch return error.SkipZigTest;
    defer plat.deinit();
    var r = Renderer.initHeadless(gpa, .{}) catch return error.SkipZigTest;
    defer r.deinit();
    var sc: scene.Scene = .{};
    defer sc.deinit(gpa);
    const c = root.sdl;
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
        .glsl = @embedFile("shaders/bin/probe.frag.glsl"),
        .wgsl = @embedFile("shaders/bin/probe.frag.wgsl"),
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
