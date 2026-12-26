const web = @import("builtin").cpu.arch.isWasm();

pub const Renderer = if (web) @import("backend/webgl/Renderer.zig") else @import("backend/sdl_gpu/Renderer.zig");
pub const Device = Renderer.Device;
/// SDL, for what draws on a `Gpu` surface itself. A browser has none.
pub const sdl = if (web) void else @import("sdl3");

test {
    _ = Renderer;
    _ = @import("ShelfPacker.zig");
    if (!web) _ = @import("backend/sdl_gpu/Atlas.zig");
    _ = Device;
}
