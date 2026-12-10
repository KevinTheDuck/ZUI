//! The Library course card from B2Course, built by hand on boxes measured in Chromium
//! (`reference.html`; layout is not under test). Without arguments it opens a window;
//! `--out card.png --scale 2 --rects rects.json` renders headless for `parity.sh`.

const std = @import("std");
const zui = @import("zui");

const Color = zui.Color;
const Scene = zui.scene.Scene;
const Bounds = zui.scene.Bounds;
const Event = zui.platform.Event;

const size = [2]u32{ 768, 302 };

const Box = [4]f32;

/// Border boxes as `getBoundingClientRect` reports them.
const Rects = struct {
    card: []const Box,
    cover: []const Box,
    blobs: []const Box,
    chip: []const Box,
    bar: []const Box,
    fill: []const Box,
    buttons: []const Box,
    actions: []const Box,
};

const t = struct {
    const bg = Color.hex("#0d0d0d");
    const panel = Color.hex("#151515");
    const panel_2 = Color.hex("#1b1b1b");
    const panel_3 = Color.hex("#252525");
    const line = Color.white.withAlpha(0.075);
    const fg = Color.hex("#f2f2f2");
    const accent = Color.white;
    const info = Color.hex("#6db5ff");
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var out: ?[]const u8 = null;
    var rects_json: []const u8 = @embedFile("rects.json");
    var scale: f32 = 1;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--out") and i + 1 < args.len) {
            i += 1;
            out = args[i];
        } else if (std.mem.eql(u8, args[i], "--scale") and i + 1 < args.len) {
            i += 1;
            scale = try std.fmt.parseFloat(f32, args[i]);
        } else if (std.mem.eql(u8, args[i], "--rects") and i + 1 < args.len) {
            i += 1;
            rects_json = try std.Io.Dir.cwd().readFileAlloc(init.io, args[i], init.arena.allocator(), .limited(1 << 20));
        }
    }
    const parsed = try std.json.parseFromSlice(Rects, gpa, rects_json, .{});
    defer parsed.deinit();
    const rects = parsed.value;

    var platform = try zui.platform.Platform.init();
    defer platform.deinit();
    var scene: Scene = .{};
    defer scene.deinit(gpa);

    if (out) |path| {
        var renderer = try zui.render.Renderer.initHeadless(gpa);
        defer renderer.deinit();
        try build(&scene, gpa, rects, scale);
        const px = [2]u32{ @intFromFloat(@as(f32, @floatFromInt(size[0])) * scale), @intFromFloat(@as(f32, @floatFromInt(size[1])) * scale) };
        const pixels = try renderer.snapshot(gpa, &scene, px, t.bg);
        defer gpa.free(pixels);
        const file = try std.Io.Dir.cwd().createFile(init.io, path, .{});
        defer file.close(init.io);
        var buf: [64 * 1024]u8 = undefined;
        var w = file.writer(init.io, &buf);
        try zui.core.png.writeRgba(&w.interface, px[0], px[1], pixels);
        try w.interface.flush();
        return;
    }

    const window = try zui.platform.Window.open(.{ .title = "zui card", .width = size[0], .height = size[1] });
    defer window.close();
    var renderer = try zui.render.Renderer.init(gpa, window);
    defer renderer.deinit();
    var dirty = true;
    while (true) {
        const event = if (dirty) platform.pollEvent() else platform.waitEvent();
        if (event) |e| switch (e) {
            .quit, .close_requested => return,
            .resized, .scale_changed, .exposed => dirty = true,
            else => {},
        };
        if (dirty and platform.pollEvent() == null) {
            try build(&scene, gpa, rects, window.scale());
            try renderer.draw(&scene, t.bg);
            dirty = false;
        }
    }
}

/// Chromium paints boxes at layout positions rounded to device pixels.
fn snap(b: Box, scale: f32) Bounds {
    const x0 = @round(b[0] * scale) / scale;
    const y0 = @round(b[1] * scale) / scale;
    return .{ .x = x0, .y = y0, .w = @round((b[0] + b[2]) * scale) / scale - x0, .h = @round((b[1] + b[3]) * scale) / scale - y0 };
}

fn build(scene: *Scene, gpa: std.mem.Allocator, r: Rects, scale: f32) !void {
    scene.clear();
    scene.scale = scale;

    const card = snap(r.card[0], scale);
    const card_box: Scene.Box = .{ .bounds = card, .radii = .all(12), .border = .all(1) };
    try scene.addShadow(gpa, card_box, .{ .color = Color.black.withAlpha(0.42), .offset_y = 14, .blur = 34 });
    try scene.addQuad(gpa, card, .{
        .background = t.panel,
        .gradient = .linear(180, card.w - 2, card.h - 2, &.{
            .{ .color = Color.white.withAlpha(0.035), .offset = 0 },
            .{ .color = Color.white.withAlpha(0), .offset = 0.42 },
        }),
        .border_color = t.line,
        .border_widths = .all(1),
        .corner_radii = .all(12),
    });
    try scene.addShadow(gpa, card_box, .{ .color = Color.white.withAlpha(0.04), .offset_y = 1, .inset = true });

    const cover = snap(r.cover[0], scale);
    try scene.addQuad(gpa, cover, .{ .background = .hex("#0a0a0a"), .corner_radii = .all(10) });
    try scene.pushClip(gpa, cover, .all(10));
    const blobs = [_]struct { Color, f32 }{ .{ .hex("#6db5ff"), 0.78 }, .{ .hex("#ff5de7"), 0.65 }, .{ .hex("#fefa3d"), 0.5 } };
    for (blobs, r.blobs) |b, box| try blob(scene, gpa, snap(box, scale), b[0], b[1]);
    scene.popClip();

    try scene.addQuad(gpa, snap(r.chip[0], scale), .{
        .background = t.panel_2,
        .border_color = Color.mix(t.info, 0.35, .transparent),
        .border_widths = .all(1),
        .corner_radii = .all(999),
    });

    const bar = snap(r.bar[0], scale);
    try scene.addQuad(gpa, bar, .{ .background = t.panel_3, .corner_radii = .all(5) });
    try scene.pushClip(gpa, bar, .all(5));
    try scene.addQuad(gpa, snap(r.fill[0], scale), .{ .background = t.fg, .corner_radii = .all(5) });
    scene.popClip();

    try scene.addQuad(gpa, snap(r.actions[0], scale), .{ .border_color = t.line, .border_widths = .{ .top = 1 } });
    try scene.addQuad(gpa, snap(r.buttons[0], scale), .{
        .background = t.accent,
        .border_color = .transparent,
        .border_widths = .all(1),
        .corner_radii = .all(10),
    });
    try scene.addQuad(gpa, snap(r.buttons[1], scale), .{
        .background = t.panel_2,
        .border_color = t.line,
        .border_widths = .all(1),
        .corner_radii = .all(10),
    });

    try scene.finish(gpa);
}

fn blob(scene: *Scene, gpa: std.mem.Allocator, b: Bounds, color: Color, opacity: f32) !void {
    try scene.addQuad(gpa, b, .{
        .gradient = .circle(b.w, b.h, &.{
            .{ .color = color, .offset = 0 },
            .{ .color = .transparent, .offset = 0.7 },
        }),
        .corner_radii = .all(b.w / 2),
        .opacity = opacity,
    });
}
