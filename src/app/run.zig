//! Runs an app in an SDL window until it is closed: events are handled as they come, then one
//! frame is drawn if anything changed, and the loop sleeps while nothing does.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const render = @import("render");
const trace = @import("trace");
const App = @import("App.zig");
const Window = @import("Window.zig");

pub const Options = struct {
    title: [:0]const u8 = "zui",
    /// Logical pixels.
    size: [2]u32 = .{ 960, 640 },
    /// Shown where the root view paints nothing.
    background: core.Color = .black,
    /// False draws no system title bar or borders: the app's own title bar moves the window
    /// through its `drag` regions, and the edges resize it.
    decorated: bool = true,
    /// How far in from the edges an undecorated window resizes, in logical pixels.
    resize_border: f32 = 6,
};

/// Answers the system's hit tests from the last painted frame: the resize edges of an
/// undecorated window, then the elements' window regions.
const Hits = struct {
    window: *Window,
    pw: platform.Window,
    opts: *const Options,

    fn region(ctx: *anyopaque, x: f32, y: f32) platform.Window.HitRegion {
        const h: *Hits = @ptrCast(@alignCast(ctx));
        if (!h.opts.decorated and !h.pw.isMaximized() and !h.pw.isFullscreen()) {
            const b = h.opts.resize_border;
            const size = h.window.size;
            const left = x < b;
            const right = x >= size[0] - b;
            const top = y < b;
            const bottom = y >= size[1] - b;
            if (top and left) return .resize_top_left;
            if (top and right) return .resize_top_right;
            if (bottom and left) return .resize_bottom_left;
            if (bottom and right) return .resize_bottom_right;
            if (top) return .resize_top;
            if (bottom) return .resize_bottom;
            if (left) return .resize_left;
            if (right) return .resize_right;
        }
        return if (h.window.frame.windowRegion(x, y) == .drag) .drag else .normal;
    }
};

pub fn run(app: *App, root: anytype, opts: Options) !void {
    var p = try platform.Platform.init();
    defer p.deinit();
    const pw = try platform.Window.open(.{ .title = opts.title, .width = opts.size[0], .height = opts.size[1], .decorated = opts.decorated });
    defer pw.close();
    var renderer = try render.Renderer.init(app.gpa, pw);
    defer renderer.deinit();
    var window: Window = .init(app, root, logicalSize(pw), pw.scale());
    defer window.deinit();
    window.clock = platform.Platform.ticksNs;
    var hits: Hits = .{ .window = &window, .pw = pw, .opts = &opts };
    const hit_test: platform.Window.HitTest = .{ .ctx = &hits, .f = Hits.region };
    pw.setHitTest(&hit_test);
    defer pw.setHitTest(null);
    app.maximized.set(app, pw.isMaximized());

    while (true) {
        var next = if (window.needsFrame()) p.pollEvent() else if (window.input.deadline()) |d|
            p.waitEventTimeout(@intCast(std.math.clamp(d - p.now(), 0, 1000)))
        else
            p.waitEvent();
        while (next) |e| : (next = p.pollEvent()) {
            switch (e) {
                .quit, .close_requested => return,
                .resized, .scale_changed => {
                    window.resize(logicalSize(pw), pw.scale());
                    if (pw.isMaximized() != app.maximized.peek()) app.maximized.set(app, pw.isMaximized());
                },
                .exposed => window.dirty = true,
                else => {},
            }
            const fx = try window.handle(e, p.now());
            p.setCursor(fx.cursor);
            if (fx.window) |action| switch (action) {
                .minimize => pw.minimize(),
                .toggle_maximize => pw.toggleMaximize(),
                .close => return,
            };
        }
        try window.tick(p.now());
        if (window.needsFrame()) {
            const fx = try window.draw(renderer.atlas());
            const start = platform.Platform.ticksNs();
            {
                const z = trace.zone(@src(), "render");
                defer z.end();
                try renderer.draw(&window.scene, opts.background);
            }
            window.stats.render_ns = platform.Platform.ticksNs() - start;
            trace.frame();
            p.setCursor(fx.cursor);
        }
    }
}

fn logicalSize(pw: platform.Window) [2]f32 {
    const px = pw.sizePx();
    const s = pw.scale();
    return .{ @as(f32, @floatFromInt(px[0])) / s, @as(f32, @floatFromInt(px[1])) / s };
}
