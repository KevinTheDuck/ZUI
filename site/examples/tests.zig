//! The tests of all the examples, as one program: each alone would compile most of ZUI again.

const std = @import("std");
const zui = @import("zui");

test {
    _ = @import("actions.zig");
    _ = @import("board.zig");
    _ = @import("components.zig");
    _ = @import("controls.zig");
    _ = @import("drawing.zig");
    _ = @import("forms.zig");
    _ = @import("jobs.zig");
    _ = @import("layout.zig");
    _ = @import("lists.zig");
    _ = @import("motion.zig");
    _ = @import("pixels.zig");
    _ = @import("plots.zig");
    _ = @import("regions.zig");
    _ = @import("saved.zig");
    _ = @import("snippets.zig");
    _ = @import("styles.zig");
    _ = @import("tasks.zig");
    _ = @import("title_bar.zig");
    _ = @import("views.zig");
    _ = @import("windows.zig");
}

const start = @import("components.zig").start;
/// The width of a window in the page of a phone.
const narrow = 330;
/// The font of the site: those of systems differ in size.
const font: zui.App.DefaultFont = .{ .bytes = .{ .name = "Outfit", .data = zui.bundled_fonts.outfit } };

fn expectNoBars(app: *zui.App, name: []const u8, view: anytype, size: [2]f32, both: bool) !void {
    var h: zui.app.Headless = .init(app, view, size);
    defer h.deinit();
    try h.settle();
    const bars = h.window.frame.viewport.bars;
    if (bars[0] or both and bars[1]) {
        std.debug.print("{s} does not fit in {d}x{d}\n", .{ name, size[0], size[1] });
        return error.Overflows;
    }
}

test "every example fits in its window, and in the width of a phone" {
    var failed = false;
    inline for (@import("pictures.zig").shots) |s| {
        for ([_]f32{ s[2], narrow }) |width| {
            const app = try zui.App.create(std.testing.allocator, .{ .default_font = font });
            defer app.destroy();
            expectNoBars(app, s[0], try app.view(s[1], if (@hasField(s[1], "io")) .{ .io = std.testing.io } else try start(s[1], app)), .{ width, s[3] }, width == s[2]) catch |e| if (e == error.Overflows) {
                failed = true;
            } else return e;
        }
    }
    const all = @import("components.zig").all;
    inline for (@typeInfo(@TypeOf(all)).@"struct".field_names) |name| {
        const example = @field(all, name);
        for ([_]f32{ example.size[0], narrow }) |width| {
            const app = try zui.App.create(std.testing.allocator, .{ .default_font = font });
            defer app.destroy();
            expectNoBars(app, name, try app.view(example.Example, try start(example.Example, app)), .{ width, example.size[1] }, width == example.size[0]) catch |e| if (e == error.Overflows) {
                failed = true;
            } else return e;
        }
    }
    try std.testing.expect(!failed);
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
