//! Group opacity, backdrop blur and vector paths, matching `reference.html` for `parity.sh`.
//! Without arguments it opens a window. Headless: `--out effects.png --scale 2`, plus `--reduced`
//! for the software-GPU mode, or `--reveal out.png` for a theme reveal over a frozen frame.

const std = @import("std");
const zui = @import("zui");

const Color = zui.Color;
const Scene = zui.scene.Scene;
const Path = zui.scene.Path;
const Atlas = zui.scene.Atlas;
const Transform = zui.scene.Transform;
const Event = zui.platform.Event;

const size = [2]u32{ 640, 300 };

const Theme = struct {
    bg: Color,
    panel: Color,
    fg: Color,
};

const dark: Theme = .{ .bg = .hex("#0d0d0d"), .panel = .hex("#0d0d0d"), .fg = .hex("#f2f2f2") };
const light: Theme = .{ .bg = .hex("#f4f4f2"), .panel = .hex("#ffffff"), .fg = .hex("#1a1a1a") };

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var out: ?[]const u8 = null;
    var reveal: ?[]const u8 = null;
    var scale: f32 = 1;
    var reduced = false;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--out") and i + 1 < args.len) {
            i += 1;
            out = args[i];
        } else if (std.mem.eql(u8, args[i], "--reveal") and i + 1 < args.len) {
            i += 1;
            reveal = args[i];
        } else if (std.mem.eql(u8, args[i], "--scale") and i + 1 < args.len) {
            i += 1;
            scale = try std.fmt.parseFloat(f32, args[i]);
        } else if (std.mem.eql(u8, args[i], "--reduced")) {
            reduced = true;
        }
    }

    var platform = try zui.platform.Platform.init();
    defer platform.deinit();
    var paths: Paths = try .init(gpa);
    defer paths.deinit(gpa);
    var scene: Scene = .{};
    defer scene.deinit(gpa);

    if (out != null or reveal != null) {
        var renderer = try zui.render.Renderer.initHeadless(gpa);
        defer renderer.deinit();
        const px = [2]u32{ @intFromFloat(@as(f32, @floatFromInt(size[0])) * scale), @intFromFloat(@as(f32, @floatFromInt(size[1])) * scale) };
        scene.scale = scale;
        scene.reduced_effects = reduced or renderer.isSoftware();
        try build(&scene, gpa, renderer.atlas(), &paths, dark);
        try scene.finish(gpa);
        var pixels = try renderer.snapshot(gpa, &scene, px, dark.bg);
        if (reveal) |path| {
            gpa.free(pixels);
            try renderer.freezeFrame();
            scene.clear();
            const full: zui.scene.Bounds = .{ .x = 0, .y = 0, .w = @floatFromInt(size[0]), .h = @floatFromInt(size[1]) };
            try scene.addFrozenFrame(gpa, full);
            try scene.pushClip(gpa, .{ .x = 170, .y = 0, .w = 300, .h = 300 }, .all(150));
            try scene.addQuad(gpa, full, .{ .background = light.bg });
            try build(&scene, gpa, renderer.atlas(), &paths, light);
            scene.popClip();
            try scene.finish(gpa);
            pixels = try renderer.snapshot(gpa, &scene, px, dark.bg);
            out = path;
        }
        defer gpa.free(pixels);
        try writePng(init.io, out.?, px, pixels);
        return;
    }

    const window = try zui.platform.Window.open(.{ .title = "zui effects", .width = size[0], .height = size[1] });
    defer window.close();
    var renderer = try zui.render.Renderer.init(gpa, window);
    defer renderer.deinit();
    std.debug.print("{s} on {s}{s}\n", .{ renderer.deviceName(), renderer.driverName(), if (renderer.isSoftware()) " (reduced effects)" else "" });
    var dirty = true;
    while (true) {
        const event = if (dirty) platform.pollEvent() else platform.waitEvent();
        if (event) |e| switch (e) {
            .quit, .close_requested => return,
            .resized, .scale_changed, .exposed => dirty = true,
            else => {},
        };
        if (dirty and platform.pollEvent() == null) {
            scene.scale = window.scale();
            scene.reduced_effects = renderer.isSoftware();
            scene.clear();
            try build(&scene, gpa, renderer.atlas(), &paths, dark);
            try scene.finish(gpa);
            try renderer.draw(&scene, dark.bg);
            dirty = false;
        }
    }
}

fn writePng(io: std.Io, path: []const u8, px: [2]u32, pixels: []const u8) !void {
    const file = try std.Io.Dir.cwd().createFile(io, path, .{});
    defer file.close(io);
    var buf: [64 * 1024]u8 = undefined;
    var w = file.writer(io, &buf);
    try zui.core.png.writeRgba(&w.interface, px[0], px[1], pixels);
    try w.interface.flush();
}

const Paths = struct {
    arrow: Path = .{},
    star: Path = .{},
    ring: Path = .{},
    peak: Path = .{},
    wave: Path = .{},

    fn init(gpa: std.mem.Allocator) !Paths {
        var self: Paths = .{};
        errdefer self.deinit(gpa);
        try self.arrow.moveTo(gpa, 10, 40);
        try self.arrow.lineTo(gpa, 70, 40);
        try self.arrow.moveTo(gpa, 40, 10);
        try self.arrow.lineTo(gpa, 70, 40);
        try self.arrow.lineTo(gpa, 40, 70);
        try self.star.moveTo(gpa, 150, 5);
        for ([_][2]f32{ .{ 171, 70 }, .{ 105, 30 }, .{ 195, 30 }, .{ 129, 70 } }) |q| try self.star.lineTo(gpa, q[0], q[1]);
        try self.star.close(gpa);
        try self.ring.circle(gpa, 50, 150, 35);
        try self.peak.moveTo(gpa, 110, 200);
        try self.peak.lineTo(gpa, 145, 120);
        try self.peak.lineTo(gpa, 180, 200);
        try self.wave.moveTo(gpa, 20, 245);
        try self.wave.cubicTo(gpa, 60, 195, 100, 295, 140, 245);
        return self;
    }

    fn deinit(self: *Paths, gpa: std.mem.Allocator) void {
        inline for (@typeInfo(Paths).@"struct".field_names) |name| @field(self, name).deinit(gpa);
    }
};

fn build(scene: *Scene, gpa: std.mem.Allocator, atlas: Atlas, paths: *const Paths, theme: Theme) !void {
    const bg_light = theme.bg.r > 0.5;

    // Group opacity: the overlap shows only the top box, at half strength.
    try scene.pushLayer(gpa, .{ .x = 20, .y = 20, .w = 140, .h = 140 }, 0.5);
    try scene.addQuad(gpa, .{ .x = 20, .y = 20, .w = 90, .h = 90 }, .{ .background = .hex("#ff6b78"), .corner_radii = .all(14) });
    try scene.addQuad(gpa, .{ .x = 65, .y = 65, .w = 90, .h = 90 }, .{ .background = .hex("#6db5ff"), .corner_radii = .all(45) });
    try scene.popLayer(gpa);

    // Backdrop blur, as the course cover badge.
    try scene.addQuad(gpa, .{ .x = 190, .y = 20, .w = 60, .h = 140 }, .{ .background = .hex("#ff5de7") });
    try scene.addQuad(gpa, .{ .x = 250, .y = 20, .w = 50, .h = 140 }, .{ .background = .hex("#fefa3d") });
    try scene.addQuad(gpa, .{ .x = 300, .y = 50, .w = 90, .h = 80 }, .{ .background = .hex("#5be38a"), .corner_radii = .all(40) });
    const badge: zui.scene.Bounds = .{ .x = 230, .y = 60, .w = 120, .h = 56 };
    try scene.addBackdropBlur(gpa, badge, .all(10), 6);
    try scene.addQuad(gpa, badge, .{
        .background = if (bg_light) Color.white.withAlpha(0.45) else Color.hex("#0d0d0d").withAlpha(0.45),
        .border_color = Color.white.withAlpha(0.13),
        .border_widths = .all(1),
        .corner_radii = .all(10),
    });

    try scene.pushTransform(gpa, Transform.translate(410, 20));
    try scene.strokePath(gpa, atlas, &paths.arrow, .{ .color = theme.fg, .style = .{ .width = 8, .cap = .round, .join = .round } });
    try scene.fillPath(gpa, atlas, &paths.star, .{ .color = .hex("#fefa3d"), .rule = .evenodd });
    try scene.strokePath(gpa, atlas, &paths.ring, .{ .color = .hex("#6db5ff"), .style = .{ .width = 4, .dash = &.{ 10, 6 } } });
    try scene.strokePath(gpa, atlas, &paths.peak, .{ .color = .hex("#ff6b78"), .style = .{ .width = 12 } });
    try scene.strokePath(gpa, atlas, &paths.wave, .{ .color = .hex("#5be38a"), .style = .{ .width = 3, .dash = &.{ 1, 6 }, .cap = .round } });
    scene.popTransform();
}
