//! What the page does for the renderer, in `webgpu.js` or `webgl.js`.

const told = @import("../../frame.zig");

/// A texture by its number there.
pub const Texture = enum(u32) {
    /// The page's canvas.
    screen = 0,
    _,
};

/// The programs of `shaders.zig`, by their numbers.
pub const Program = enum(u32) { shadow, quad, mono_sprite, poly_sprite, cover, blur };

/// How a draw treats the depth buffer: only where no cover is over it, and whether it is one.
pub const Depth = enum(u32) { tests, writes };

pub const Bytes = extern struct { ptr: [*]const u8, len: usize };

/// What a page draws with.
pub const Graphics = enum(u32) { none, webgl, webgpu };

pub extern "zui" fn gpu_open(power: u32) Graphics;
pub extern "zui" fn gpu_close() void;
pub extern "zui" fn gpu_lost() bool;
pub extern "zui" fn gpu_software() bool;
pub extern "zui" fn gpu_program(id: u32, vert: [*]const u8, vert_len: usize, frag: [*]const u8, frag_len: usize) void;
pub extern "zui" fn gpu_programs_work() bool;
/// `screen` when there is no room for it. `use` is a `frame.Use`.
pub extern "zui" fn gpu_texture(use: u32, w: u32, h: u32) Texture;
pub extern "zui" fn gpu_release(t: Texture) void;
pub extern "zui" fn gpu_write(t: Texture, x: u32, y: u32, w: u32, h: u32, pixels: [*]const u8) void;
pub extern "zui" fn gpu_tables(tables: *const [told.table_count]Bytes) void;
pub extern "zui" fn gpu_screen(size: *[2]u32) void;
/// `clear` is a premultiplied color; `depth` is `screen` for none.
pub extern "zui" fn gpu_pass(on: Texture, depth: Texture, clear: ?*const [4]f32, keeps_depth: bool) void;
pub extern "zui" fn gpu_end() void;
pub extern "zui" fn gpu_draw(program: Program, globals: *const told.Globals, vertices: u32, count: u32, depth: Depth, sprites: Texture, sharp: bool) void;
pub extern "zui" fn gpu_blit(from: Texture, x: u32, y: u32, w: u32, h: u32, to: Texture, to_w: u32, to_h: u32) void;
/// Fills `to` with a program that takes `box` and, unless it is `screen`, reads `from`.
pub extern "zui" fn gpu_fill(program: u32, from: Texture, to: Texture, box: [*]const u8, len: usize) void;
pub extern "zui" fn gpu_submit() void;
pub extern "zui" fn gpu_cancel() void;
/// Submits the frame and waits for the GPU. False when it could not.
pub extern "zui" fn gpu_read(from: Texture, w: u32, h: u32, pixels: [*]u8) bool;
