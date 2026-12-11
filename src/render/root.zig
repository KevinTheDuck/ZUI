pub const Renderer = @import("backend/sdl_gpu/Renderer.zig");

test {
    _ = Renderer;
    _ = @import("ShelfPacker.zig");
    _ = @import("backend/sdl_gpu/Atlas.zig");
}
