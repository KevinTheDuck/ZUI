//! `ui.canvas` in a window.

const std = @import("std");
const element = @import("element");
const App = @import("App.zig");
const Headless = @import("Headless.zig");
const Renderer = @import("render").Renderer;
const scene = @import("scene");
const ui = element.ui;
const Canvas = element.Canvas;
const testing = std.testing;

const Bars = struct {
    values: []const f32 = &.{ 0.25, 1, 0.5 },
    drawn: u32 = 0,
    size: [2]f32 = .{ 0, 0 },
    at: ?usize = null,
    moved: bool = false,

    fn draw(self: *Bars, c: *Canvas, tall: f32) void {
        self.drawn += 1;
        self.size = .{ c.width, c.height };
        c.save();
        if (self.moved) c.translate(0, 20);
        const w = c.width / 3;
        for (self.values, 0..) |v, i| {
            const b: @FieldType(element.Element, "bounds") = .{ .x = w * @as(f32, @floatFromInt(i)), .y = tall * (1 - v), .w = w, .h = tall * v };
            c.rect(b, .{ .color = .hex("#6db5ff") });
            c.region(i, .{ .rect = b });
        }
        c.restore();
        // Not under the translation: over the last bar's top.
        var dot = c.path();
        dot.circle(250, 60, 8);
        c.fill(&dot, .{});
        c.region(9, .{ .path = &dot });
        // Saved and not restored: ends with the drawing.
        c.save();
        c.clip(.{ .x = 0, .y = 0, .w = 1, .h = 1 }, 0);
        c.opacity(0.5);
        c.text(c.fmt("{d}%", .{100}), .{ 0, 0 }, .{ .size = 10 });
    }
    fn move(self: *Bars, e: *element.MouseEvent) void {
        self.at = e.region;
    }
    pub fn render(self: *Bars, cx: *App.RenderCx) *element.Element {
        return ui.div(cx, .{}).child(ui.canvas(cx, .{
            .style = .{ .width = .px(320), .height = .px(120), .padding = .px(10) },
            .on_mouse_move = .on(cx, self, move, .{}),
        }, .on(cx, self, draw, .{@as(f32, 100)})));
    }
};

test "a canvas draws in its content box, and the pointer finds the parts it numbered" {
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Bars, .{});
    var h: Headless = .init(app, v, .{ 400, 200 });
    defer h.deinit();
    try h.settle();
    const bars = v.get(app).?;
    try testing.expectEqual([2]f32{ 300, 100 }, bars.size);
    const cases = [_]struct { [2]f32, ?usize }{
        .{ .{ 20, 100 }, 0 },
        .{ .{ 20, 50 }, null },
        .{ .{ 150, 15 }, 1 },
        .{ .{ 300, 90 }, 2 },
        .{ .{ 260, 70 }, 9 },
        // In the padding.
        .{ .{ 5, 100 }, null },
    };
    for (cases) |c| {
        try h.move(c[0][0], c[0][1]);
        testing.expectEqual(c[1], bars.at) catch |err| {
            std.debug.print("at {any}\n", .{c[0]});
            return err;
        };
    }
    bars.moved = true;
    h.window.dirty = true;
    try h.settle();
    // Drawn again, further down: the regions with it.
    try testing.expect(bars.drawn >= 2);
    try h.move(150, 15);
    try testing.expectEqual(null, bars.at);
    try h.move(150, 35);
    try testing.expectEqual(1, bars.at);
}

const Spinner = struct {
    drawn: u32 = 0,
    stop: bool = false,

    fn draw(self: *Spinner, c: *Canvas) void {
        self.drawn += 1;
        var arc = c.path();
        const a: f32 = @floatFromInt(@mod(c.now_ms, 1000));
        arc.arc(10, 10, 8, a, a + 4);
        c.stroke(&arc, .{ .width = 2, .cap = .round });
        if (!self.stop) c.animate();
    }
    pub fn render(self: *Spinner, cx: *App.RenderCx) *element.Element {
        return ui.canvas(cx, .{ .style = .{ .width = .px(20), .height = .px(20) } }, .on(cx, self, draw, .{}));
    }
};

test "a canvas that animates gets frames until it stops asking" {
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Spinner, .{});
    var h: Headless = .init(app, v, .{ 100, 100 });
    defer h.deinit();
    try h.advance(16);
    const s = v.get(app).?;
    const first = s.drawn;
    for (0..5) |_| try h.advance(16);
    try testing.expect(s.drawn >= first + 5);
    s.stop = true;
    try h.advance(16);
    const last = s.drawn;
    for (0..5) |_| try h.advance(16);
    try testing.expectEqual(last, s.drawn);
}

const Stage = struct {
    seen: [2]?u32 = .{ null, null },

    pub fn render(self: *Stage, cx: *App.RenderCx) *element.Element {
        return ui.surface(cx, .{ .style = .{ .width = .px(20), .height = .px(20) } }, .{ .gpu = .on0(cx, self, draw) });
    }
    fn draw(self: *Stage, gpu: *scene.Gpu) void {
        for (&self.seen) |*s| if (s.* == null) {
            s.* = gpu.restarts;
            break;
        };
    }
};

test "each picture is drawn on another device, and a surface can tell" {
    var probe = Renderer.initHeadless(testing.allocator, .{}) catch return error.SkipZigTest;
    probe.deinit();
    const app = try App.create(testing.allocator, .{ .io = testing.io });
    defer app.destroy();
    const view = try app.view(Stage, .{});
    var h: Headless = .init(app, view, .{ 40, 40 });
    defer h.deinit();
    var dir = testing.tmpDir(.{});
    defer dir.cleanup();
    const path = try std.fmt.allocPrint(testing.allocator, ".zig-cache/tmp/{s}/a.png", .{dir.sub_path});
    defer testing.allocator.free(path);
    for (0..2) |_| try h.savePicture(testing.io, path, .{});
    const seen = view.get(app).?.seen;
    try testing.expect(seen[0] != null and seen[1] != null and seen[0].? != seen[1].?);
}
