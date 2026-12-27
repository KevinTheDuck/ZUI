//! The graphics of the page an app runs in: WebGPU, or WebGL 2 where there is none.

const std = @import("std");
const scene = @import("scene");
const Scene = scene.Scene;
const shaders = @import("../../shaders.zig");
const Atlas = @import("../../Atlas.zig");
const options = @import("../../options.zig");
const told = @import("../../frame.zig");
const page = @import("page.zig");

const Device = @This();
pub const Gpu = options.Gpu;
pub const Options = options.Options;
pub const Error = options.Error;
pub const Texture = page.Texture;

gpa: std.mem.Allocator,
graphics: page.Graphics,
atlas_pages: Atlas,
/// The apps' own shaders, by where they are kept.
custom: std.AutoHashMapUnmanaged(*const scene.Shader, u32) = .empty,
/// How many devices the app lost before this one.
restarts: u32 = 0,

/// Uses the page's graphics, which one device has at a time.
pub fn create(gpa: std.mem.Allocator, opts: Options) Error!*Device {
    const graphics = page.gpu_open(switch (opts.gpu) {
        .auto => 0,
        .low_power => 1,
        .high_performance => 2,
    });
    if (graphics == .none) return error.GpuDevice;
    errdefer page.gpu_close();
    inline for (@typeInfo(page.Program).@"enum".field_names, 0..) |name, i| {
        const p: shaders.Program = @field(shaders, name);
        make(i, code(graphics, &p.vert), code(graphics, &p.frag));
    }
    // Asked once all are given, so that the browser can compile them side by side.
    if (!page.gpu_programs_work()) return error.Pipeline;
    const self = try gpa.create(Device);
    self.* = .{ .gpa = gpa, .graphics = graphics, .atlas_pages = .init(gpa, self) };
    return self;
}

fn code(graphics: page.Graphics, shader: *const scene.Shader) []const u8 {
    return if (graphics == .webgpu) shader.wgsl else shader.glsl;
}

fn make(id: u32, vert: []const u8, frag: []const u8) void {
    page.gpu_program(id, vert.ptr, vert.len, frag.ptr, frag.len);
}

pub fn destroy(self: *Device) void {
    self.custom.deinit(self.gpa);
    self.atlas_pages.deinit();
    page.gpu_close();
    self.gpa.destroy(self);
}

/// Whether the browser took the graphics away, as when a driver restarts.
pub fn isLost(_: *Device) bool {
    return page.gpu_lost();
}

pub fn driverName(self: *const Device) [*:0]const u8 {
    return if (self.graphics == .webgpu) "WebGPU" else "WebGL 2";
}

/// Browsers tell this to few.
pub fn deviceName(_: *const Device) [*:0]const u8 {
    return "";
}

pub fn isSoftware(_: *const Device) bool {
    return page.gpu_software();
}

/// The sprite atlas every renderer on this device draws from.
pub fn atlas(self: *Device) scene.Atlas {
    return self.atlas_pages.interface();
}

pub fn texture(_: *Device, use: told.Use, w: u32, h: u32) Error!Texture {
    const t = page.gpu_texture(@backingInt(use), w, h);
    return if (t == .screen) error.Texture else t;
}

pub fn release(_: *Device, old: Texture) void {
    page.gpu_release(old);
}

/// The program coloring a whole texture with an app's `shader`, made at its first use.
pub fn shaderProgram(self: *Device, shader: *const scene.Shader) Error!u32 {
    const slot = try self.custom.getOrPut(self.gpa, shader);
    if (!slot.found_existing) {
        errdefer _ = self.custom.remove(shader);
        const own = code(self.graphics, shader);
        if (own.len == 0) return error.Shader;
        slot.value_ptr.* = @intCast(@typeInfo(page.Program).@"enum".field_names.len + self.custom.count() - 1);
        make(slot.value_ptr.*, code(self.graphics, &shaders.blur.vert), own);
        if (!page.gpu_programs_work()) return error.Pipeline;
    }
    return slot.value_ptr.*;
}
