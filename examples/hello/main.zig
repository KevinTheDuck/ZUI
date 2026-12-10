const std = @import("std");
const zui = @import("zui");

const Color = zui.Color;
const Scene = zui.scene.Scene;
const Event = zui.platform.Event;

const Theme = struct {
    bg: Color,
    panel: Color,
    panel_2: Color,
    line: Color,
    shadows: []const Scene.ShadowOptions,
};

const dark: Theme = .{
    .bg = .hex("#0d0d0d"),
    .panel = .hex("#151515"),
    .panel_2 = .hex("#1b1b1b"),
    .line = Color.white.withAlpha(0.075),
    .shadows = &.{.{ .color = Color.black.withAlpha(0.42), .offset_y = 14, .blur = 34 }},
};

const light: Theme = .{
    .bg = .hex("#f2f2f0"),
    .panel = .hex("#ffffff"),
    .panel_2 = .hex("#f6f6f4"),
    .line = Color.black.withAlpha(0.08),
    .shadows = &.{
        .{ .color = Color.black.withAlpha(0.04), .offset_y = 1, .blur = 2 },
        .{ .color = Color.black.withAlpha(0.07), .offset_y = 10, .blur = 28 },
    },
};

pub fn main() !void {
    var gpa_state: std.heap.DebugAllocator(.{}) = .init;
    defer _ = gpa_state.deinit();
    const gpa = gpa_state.allocator();

    var platform = try zui.platform.Platform.init();
    defer platform.deinit();
    const window = try zui.platform.Window.open(.{ .title = "zui hello", .width = 900, .height = 520 });
    defer window.close();
    var renderer = try zui.render.Renderer.init(gpa, window);
    defer renderer.deinit();
    std.debug.print("video: {s}, gpu: {s}\n", .{ platform.videoDriver(), renderer.driverName() });

    var scene: Scene = .{};
    defer scene.deinit(gpa);

    var dirty = true;
    while (true) {
        if (!dirty) {
            const event = platform.waitEvent() orelse return error.EventLoop;
            if (!handle(event, &dirty)) return;
        }
        while (platform.pollEvent()) |event| {
            if (!handle(event, &dirty)) return;
        }
        if (dirty) {
            const scale = window.scale();
            const px = window.sizePx();
            scene.scale = scale;
            try build(&scene, gpa, @as(f32, @floatFromInt(px[0])) / scale, @as(f32, @floatFromInt(px[1])) / scale);
            try renderer.draw(&scene, dark.bg);
            dirty = false;
        }
    }
}

fn handle(event: Event, dirty: *bool) bool {
    switch (event) {
        .quit, .close_requested => return false,
        .resized, .scale_changed, .exposed => dirty.* = true,
        else => {},
    }
    return true;
}

fn build(scene: *Scene, gpa: std.mem.Allocator, w: f32, h: f32) !void {
    scene.clear();
    const half = w / 2;
    try side(scene, gpa, dark, .{ .x = 0, .y = 0, .w = half, .h = h });
    try side(scene, gpa, light, .{ .x = half, .y = 0, .w = w - half, .h = h });
    try scene.finish(gpa);
}

fn side(scene: *Scene, gpa: std.mem.Allocator, theme: Theme, area: zui.scene.Bounds) !void {
    try scene.addQuad(gpa, area, .{ .background = theme.bg });

    const panel: zui.scene.Bounds = .{ .x = area.x + (area.w - 320) / 2, .y = area.y + (area.h - 200) / 2, .w = 320, .h = 200 };
    const panel_radii: zui.scene.Corners = .all(12);
    for (theme.shadows) |s| try scene.addShadow(gpa, .{ .bounds = panel, .radii = panel_radii }, s);
    try scene.addQuad(gpa, panel, .{
        .background = theme.panel,
        .border_color = theme.line,
        .border_widths = .all(1),
        .corner_radii = panel_radii,
    });

    const button: zui.scene.Bounds = .{ .x = panel.x + 24, .y = panel.y + panel.h - 24 - 36, .w = 132, .h = 36 };
    try scene.addQuad(gpa, button, .{
        .background = theme.panel_2,
        .border_color = theme.line,
        .border_widths = .all(1),
        .corner_radii = .all(10),
    });
}
