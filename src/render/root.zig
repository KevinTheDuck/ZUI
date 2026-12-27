const web = @import("builtin").cpu.arch.isWasm();

pub const Renderer = @import("Renderer.zig");
pub const Device = if (web) @import("backend/web/Device.zig") else @import("backend/sdl_gpu/Device.zig");
/// What a renderer draws with, as the system has it.
pub const Output = if (web) @import("backend/web/Output.zig") else @import("backend/sdl_gpu/Output.zig");
/// SDL, for what draws on a `Gpu` surface itself. A browser has none.
pub const sdl = if (web) void else @import("sdl3");

test {
    _ = Renderer;
    _ = @import("ShelfPacker.zig");
    _ = @import("Atlas.zig");
    _ = @import("Shown.zig");
    _ = Device;
}
