//! The examples of the components' pages: `zig build run-example-components -- button`.

const std = @import("std");
const zui = @import("zui");

pub const all = .{
    .button = @import("components/button.zig"),
    .check = @import("components/check.zig"),
    .choice = @import("components/choice.zig"),
    .select = @import("components/select.zig"),
    .combo = @import("components/combo.zig"),
    .field = @import("components/field.zig"),
    .number = @import("components/number.zig"),
    .slider = @import("components/slider.zig"),
    .dates = @import("components/dates.zig"),
    .color = @import("components/color.zig"),
    .menu = @import("components/menu.zig"),
    .menu_bar = @import("components/menu_bar.zig"),
    .palette = @import("components/palette.zig"),
    .popover = @import("components/popover.zig"),
    .tooltip = @import("components/tooltip.zig"),
    .modal = @import("components/modal.zig"),
    .toast = @import("components/toast.zig"),
    .tabs = @import("components/tabs.zig"),
    .split = @import("components/split.zig"),
    .dock = @import("components/dock.zig"),
    .scroll = @import("components/scroll.zig"),
    .list = @import("components/list.zig"),
    .table = @import("components/table.zig"),
    .tree = @import("components/tree.zig"),
    .Selection = @import("components/Selection.zig"),
    .pager = @import("components/pager.zig"),
    .disclosure = @import("components/disclosure.zig"),
    .bars = @import("components/bars.zig"),
    .feedback = @import("components/feedback.zig"),
    .image = @import("components/image.zig"),
    .code = @import("components/code.zig"),
    .markdown = @import("components/markdown.zig"),
    .svg_view = @import("components/svg_view.zig"),
    .icons = @import("components/icons.zig"),
};
const Name = std.meta.FieldEnum(@TypeOf(all));

/// An example as it is shown: with what its `sample` puts in it.
pub fn start(comptime Example: type, app: *zui.App) !Example {
    return if (@hasDecl(Example, "sample")) Example.sample(app) else .{};
}

pub fn run(init: std.process.Init, name: []const u8) !void {
    switch (std.meta.stringToEnum(Name, name) orelse return error.NoSuchExample) {
        inline else => |n| {
            const example = @field(all, @tagName(n));
            const app = try zui.App.create(init.gpa, .{ .io = init.io });
            defer app.destroy();
            try app.run(try app.view(example.Example, try start(example.Example, app)), .{ .title = "ZUI", .size = example.size });
        },
    }
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    try run(init, if (args.len > 1) args[1] else "button");
}

test "every component's example is here and renders" {
    var dir = try std.Io.Dir.cwd().openDir(std.testing.io, "site/examples/components", .{ .iterate = true });
    defer dir.close(std.testing.io);
    var files: usize = 0;
    var it = dir.iterate();
    while (try it.next(std.testing.io)) |entry| files += @intFromBool(std.mem.endsWith(u8, entry.name, ".zig"));
    try std.testing.expectEqual(files, std.enums.values(Name).len);
    inline for (comptime std.enums.values(Name)) |n| {
        const example = @field(all, @tagName(n));
        errdefer std.debug.print("in the example of {t}\n", .{n});
        const app = try zui.App.create(std.testing.allocator, .{});
        defer app.destroy();
        const view = try app.view(example.Example, try start(example.Example, app));
        var h: zui.app.Headless = .init(app, view, .{ example.size[0], example.size[1] });
        defer h.deinit();
        try h.settle();
    }
}
