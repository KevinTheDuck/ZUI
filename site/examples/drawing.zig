//! A drawing on a canvas, with regions the pointer finds, and a chart from the library.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const charts = zui.charts;

const days = [_][]const u8{ "Mon", "Tue", "Wed", "Thu", "Fri", "Sat", "Sun" };
const steps = [_]f64{ 6200, 8100, 5400, 9800, 7600, 12100, 4300 };

pub const Week = struct {
    over: ?u64 = null,

    // [canvas]
    fn rings(self: *const Week, c: *zui.Canvas) void {
        const middle = [2]f32{ c.width / 2, c.height / 2 };
        for ([_]f32{ 0.82, 0.6, 0.45 }, [_]zui.style.ColorRef{ .accent, .success, .warning }, 0..) |share, color, i| {
            const radius = c.height / 2 - 8 - @as(f32, @floatFromInt(i)) * 14;
            var track = c.path();
            track.circle(middle[0], middle[1], radius);
            c.stroke(&track, .{ .color = .border, .width = 8 });
            var ring = c.path();
            ring.arc(middle[0], middle[1], radius, -std.math.pi / 2.0, std.math.tau * share);
            c.stroke(&ring, .{ .color = color, .width = if (self.over == i) 11 else 8, .cap = .round });
            c.region(i, .{ .path = &track });
        }
    }
    // [/canvas]

    fn point(self: *Week, cx: *zui.EventCx, e: *zui.MouseEvent) void {
        if (std.meta.eql(self.over, e.region)) return;
        self.over = e.region;
        cx.notify();
    }

    // [render]
    pub fn render(self: *Week, cx: *zui.RenderCx) *zui.Element {
        return ui.row(cx, .{ .style = .{ .padding = .px(24), .gap = .px(24) } }).children(.{
            ui.canvas(cx, .{ .style = .{ .width = .px(160), .height = .px(160) }, .on_mouse_move = .on0(cx, self, point) }, .on0(cx, self, rings)),
            charts.bar(cx, .{
                .label = "Steps",
                .x = .{ .names = &days },
                .series = &.{.{ .name = "Steps", .values = &steps }},
                .style = .{ .flex_grow = 1, .height = .px(160) },
            }),
        });
    }
    // [/render]
};

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Week, .{}), .{ .title = "Drawing", .size = .{ 640, 220 } });
}

test "it draws" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    var h: zui.app.Headless = .init(app, try app.view(Week, .{}), .{ 640, 220 });
    defer h.deinit();
    try h.settle();
}
