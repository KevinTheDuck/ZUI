//! csszig: compiles a CSS subset to ZUI styles.
//!
//!     csszig [--root app] -o styles.zig [--report report.txt] tokens.css layout.css ...
//!
//! Writes the Zig file (`gen.zig` says what it holds) and lists every rule or declaration it
//! could not translate, with its file and line, in the report (stderr without `--report`).

const std = @import("std");
const css = @import("css.zig");
const Gen = @import("gen.zig");

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena);
    var out_path: ?[]const u8 = null;
    var report_path: ?[]const u8 = null;
    var root: []const u8 = "app";
    var inputs: std.ArrayList([]const u8) = .empty;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const a = args[i];
        if (std.mem.eql(u8, a, "-o") and i + 1 < args.len) {
            i += 1;
            out_path = args[i];
        } else if (std.mem.eql(u8, a, "--report") and i + 1 < args.len) {
            i += 1;
            report_path = args[i];
        } else if (std.mem.eql(u8, a, "--root") and i + 1 < args.len) {
            i += 1;
            root = args[i];
        } else {
            try inputs.append(arena, a);
        }
    }
    if (out_path == null or inputs.items.len == 0) {
        std.debug.print("usage: csszig [--root app] -o styles.zig [--report report.txt] file.css...\n", .{});
        std.process.exit(2);
    }

    const cwd = std.Io.Dir.cwd();
    var sheets: std.ArrayList(css.Sheet) = .empty;
    for (inputs.items) |path| {
        const src = try cwd.readFileAlloc(io, path, arena, .limited(16 << 20));
        try sheets.append(arena, try css.parse(arena, std.fs.path.basename(path), src));
    }
    var gen = try Gen.init(arena, root);
    try gen.collectTokens(sheets.items);
    for (sheets.items) |s| try gen.addSheet(s);

    var buf: [64 * 1024]u8 = undefined;
    {
        const file = try cwd.createFile(io, out_path.?, .{});
        defer file.close(io);
        var w = file.writer(io, &buf);
        try gen.write(&w.interface);
        try w.interface.flush();
    }
    if (report_path) |p| {
        const file = try cwd.createFile(io, p, .{});
        defer file.close(io);
        var w = file.writer(io, &buf);
        try gen.writeReport(&w.interface);
        try w.interface.flush();
    } else {
        var w = std.Io.File.stderr().writer(io, &buf);
        try gen.writeReport(&w.interface);
        try w.interface.flush();
    }
}

test {
    _ = css;
    _ = @import("values.zig");
    _ = Gen;
}
