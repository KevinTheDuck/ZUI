//! Atlas sprites rendered headless: `sprites out.png`. Mono sprites are generated rings, poly
//! sprites a generated image shown plain, rounded, grayscale, rotated and clipped. Before the
//! final frame it fills the atlas past its page budget so eviction runs.

const std = @import("std");
const zui = @import("zui");

const Color = zui.Color;
const Scene = zui.scene.Scene;
const Atlas = zui.scene.Atlas;

const size = [2]u32{ 640, 240 };

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len < 2) return error.MissingOutputPath;

    var platform = try zui.platform.Platform.init();
    defer platform.deinit();
    var renderer = try zui.render.Renderer.initHeadless(gpa);
    defer renderer.deinit();
    const atlas = renderer.atlas();
    var scene: Scene = .{};
    defer scene.deinit(gpa);

    var filler: [200 * 200]u8 = @splat(255);
    for (0..40) |frame| {
        scene.clear();
        for (0..10) |j| {
            const id = frame * 10 + j + 1000;
            const tile = atlas.get(.{ .kind = .mono, .id = id }) orelse try atlas.insert(.{ .kind = .mono, .id = id }, .{ .width = 200, .height = 200, .pixels = &filler });
            try scene.addMonoSprite(gpa, .{ .x = 0, .y = 0, .w = 1, .h = 1 }, tile, .transparent);
        }
        try scene.finish(gpa);
        const pixels = try renderer.snapshot(gpa, &scene, .{ 4, 4 }, .black);
        gpa.free(pixels);
    }

    scene.clear();
    const ring = try ringTile(gpa, atlas, 48);
    const image = try imageTile(gpa, atlas, 96);
    try scene.addQuad(gpa, .{ .x = 0, .y = 0, .w = 640, .h = 240 }, .{ .background = .hex("#151515") });
    const colors = [_]Color{ .hex("#6db5ff"), .hex("#ff5de7"), .hex("#fefa3d"), .hex("#5be38a") };
    for (colors, 0..) |col, i| {
        try scene.addMonoSprite(gpa, .{ .x = 20 + @as(f32, @floatFromInt(i)) * 56, .y = 20, .w = 48, .h = 48 }, ring, col);
    }
    try scene.addMonoSprite(gpa, .{ .x = 20, .y = 90, .w = 120, .h = 120 }, ring, .white);
    try scene.addPolySprite(gpa, .{ .x = 260, .y = 20, .w = 96, .h = 96 }, image, .{});
    try scene.addPolySprite(gpa, .{ .x = 370, .y = 20, .w = 96, .h = 96 }, image, .{ .corner_radii = .all(24) });
    try scene.addPolySprite(gpa, .{ .x = 480, .y = 20, .w = 96, .h = 96 }, image, .{ .grayscale = true, .opacity = 0.6 });
    try scene.pushClip(gpa, .{ .x = 260, .y = 130, .w = 200, .h = 90 }, .all(16));
    try scene.pushTransform(gpa, zui.scene.Transform.rotate(0.35).around(360, 175));
    try scene.addPolySprite(gpa, .{ .x = 300, .y = 125, .w = 120, .h = 100 }, image, .{ .corner_radii = .all(12) });
    scene.popTransform();
    scene.popClip();
    try scene.finish(gpa);

    const pixels = try renderer.snapshot(gpa, &scene, size, .black);
    defer gpa.free(pixels);
    const file = try std.Io.Dir.cwd().createFile(init.io, args[1], .{});
    defer file.close(init.io);
    var buf: [64 * 1024]u8 = undefined;
    var w = file.writer(init.io, &buf);
    try zui.core.png.writeRgba(&w.interface, size[0], size[1], pixels);
    try w.interface.flush();
    std.debug.print("batches: {d}\n", .{scene.batches.items.len});
}

fn ringTile(gpa: std.mem.Allocator, atlas: Atlas, n: u32) !Atlas.Tile {
    const px = try gpa.alloc(u8, n * n);
    defer gpa.free(px);
    const r: f32 = @floatFromInt(n);
    for (0..n) |y| for (0..n) |x| {
        const dx = @as(f32, @floatFromInt(x)) + 0.5 - r / 2;
        const dy = @as(f32, @floatFromInt(y)) + 0.5 - r / 2;
        const d = @abs(@sqrt(dx * dx + dy * dy) - r * 0.35);
        px[y * n + x] = @intFromFloat(std.math.clamp(r * 0.08 - d + 0.5, 0, 1) * 255);
    };
    return atlas.insert(.{ .kind = .mono, .id = 1 }, .{ .width = n, .height = n, .pixels = px });
}

fn imageTile(gpa: std.mem.Allocator, atlas: Atlas, n: u32) !Atlas.Tile {
    const px = try gpa.alloc(u8, n * n * 4);
    defer gpa.free(px);
    for (0..n) |y| for (0..n) |x| {
        const i = (y * n + x) * 4;
        const checker = ((x / 12) + (y / 12)) % 2 == 0;
        px[i + 0] = @intCast(x * 255 / n);
        px[i + 1] = if (checker) 200 else 90;
        px[i + 2] = @intCast(y * 255 / n);
        px[i + 3] = 255;
    };
    return atlas.insert(.{ .kind = .poly, .id = 2 }, .{ .width = n, .height = n, .pixels = px });
}
