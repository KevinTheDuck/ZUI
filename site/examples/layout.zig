//! A header, a sidebar, a grid of cards and a footer, which stack in a narrow window.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

// [page]
const page: zui.Style = .{ .display = .flex, .flex_direction = .column, .height = .pct(100) };
const header: zui.Style = .{ .padding = .xy(.px(16), .px(10)), .align_items = .center, .background = .surface };

/// The sidebar keeps its width and the content takes the rest.
const body: zui.Style = .{ .flex_grow = 1, .min_height = .zero, .media = &.{.{ .max_width = .px(480), .style = &stacked }} };
const stacked: zui.Style = .{ .flex_direction = .column };
const sidebar: zui.Style = .{ .width = .px(140), .flex_shrink = 0, .padding = .px(16), .gap = .px(8) };
const content: zui.Style = .{ .flex_grow = 1, .min_width = .zero, .padding = .px(16), .overflow_y = .auto };
// [/page]

// [grid]
/// Three columns of the same width. The first card spans two of them.
const cards: zui.Style = .{
    .display = .grid,
    .gap = .px(12),
    .grid_template_columns = &.{ .fraction(1), .fraction(1), .fraction(1) },
    .media = &.{.{ .max_width = .px(480), .style = &one_column }},
};
const one_column: zui.Style = .{ .grid_template_columns = &.{.fraction(1)} };
const card: zui.Style = .{ .padding = .px(14), .radius = .px(8), .background = .surface, .position = .relative };
const wide: zui.Style = .{ .grid_column = .{ .span = 2 }, .media = &.{.{ .max_width = .px(480), .style = &.{ .grid_column = .{ .span = 1 } } }} };
/// Placed in the corner of the card, outside the flow.
const corner: zui.Style = .{ .position = .absolute, .inset = .{ .top = .px(10), .right = .px(10) } };
// [/grid]

pub const Layout = struct {
    // [render]
    pub fn render(_: *Layout, cx: *zui.RenderCx) *zui.Element {
        return ui.div(cx, .{ .class = &.{&page} }).children(.{
            ui.row(cx, .{ .class = &.{&header} }).children(.{ "Library", ui.spacer(cx), kit.button(cx, .{ .text = "Add", .size = .sm }) }),
            ui.row(cx, .{ .class = &.{&body} }).children(.{
                ui.col(cx, .{ .class = &.{&sidebar} }).children(.{ "Albums", "Artists", "Playlists" }),
                ui.div(cx, .{ .class = &.{&content} }).child(
                    ui.div(cx, .{ .class = &.{&cards} }).children(.{
                        ui.div(cx, .{ .class = &.{ &card, &wide } }).children(.{ "Recently added", kit.badge(cx, .{ .text = "4 new", .kind = .info, .class = &.{&corner} }) }),
                        ui.div(cx, .{ .class = &.{&card} }).child("Favorites"),
                        ui.div(cx, .{ .class = &.{&card} }).child("Rock"),
                        ui.div(cx, .{ .class = &.{&card} }).child("Jazz"),
                        ui.div(cx, .{ .class = &.{&card} }).child("Classical"),
                    }),
                ),
            }),
        });
    }
    // [/render]
};

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Layout, .{}), .{ .title = "Layout", .size = .{ 600, 240 } });
}

test "the cards stack in a narrow window" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    var heights: [2]usize = undefined;
    for ([_]f32{ 600, 360 }, &heights) |width, *lines| {
        const view = try app.view(Layout, .{});
        defer app.release(view);
        var h: zui.app.Headless = .init(app, view, .{ width, 400 });
        defer h.deinit();
        try h.settle();
        const tree = try h.dumpAlloc(std.testing.allocator);
        defer std.testing.allocator.free(tree);
        lines.* = std.hash.Wyhash.hash(0, tree);
    }
    try std.testing.expect(heights[0] != heights[1]);
}
