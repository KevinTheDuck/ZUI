//! What a renderer draws with in a page, a step at a time as the renderer asks.

const std = @import("std");
const Color = @import("core").Color;
const scene_mod = @import("scene");
const Scene = scene_mod.Scene;
const Window = @import("platform").Window;
const Device = @import("Device.zig");
const told = @import("../../frame.zig");
const page = @import("page.zig");

const Output = @This();
const Error = Device.Error;
const Texture = Device.Texture;

device: *Device,

pub fn init(device: *Device, _: ?Window) Error!Output {
    return .{ .device = device };
}

pub fn wait(_: *Output) void {}
pub fn deinit(_: *Output) void {}

pub fn texture(self: *Output, use: told.Use, w: u32, h: u32) Error!Texture {
    return self.device.texture(use, w, h);
}

pub fn begin(self: *Output) Error!Frame {
    if (page.gpu_lost()) return error.GpuDevice;
    return .{ .device = self.device };
}

pub const Frame = struct {
    device: *Device,
    /// How long it waited for the display: a page is called when it is time.
    waited_ns: u64 = 0,

    pub fn cancel(_: *Frame) void {
        page.gpu_cancel();
    }

    pub fn submit(_: *Frame) Error!void {
        page.gpu_submit();
    }

    /// Copies `size` pixels of `from` to `pixels`, as RGBA.
    pub fn read(_: *Frame, from: Texture, size: [2]u32, pixels: []u8) Error!void {
        if (!page.gpu_read(from, size[0], size[1], pixels.ptr)) return error.Frame;
    }

    /// The canvas and its size, or null when it has no room to draw in.
    pub fn screen(_: *Frame) Error!?struct { texture: Texture, size: [2]u32, age: u32 } {
        var size: [2]u32 = undefined;
        page.gpu_screen(&size);
        return if (size[0] == 0 or size[1] == 0) null else .{ .texture = .screen, .size = size, .age = 0 };
    }

    /// Uploads the atlas's new tiles and the scene.
    pub fn upload(self: *Frame, scene: *const Scene) Error!void {
        const pages = &self.device.atlas_pages;
        for (pages.uploads.items) |u| page.gpu_write(pages.texture(u.page), u.x, u.y, u.w, u.h, pages.staging.items[u.offset..].ptr);
        pages.uploaded();
        var data: [told.table_count]page.Bytes = undefined;
        for (told.tables(scene), &data) |bytes, *to| to.* = .{ .ptr = bytes.ptr, .len = bytes.len };
        page.gpu_tables(&data);
    }

    /// Starts or, without `clear`, resumes drawing on `on`. `depth` is kept for the pass after
    /// this one only when it `resumes`.
    pub fn pass(_: *Frame, on: Texture, depth: ?Texture, clear: ?Color, resumes: bool) Error!Pass {
        page.gpu_pass(on, depth orelse .screen, if (clear) |k| &.{ k.r * k.a, k.g * k.a, k.b * k.a, k.a } else null, resumes);
        return .{};
    }

    /// Copies `size` pixels at `at` of `from` to the top left of `to`.
    pub fn copy(_: *Frame, from: Texture, at: [2]u32, to: Texture, size: [2]u32) Error!void {
        page.gpu_blit(from, at[0], at[1], size[0], size[1], to, size[0], size[1]);
    }

    /// Stretches `size` pixels at `at` of `from` over all of `to`, which is `to_size`.
    pub fn stretch(_: *Frame, from: Texture, at: [2]u32, size: [2]u32, to: Texture, to_size: [2]u32) void {
        page.gpu_blit(from, at[0], at[1], size[0], size[1], to, to_size[0], to_size[1]);
    }

    /// Shows `from`, as large as the canvas, on it: a canvas keeps nothing to draw a part over.
    pub fn show(_: *Frame, from: Texture, to: Texture, at: [2]u32, size: [2]u32) void {
        std.debug.assert(at[0] == 0 and at[1] == 0);
        page.gpu_blit(from, 0, 0, size[0], size[1], to, size[0], size[1]);
    }

    /// Blurs all of `from` into `to` along `step`, one of its pixels.
    pub fn blur(_: *Frame, from: Texture, to: Texture, step: [2]f32, sigma: f32) Error!void {
        const box = [4]f32{ step[0], step[1], sigma, 0 };
        page.gpu_fill(@backingInt(page.Program.blur), from, to, @ptrCast(&box), @sizeOf(@TypeOf(box)));
    }

    /// Colors all of `to` with an app's shader.
    pub fn shade(self: *Frame, to: Texture, shader: *const scene_mod.Shader, box: told.ShaderBox) Error!void {
        page.gpu_fill(try self.device.shaderProgram(shader), .screen, to, @ptrCast(&box), @sizeOf(told.ShaderBox));
    }

    /// Apps draw with SDL's GPU, which a page has not.
    pub fn hand(_: *Frame, _: Texture, _: *const scene_mod.Surface, _: f32) void {}

    /// Replaces all of `to`.
    pub fn write(_: *Frame, to: Texture, size: [2]u32, rgba: []const u8) Error!void {
        page.gpu_write(to, 0, 0, size[0], size[1], rgba.ptr);
    }
};

pub const Pass = struct {
    pub fn end(_: Pass) void {
        page.gpu_end();
    }

    /// Draws `count` covers, those that hide something or `bare` ones, from `globals.first_instance`.
    pub fn covers(_: Pass, globals: *const told.Globals, count: u32, bare: bool) void {
        page.gpu_draw(.cover, globals, 6, count, if (bare) .tests else .writes, .screen, false);
    }

    /// Draws `count` primitives from `globals.first_instance`; sprites from `sprites`.
    pub fn batch(_: Pass, kind: Scene.Kind, globals: *const told.Globals, count: u32, sprites: ?Texture, sampling: told.Sampling) void {
        const program: page.Program, const vertices: u32 = switch (kind) {
            .shadow => .{ .shadow, 24 },
            .quad => .{ .quad, 24 },
            .mono_sprite => .{ .mono_sprite, 6 },
            .poly_sprite => .{ .poly_sprite, 6 },
        };
        page.gpu_draw(program, globals, vertices, count, .tests, sprites orelse .screen, sampling == .sharp);
    }
};
