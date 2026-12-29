//! Conway's Game of Life, written to a pixel buffer.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

const width = 120;
const height = 60;

// [life]
pub const Life = struct {
    alive: [height][width]bool = @splat(@splat(false)),
    rgba: [height * width][4]u8 = @splat(@splat(0)),
    picture: zui.Pixels = .{ .width = width, .height = height },
    running: bool = true,

    pub fn mounted(self: *Life, cx: *zui.EventCx) !void {
        var random: std.Random.DefaultPrng = .init(7);
        for (&self.alive) |*row| for (row) |*cell| {
            cell.* = random.random().uintLessThan(u8, 4) == 0;
        };
        self.draw();
        _ = try cx.after(80, self, tick);
    }

    fn draw(self: *Life) void {
        for (&self.rgba, 0..) |*pixel, i| pixel.* = if (self.alive[i / width][i % width]) .{ 79, 127, 224, 255 } else @splat(0);
        self.picture.rgba = @ptrCast(&self.rgba);
        // Uploads the buffer again.
        self.picture.version += 1;
    }

    fn tick(self: *Life, cx: *zui.EventCx) !void {
        if (self.running) {
            self.step();
            self.draw();
            cx.notify();
        }
        _ = try cx.after(80, self, tick);
    }

    pub fn render(self: *Life, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(12), .align_items = .start } }).children(.{
            ui.surface(cx, .{
                .style = .{ .width = .px(480), .max_width = .pct(100), .aspect_ratio = 2, .radius = .px(8), .background = .surface },
                .a11y = .{ .role = .image, .label = "Game of Life" },
            }, .{ .pixels = &self.picture, .smooth = false }),
            kit.toggleSwitch(cx, .{ .text = "Running", .bind = &self.running }),
        });
    }
    // [/life]

    fn step(self: *Life) void {
        const now = self.alive;
        for (&self.alive, 0..) |*row, y| for (row, 0..) |*cell, x| {
            var near: u8 = 0;
            for ([_]usize{ height - 1, 0, 1 }) |dy| for ([_]usize{ width - 1, 0, 1 }) |dx| {
                if (dx != 0 or dy != 0) near += @intFromBool(now[(y + dy) % height][(x + dx) % width]);
            };
            cell.* = near == 3 or near == 2 and now[y][x];
        };
    }
};

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Life, .{}), .{ .title = "Life", .size = .{ 528, 330 } });
}

test "it steps while it runs" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Life, .{});
    var h: zui.app.Headless = .init(app, view, .{ 528, 330 });
    defer h.deinit();
    try h.settle();
    const before = view.get(app).?.picture.version;
    try h.advance(200);
    try std.testing.expect(view.get(app).?.picture.version > before);
    try h.clickOn(.toggle_switch, "Running");
    const stopped = view.get(app).?.picture.version;
    try h.advance(200);
    try std.testing.expectEqual(stopped, view.get(app).?.picture.version);
}
