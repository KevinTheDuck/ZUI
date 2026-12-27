//! Whole windows of what apps should never show but will.

const std = @import("std");
const element = @import("element");
const style = @import("style");
const App = @import("App.zig");
const Headless = @import("Headless.zig");

const ui = element.ui;
const testing = std.testing;

const damaged = [_][]const u8{
    "日本語"[0..8],
    "hi 👋"[0..5],
    "caf\xe9",
    "ab \xff\xfe cd \xe2\x82 ef \xf0\x9f",
};

const Label = struct {
    text: []const u8,
    case: ?style.TextTransform = null,

    pub fn render(self: *Label, cx: *App.RenderCx) *element.Element {
        return ui.col(cx, .{ .style = .{ .width = .px(60), .text_transform = self.case } }).children(.{
            self.text,
            ui.rich(cx, .{}, &.{ .{ .text = self.text }, .{ .text = self.text, .font_weight = 700 } }),
        });
    }
};

test "labels and rich text of damaged text, in any case" {
    for (damaged) |s| for ([_]?style.TextTransform{ null, .uppercase, .capitalize }) |case| {
        const app: *App = try .create(testing.allocator, .{});
        defer app.destroy();
        var h: Headless = .init(app, try app.view(Label, .{ .text = s, .case = case }), .{ 200, 200 });
        defer h.deinit();
        try h.settle();
    };
}

const Nested = struct {
    deep: usize,
    around: enum { block, row, grid, rows_and_blocks },

    pub fn render(self: *Nested, cx: *App.RenderCx) *element.Element {
        var el = ui.div(cx, .{}).child("x");
        for (0..self.deep) |i| el = (switch (self.around) {
            .block => ui.div(cx, .{}),
            .row => ui.row(cx, .{}),
            .grid => ui.div(cx, .{ .style = .{ .display = .grid } }),
            .rows_and_blocks => if (i % 2 == 0) ui.row(cx, .{}) else ui.div(cx, .{ .style = .{ .padding = .all(.pct(0.1)) } }),
        }).child(el);
        return el;
    }
};

test "boxes nested deep lay out in time that grows with how many there are" {
    // Were a level to lay out the next more than once each time, none of these would end.
    for ([_]Nested{
        .{ .deep = 1000, .around = .block },
        .{ .deep = 300, .around = .row },
        .{ .deep = 100, .around = .grid },
        .{ .deep = 60, .around = .rows_and_blocks },
    }) |nested| {
        const app: *App = try .create(testing.allocator, .{});
        defer app.destroy();
        var h: Headless = .init(app, try app.view(Nested, nested), .{ 200, 200 });
        defer h.deinit();
        try h.settle();
    }
}
