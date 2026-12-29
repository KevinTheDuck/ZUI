//! Pictures of the examples for the site, in light and dark:
//!
//!   zig build pictures   # writes site/images

const std = @import("std");
const zui = @import("zui");

pub const shots = .{
    .{ "counter", @import("counter").Counter, 480, 220 },
    .{ "tasks", @import("tasks.zig").Tasks, 480, 300 },
    .{ "views", @import("views.zig").Shop, 400, 310 },
    .{ "styles", @import("styles.zig").Packs, 560, 180 },
    .{ "actions", @import("actions.zig").Reader, 480, 180 },
    .{ "forms", @import("forms.zig").Account, 440, 460 },
    .{ "lists", @import("lists.zig").Cities, 480, 300 },
    .{ "motion", @import("motion.zig").Motion, 420, 290 },
    .{ "controls", @import("controls.zig").Controls, 560, 330 },
    .{ "drawing", @import("drawing.zig").Week, 640, 210 },
    .{ "title_bar", @import("title_bar.zig").Editor, 520, 200 },
    .{ "board", @import("board.zig").Board, 520, 240 },
    .{ "layout", @import("layout.zig").Layout, 600, 270 },
    .{ "plots", @import("plots.zig").Plots, 660, 310 },
    .{ "pixels", @import("pixels.zig").Life, 528, 330 },
    .{ "saved", @import("saved.zig").Reader, 480, 200 },
    .{ "regions", @import("regions.zig").Regions, 480, 370 },
};

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const dir = if (args.len > 1) args[1] else return error.NoFolder;
    try take(init, dir, .system, &.{});
    try takeComponents(init, dir);
}

/// Draws the examples of the components' pages, as `kit-button-light.png`.
fn takeComponents(init: std.process.Init, dir: []const u8) !void {
    const all = @import("components.zig").all;
    inline for (@typeInfo(@TypeOf(all)).@"struct".field_names) |name| for ([_]zui.App.Scheme{ .light, .dark }) |scheme| {
        const example = @field(all, name);
        const app = try zui.App.create(init.gpa, .{ .io = init.io });
        defer app.destroy();
        app.setScheme(scheme);
        const view = try app.view(example.Example, .{});
        var h: zui.app.Headless = .init(app, view, .{ example.size[0], example.size[1] });
        defer h.deinit();
        try h.settle();
        try h.loadImages();
        try h.advance(700);
        try h.savePicture(init.io, try std.fmt.allocPrint(init.arena.allocator(), "{s}/kit-{s}-{t}.png", .{ dir, name, scheme }), .{ .scale = 2 });
    };
}

/// Draws all of them into `dir`, but for those of the examples `without`.
pub fn take(init: std.process.Init, dir: []const u8, font: zui.App.DefaultFont, without: []const []const u8) !void {
    inline for (shots) |s| if (for (without) |w| (if (std.mem.eql(u8, s[0], w)) break false) else true) for ([_]zui.App.Scheme{ .light, .dark }) |scheme| {
        const app = try zui.App.create(init.gpa, .{ .io = init.io, .default_font = font });
        defer app.destroy();
        app.setScheme(scheme);
        if (comptime std.mem.eql(u8, s[0], "actions")) try @import("actions.zig").setUp(app);
        const view = try app.view(s[1], if (@hasField(s[1], "io")) .{ .io = init.io } else .{});
        var h: zui.app.Headless = .init(app, view, .{ s[2], s[3] });
        defer h.deinit();
        try h.settle();
        if (comptime std.mem.eql(u8, s[0], "tasks")) for ([_][]const u8{ "Water the plants", "Call the bank", "Book a table" }) |t| {
            try h.fill(.text_input, "What needs doing?", t);
            try h.press("enter");
        };
        if (comptime std.mem.eql(u8, s[0], "tasks")) try h.clickOn(.checkbox, "Water the plants");
        // Off everything, so that nothing is hovered or has the focus ring.
        if (comptime !std.mem.eql(u8, s[0], "lists")) try h.click(4, @floatFromInt(s[3] - 4));
        try h.move(-10, -10);
        try h.advance(700);
        const path = try std.fmt.allocPrint(init.arena.allocator(), "{s}/{s}-{t}.png", .{ dir, s[0], scheme });
        try h.savePicture(init.io, path, .{ .scale = 2 });
    };
}
