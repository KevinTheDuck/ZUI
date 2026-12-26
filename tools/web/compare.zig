//! Compares the pictures of two folders: compare <wanted> <got> [--software].

const std = @import("std");
const png = @import("core").png;

/// How far off a pixel may be, of 255.
const near = 3;
/// The share of a picture's pixels that may be further off when no GPU drew it: a CPU places
/// slanted edges less finely, and breaks ties between two texels its own way.
const software_share = 0.003;

pub fn main(init: std.process.Init) !void {
    const gpa = init.arena.allocator();
    const args = try init.minimal.args.toSlice(gpa);
    const allowed: f64 = if (args.len > 3) software_share else 0;
    const cwd = std.Io.Dir.cwd();
    var dir = try cwd.openDir(init.io, args[1], .{ .iterate = true });
    defer dir.close(init.io);
    var it = dir.iterate();
    var seen: usize = 0;
    var bad: usize = 0;
    while (try it.next(init.io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".png")) continue;
        seen += 1;
        const want = try read(init.io, gpa, args[1], entry.name);
        const got = read(init.io, gpa, args[2], entry.name) catch |err| {
            std.debug.print("{s}: {t}\n", .{ entry.name, err });
            bad += 1;
            continue;
        };
        if (want.width != got.width or want.height != got.height) return error.SizesDiffer;
        var off: usize = 0;
        var most: u8 = 0;
        var at: usize = 0;
        for (0..want.pixels.len / 4) |i| {
            var d: u8 = 0;
            for (want.pixels[i * 4 ..][0..4], got.pixels[i * 4 ..][0..4]) |a, b| d = @max(d, @max(a, b) - @min(a, b));
            if (d > near) off += 1;
            if (d > most) {
                most = d;
                at = i;
            }
        }
        const share = @as(f64, @floatFromInt(off)) / @as(f64, @floatFromInt(want.pixels.len / 4));
        const fails = share > allowed;
        if (fails) bad += 1;
        std.debug.print("{s} {s}: {d} pixels off by more than {d}; the most is {d}, at {d},{d}\n", .{ if (fails) "FAIL" else "ok  ", entry.name, off, near, most, at % want.width, at / want.width });
    }
    if (seen == 0 or bad > 0) std.process.exit(1);
}

fn read(io: std.Io, gpa: std.mem.Allocator, dir: []const u8, name: []const u8) !png.Image {
    const path = try std.fs.path.join(gpa, &.{ dir, name });
    return png.decode(gpa, try std.Io.Dir.cwd().readFileAlloc(io, path, gpa, .unlimited));
}
