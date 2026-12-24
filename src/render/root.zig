pub const Renderer = @import("backend/sdl_gpu/Renderer.zig");
pub const Device = Renderer.Device;
/// SDL, for what draws on a `Gpu` surface itself.
pub const sdl = @import("sdl3");

test {
    _ = Renderer;
    _ = @import("ShelfPacker.zig");
    _ = @import("backend/sdl_gpu/Atlas.zig");
    _ = Device;
}
