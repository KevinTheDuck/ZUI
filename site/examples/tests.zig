//! The tests of all the examples, as one program: each alone would compile most of ZUI again.

const std = @import("std");

test {
    _ = @import("actions.zig");
    _ = @import("board.zig");
    _ = @import("controls.zig");
    _ = @import("drawing.zig");
    _ = @import("forms.zig");
    _ = @import("jobs.zig");
    _ = @import("lists.zig");
    _ = @import("motion.zig");
    _ = @import("snippets.zig");
    _ = @import("styles.zig");
    _ = @import("tasks.zig");
    _ = @import("title_bar.zig");
    _ = @import("views.zig");
    _ = @import("windows.zig");
}

test "every example is here" {
    const io = std.testing.io;
    var dir = try std.Io.Dir.cwd().openDir(io, "site/examples", .{ .iterate = true });
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (!std.mem.endsWith(u8, entry.name, ".zig")) continue;
        // One is of pictures only, the other this.
        if (std.mem.eql(u8, entry.name, "pictures.zig") or std.mem.eql(u8, entry.name, "tests.zig")) continue;
        errdefer std.debug.print("{s} is not in tests.zig\n", .{entry.name});
        try std.testing.expect(std.mem.indexOf(u8, @embedFile("tests.zig"), entry.name) != null);
    }
}
