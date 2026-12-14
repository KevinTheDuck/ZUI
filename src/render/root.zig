pub const Renderer = @import("backend/sdl_gpu/Renderer.zig");
pub const Device = Renderer.Device;

test {
    _ = Renderer;
    _ = @import("ShelfPacker.zig");
    _ = @import("backend/sdl_gpu/Atlas.zig");
    _ = Device;
}
