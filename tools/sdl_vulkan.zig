//! Copies SDL's Vulkan backend, `args[1]`, to `args[2]`, altered in two ways:
//!
//! - With smaller blocks of GPU memory. SDL reserves 16 MiB for each kind of small resource and
//!   64 MiB for one over 2 MiB, which for a window is many times what it uses.
//! - A window's images keep what they last showed, and the window's property "zui.image_age" says
//!   how many frames ago the one just taken was, or 0 when it holds nothing.

const std = @import("std");

/// As SDL's license asks.
const mark = "/* Altered for ZUI: smaller blocks of GPU memory, and window images that keep what they showed. */\n";

const changes = [_][2][]const u8{
    .{ "#define SMALL_ALLOCATION_SIZE         16777216", "#define SMALL_ALLOCATION_SIZE         4194304" },
    .{ "#define LARGE_ALLOCATION_INCREMENT    67108864", "#define LARGE_ALLOCATION_INCREMENT    2097152" },
    .{
        "    Uint32 frameCounter;\n} WindowData;",
        "    Uint32 frameCounter;\n    Uint32 taken;\n    Uint32 takenAt[16]; // By image, 0 for one that holds nothing\n} WindowData;",
    },
    .{
        "    windowData->textureContainers = SDL_malloc(",
        "    SDL_zeroa(windowData->takenAt);\n    windowData->textureContainers = SDL_malloc(",
    },
    .{
        "    imageBarrier.oldLayout = VK_IMAGE_LAYOUT_UNDEFINED;",
        \\    Uint32 age = 0;
        \\    windowData->taken += 1;
        \\    if (swapchainImageIndex < SDL_arraysize(windowData->takenAt)) {
        \\        if (windowData->takenAt[swapchainImageIndex] != 0) {
        \\            age = windowData->taken - windowData->takenAt[swapchainImageIndex];
        \\        }
        \\        windowData->takenAt[swapchainImageIndex] = windowData->taken;
        \\    }
        \\    SDL_SetNumberProperty(SDL_GetWindowProperties(windowData->window), "zui.image_age", age);
        \\    imageBarrier.oldLayout = age != 0 ? VK_IMAGE_LAYOUT_PRESENT_SRC_KHR : VK_IMAGE_LAYOUT_UNDEFINED;
        ,
    },
};

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const args = try init.minimal.args.toSlice(arena);
    const dir = std.Io.Dir.cwd();
    var text = try dir.readFileAlloc(init.io, args[1], arena, .limited(4 << 20));
    for (changes) |c| {
        if (std.mem.count(u8, text, c[0]) != 1) {
            std.log.err("SDL no longer has \"{s}\"", .{c[0]});
            return error.Changed;
        }
        text = try std.mem.replaceOwned(u8, arena, text, c[0], c[1]);
    }
    try dir.writeFile(init.io, .{ .sub_path = args[2], .data = try std.mem.concat(arena, u8, &.{ mark, text }) });
}
