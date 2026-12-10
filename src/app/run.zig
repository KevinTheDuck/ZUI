//! Runs an app in an SDL window until it is closed: events are handled as they come, then one
//! frame is drawn if anything changed, and the loop sleeps while nothing does.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const render = @import("render");
const App = @import("App.zig");
const Window = @import("Window.zig");

pub const Options = struct {
    title: [:0]const u8 = "zui",
    /// Logical pixels.
    size: [2]u32 = .{ 960, 640 },
    /// Shown where the root view paints nothing.
    background: core.Color = .black,
};

pub fn run(app: *App, root: anytype, opts: Options) !void {
    var p = try platform.Platform.init();
    defer p.deinit();
    const pw = try platform.Window.open(.{ .title = opts.title, .width = opts.size[0], .height = opts.size[1] });
    defer pw.close();
    var renderer = try render.Renderer.init(app.gpa, pw);
    defer renderer.deinit();
    var window: Window = .init(app, root, logicalSize(pw), pw.scale());
    defer window.deinit();

    while (true) {
        var next = if (window.needsFrame()) p.pollEvent() else if (window.input.deadline()) |d|
            p.waitEventTimeout(@intCast(std.math.clamp(d - p.now(), 0, 1000)))
        else
            p.waitEvent();
        while (next) |e| : (next = p.pollEvent()) {
            switch (e) {
                .quit, .close_requested => return,
                .resized, .scale_changed => window.resize(logicalSize(pw), pw.scale()),
                .exposed => window.dirty = true,
                else => {},
            }
            p.setCursor((try window.handle(e, p.now())).cursor);
        }
        try window.tick(p.now());
        if (window.needsFrame()) {
            const fx = try window.draw(renderer.atlas());
            try renderer.draw(&window.scene, opts.background);
            p.setCursor(fx.cursor);
        }
    }
}

fn logicalSize(pw: platform.Window) [2]f32 {
    const px = pw.sizePx();
    const s = pw.scale();
    return .{ @as(f32, @floatFromInt(px[0])) / s, @as(f32, @floatFromInt(px[1])) / s };
}
