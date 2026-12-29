//! The same numbers as lines, areas or bars, and a pie of their totals.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;
const charts = zui.charts;

// [data]
const months = [_][]const u8{ "Jan", "Feb", "Mar", "Apr", "May", "Jun" };
const series = [_]charts.Series{
    .{ .name = "Web", .values = &.{ 120, 150, 180, 170, 220, 260 } },
    .{ .name = "Desktop", .values = &.{ 80, 90, 120, 160, 180, 190 } },
};
// [/data]

const Kind = enum { line, area, bar };

pub const Plots = struct {
    kind: Kind = .line,

    // [render]
    pub fn render(self: *Plots, cx: *zui.RenderCx) *zui.Element {
        const options: charts.Options = .{
            .label = "Downloads",
            .x = .{ .names = &months },
            .series = &series,
            .stacked = self.kind == .area,
            .style = .{ .flex_grow = 1, .min_width = .px(260), .height = .px(200) },
        };
        return ui.col(cx, .{ .style = .{ .padding = .px(16), .gap = .px(16), .align_items = .start } }).children(.{
            kit.segmented(cx, Kind, .{ .label = "Chart", .bind = &self.kind }),
            ui.row(cx, .{ .style = .{ .gap = .px(24), .flex_wrap = .wrap, .width = .pct(100) } }).children(.{
                switch (self.kind) {
                    .line => charts.line(cx, options),
                    .area => charts.area(cx, options),
                    .bar => charts.bar(cx, options),
                },
                charts.pie(cx, .{
                    .label = "Total",
                    .slices = &.{ .{ .name = "Web", .value = 1100 }, .{ .name = "Desktop", .value = 820 } },
                    .hole = 0.6,
                    .style = .{ .flex_grow = 1, .height = .px(160) },
                }),
            }),
        });
    }
    // [/render]
};

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Plots, .{}), .{ .title = "Charts", .size = .{ 660, 310 } });
}

test "every kind draws" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    var h: zui.app.Headless = .init(app, try app.view(Plots, .{}), .{ 640, 310 });
    defer h.deinit();
    try h.settle();
    for ([_][]const u8{ "Area", "Bar" }) |name| try h.clickOn(.radio, name);
}
