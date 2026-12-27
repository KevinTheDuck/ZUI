//! Copies SDL's Vulkan backend, `args[1]`, to `args[2]` with smaller blocks of GPU memory. SDL
//! reserves 16 MiB for each kind of small resource and 64 MiB for one over 2 MiB, which for a window
//! is many times what it uses.

const std = @import("std");

/// As SDL's license asks.
const mark = "/* Altered for ZUI: reserves GPU memory in smaller blocks. */\n";

const changes = [_][2][]const u8{
    .{ "#define SMALL_ALLOCATION_SIZE         16777216", "#define SMALL_ALLOCATION_SIZE         4194304" },
    .{ "#define LARGE_ALLOCATION_INCREMENT    67108864", "#define LARGE_ALLOCATION_INCREMENT    2097152" },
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
