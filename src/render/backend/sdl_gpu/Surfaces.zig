//! The textures of a renderer's surfaces (see `scene.Surface`): kept between frames by id, filled
//! before the frame draws, and let go when no scene has shown one for a while.

const std = @import("std");
const c = @import("sdl3");
const scene = @import("scene");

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

/// Fills the textures of `list`: with new pixels, or by the app's drawing on `cmd`.
pub fn fill(self: *Surfaces, gpa: std.mem.Allocator, device: *c.SDL_GPUDevice, cmd: *c.SDL_GPUCommandBuffer, list: []const scene.Surface, scale: f32, frame: u64) error{ OutOfMemory, Texture, Buffer }!void {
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
                var gpu: scene.Gpu = .{ .device = device, .commands = cmd, .texture = e.texture, .width = s.size[0], .height = s.size[1], .scale = scale, .now_ms = d.now_ms };
                d.f(d.ctx, &gpu);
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
