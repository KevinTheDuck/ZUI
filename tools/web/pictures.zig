//! What the browser's renderer is to draw as the desktop's: the documentation's examples, and all
//! a scene can hold. Built for both, `zig build test-pictures` compares what they write.
//!
//!   pictures <folder>

const std = @import("std");
const zui = @import("zui");
const Color = zui.Color;
const Scene = zui.scene.Scene;
const Bounds = zui.scene.Bounds;

const width = 640;
const height = 480;

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const dir = if (args.len > 1) args[1] else return error.NoFolder;
    // The same letters on every system.
    // A page has no window buttons, and writes other scripts with the fonts of the browser.
    try @import("examples").take(init, dir, .{ .bytes = .{ .data = @embedFile("font") } }, &.{ "title_bar", "regions" });

    const gpa = init.gpa;
    var platform = try zui.platform.Platform.init();
    defer platform.deinit();
    for ([_]f32{ 1, 1.25, 2 }) |scale| {
        var renderer = try zui.render.Renderer.initHeadless(gpa, .{});
        defer renderer.deinit();
        var scene: Scene = .{ .scale = scale, .view = .{ .x = 0, .y = 0, .w = width, .h = height } };
        defer scene.deinit(gpa);
        const size: [2]u32 = .{ @intFromFloat(width * scale), @intFromFloat(height * scale) };
        const clear: Color = .hex("#f4f4f2");
        try effects(&scene, gpa, renderer.atlas());
        try scene.finish(gpa);
        try save(init, &renderer, &scene, size, clear, dir, "effects", scale);

        // The same under a circle of the next, as a theme reveal draws.
        try renderer.freeze(&scene, size, clear);
        scene.clear();
        const all: Bounds = .{ .x = 0, .y = 0, .w = width, .h = height };
        try scene.addFrozenFrame(gpa, all);
        try scene.pushClip(gpa, .{ .x = 170, .y = 90, .w = 300, .h = 300 }, .all(150));
        try scene.addQuad(gpa, all, .{ .background = .hex("#0d0d0d") });
        try effects(&scene, gpa, renderer.atlas());
        scene.popClip();
        try scene.finish(gpa);
        try save(init, &renderer, &scene, size, clear, dir, "reveal", scale);
    }
}

fn save(init: std.process.Init, renderer: *zui.render.Renderer, scene: *const Scene, size: [2]u32, clear: Color, dir: []const u8, name: []const u8, scale: f32) !void {
    const pixels = try renderer.snapshot(init.gpa, scene, size, clear);
    defer init.gpa.free(pixels);
    const path = try std.fmt.allocPrint(init.arena.allocator(), "{s}/{s}-{d}.png", .{ dir, name, scale });
    const file = try std.Io.Dir.cwd().createFile(init.io, path, .{});
    defer file.close(init.io);
    var buf: [64 * 1024]u8 = undefined;
    var w = file.writer(init.io, &buf);
    try zui.core.png.writeRgba(&w.interface, size[0], size[1], pixels);
    try w.interface.flush();
}

const probe: zui.scene.Shader = .{
    .spv = @embedFile("probe.spv"),
    .msl = @embedFile("probe.msl"),
    .dxil = @embedFile("probe.dxil"),
    .glsl = @embedFile("probe.glsl"),
    .wgsl = @embedFile("probe.wgsl"),
};

/// Kept, as surfaces are read when the scene is drawn.
const checks = blk: {
    @setEvalBranchQuota(10_000);
    var rgba: [32 * 32 * 4]u8 = undefined;
    for (0..32) |y| for (0..32) |x| {
        rgba[(y * 32 + x) * 4 ..][0..4].* = .{ x * 8, y * 8, if ((x / 4 + y / 4) % 2 == 0) 255 else 0, 255 };
    };
    break :blk rgba;
};

fn effects(scene: *Scene, gpa: std.mem.Allocator, atlas: zui.scene.Atlas) !void {
    // A row of boxes: gradients, and borders of every style.
    const stops = [_]Scene.ColorStop{ .{ .color = .hex("#ff6b78"), .offset = 0 }, .{ .color = Color.hex("#6db5ff").withAlpha(0.4), .offset = 0.6 }, .{ .color = .hex("#5be38a"), .offset = 1 } };
    const close = [_]Scene.ColorStop{ .{ .color = .hex("#fefa3d"), .offset = 0 }, .{ .color = .hex("#ff5de7"), .offset = 0.2 } };
    try scene.addQuad(gpa, .{ .x = 10, .y = 10, .w = 90, .h = 70 }, .{ .gradient = .linear(35, 90, 70, &stops), .corner_radii = .all(12) });
    try scene.addQuad(gpa, .{ .x = 110, .y = 10, .w = 90, .h = 70 }, .{ .gradient = .{ .paint = .radial, .geometry = .{ 45, 35, 60, 40 }, .stops = &stops } });
    try scene.addQuad(gpa, .{ .x = 210, .y = 10, .w = 90, .h = 70 }, .{ .gradient = .{ .paint = .linear, .geometry = .{ 0, 0, 90, 70 }, .stops = &close, .repeating = true }, .tile = .{ 3, 3, 30, 20 } });
    for ([_]zui.scene.BorderStyle{ .solid, .dashed, .dotted, .double }, 0..) |s, i| {
        const x = 310 + 80 * @as(f32, @floatFromInt(i));
        try scene.addQuad(gpa, .{ .x = x, .y = 10, .w = 70, .h = 70 }, .{
            .background = .white,
            .border_widths = .{ .top = 6, .right = 3, .bottom = 1, .left = 4 },
            .border_colors = .{ .hex("#ff6b78"), .hex("#6db5ff"), .hex("#1a1a1a"), .hex("#5be38a") },
            .border_styles = @splat(s),
            .corner_radii = if (i % 2 == 1) .{ .top_left = 20, .bottom_right = 35 } else .{},
        });
    }
    // Shadows from sharp to soft, outside and in.
    for ([_]f32{ 0, 2, 12, 40 }, 0..) |blur, i| {
        const b: Bounds = .{ .x = 30 + 150 * @as(f32, @floatFromInt(i)), .y = 110, .w = 90, .h = 60 };
        const box: Scene.Box = .{ .bounds = b, .radii = .{ .top_left = 4, .top_right = 18, .bottom_right = 30 } };
        try scene.addShadow(gpa, box, .{ .color = Color.black.withAlpha(0.6), .blur = blur, .offset_y = 6, .spread = 2 });
        try scene.addQuad(gpa, b, .{ .background = .white, .corner_radii = box.radii });
        try scene.addShadow(gpa, box, .{ .color = .hex("#6db5ff"), .blur = blur, .offset_x = 4, .inset = true });
    }
    // Half of a group, blur over what is under it, and blur in a group, turned.
    try scene.pushLayer(gpa, .{ .x = 20, .y = 200, .w = 140, .h = 120 }, 0.5);
    try scene.addQuad(gpa, .{ .x = 20, .y = 200, .w = 90, .h = 80 }, .{ .background = .hex("#ff6b78"), .corner_radii = .all(14) });
    try scene.addQuad(gpa, .{ .x = 65, .y = 235, .w = 90, .h = 80 }, .{ .background = .hex("#6db5ff"), .corner_radii = .all(40) });
    try scene.popLayer(gpa);
    for ([_]f32{ 3, 30 }, 0..) |sigma, i| {
        const x = 180 + 150 * @as(f32, @floatFromInt(i));
        try scene.addQuad(gpa, .{ .x = x, .y = 200, .w = 60, .h = 120 }, .{ .background = .hex("#ff5de7") });
        try scene.addQuad(gpa, .{ .x = x + 60, .y = 210, .w = 70, .h = 60 }, .{ .background = .hex("#1a1a1a"), .corner_radii = .all(30) });
        const badge: Bounds = .{ .x = x + 20, .y = 230, .w = 100, .h = 60 };
        try scene.addBackdropBlur(gpa, badge, .all(10), sigma);
        try scene.addQuad(gpa, badge, .{ .background = Color.white.withAlpha(0.3), .border_color = .white, .border_widths = .all(1), .corner_radii = .all(10) });
    }
    try scene.pushTransform(gpa, zui.scene.Transform.rotate(0.2).around(560, 260));
    try scene.pushLayer(gpa, .{ .x = 490, .y = 200, .w = 140, .h = 120 }, 0.8);
    try scene.addQuad(gpa, .{ .x = 490, .y = 200, .w = 70, .h = 120 }, .{ .background = .hex("#5be38a") });
    try scene.addBackdropBlur(gpa, .{ .x = 520, .y = 220, .w = 80, .h = 70 }, .all(6), 4);
    try scene.addQuad(gpa, .{ .x = 520, .y = 220, .w = 80, .h = 70 }, .{ .border_color = .black, .border_widths = .all(2), .corner_radii = .all(6) });
    try scene.popLayer(gpa);
    scene.popTransform();
    // Clips in clips: a star, crossing itself, and an ellipse, turned.
    try scene.pushClipPolygon(gpa, &.{ .{ 85, 340 }, .{ 125, 465 }, .{ 20, 388 }, .{ 150, 388 }, .{ 45, 465 } });
    try scene.pushTransform(gpa, zui.scene.Transform.rotate(0.4).around(85, 400));
    try scene.pushClipEllipse(gpa, .{ 85, 405 }, .{ 70, 45 });
    try scene.addQuad(gpa, .{ .x = 0, .y = 330, .w = 180, .h = 150 }, .{ .gradient = .linear(90, 180, 150, &stops), .background = .hex("#1a1a1a") });
    scene.popClip();
    scene.popTransform();
    scene.popClip();
    // Paths, an image, and what apps fill: pixels, sharp and smooth, and a shader.
    var path: zui.scene.Path = .{};
    defer path.deinit(gpa);
    try path.moveTo(gpa, 180, 440);
    try path.cubicTo(gpa, 210, 300, 250, 520, 280, 360);
    try scene.strokePath(gpa, atlas, &path, .{ .ink = .{ .color = .hex("#1a1a1a") }, .style = .{ .width = 5, .cap = .round, .dash = &.{ 14, 9 } } });
    const tile = atlas.get(.{ .kind = .poly, .id = 77 }) orelse try atlas.insert(.{ .kind = .poly, .id = 77 }, .{ .width = 32, .height = 32, .pixels = &checks });
    try scene.addPolySprite(gpa, .{ .x = 300, .y = 350, .w = 70, .h = 70 }, tile, .{ .corner_radii = .all(16) });
    try scene.pushTransform(gpa, zui.scene.Transform.rotate(0.3).around(340, 445));
    try scene.addPolySprite(gpa, .{ .x = 320, .y = 430, .w = 40, .h = 30 }, tile, .{ .opacity = 0.7, .grayscale = true });
    scene.popTransform();
    for ([_]bool{ true, false }, 0..) |smooth, i| {
        _ = try scene.addSurface(gpa, .{ .x = 390 + 80 * @as(f32, @floatFromInt(i)), .y = 350, .w = 70, .h = 100 }, .{ .id = 1 + i, .size = .{ 32, 32 }, .smooth = smooth, .source = .{ .pixels = .{ .width = 32, .height = 32, .rgba = &checks, .version = 1 } } }, .{});
    }
    var params: [zui.scene.Shader.max_params]f32 = @splat(0);
    params[0] = 0.5;
    _ = try scene.addSurface(gpa, .{ .x = 550, .y = 350, .w = 80, .h = 100 }, .{ .id = 3, .size = .{ 80, 100 }, .source = .{ .shader = .{ .shader = &probe, .params = params, .now_ms = 0 } } }, .{ .corner_radii = .all(20) });
}
