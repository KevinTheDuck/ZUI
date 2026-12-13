//! Runs an app in an SDL window until it is closed: events are handled as they come, then one
//! frame is drawn if anything changed, and the loop sleeps while nothing does.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const render = @import("render");
const trace = @import("trace");
const input = @import("input");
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
    /// Hotkey that toggles the layout inspector (`null` disables the shortcut).
    inspector_hotkey: ?input.Keystroke = .{ .code = core.event.KeyCode.function(12) },
    /// Minimum logical window size, or `null` for unconstrained.
    min_size: ?[2]u32 = null,
    /// Maximum logical window size, or `null` for unconstrained.
    max_size: ?[2]u32 = null,
    /// Called on window close requests; return `false` to prevent closing (e.g. unsaved changes).
    on_close_requested: ?*const fn (*App) bool = null,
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

/// Wakes a sleeping `run()` event loop from any background thread.
pub fn wake() void {
    platform.Platform.wake();
}

fn allowClose(app: *App, opts: Options) bool {
    return if (opts.on_close_requested) |f| f(app) else true;
}

pub fn run(app: *App, root: anytype, opts: Options) !void {
    var p = try platform.Platform.init();
    defer p.deinit();
    const pw = try platform.Window.open(.{ .title = opts.title, .width = opts.size[0], .height = opts.size[1], .decorated = opts.decorated });
    defer pw.close();
    if (opts.min_size) |s| pw.setMinSize(s[0], s[1]);
    if (opts.max_size) |s| pw.setMaxSize(s[0], s[1]);
    var renderer = try render.Renderer.init(app.gpa, pw);
    defer renderer.deinit();
    var window: Window = .init(app, root, logicalSize(pw), pw.scale());
    defer window.deinit();
    window.inspector_hotkey = opts.inspector_hotkey;
    window.setVisible(!pw.isMinimized() and !pw.isOccluded());
    window.scene.reduced_effects = renderer.isSoftware();
    window.clock = platform.Platform.ticksNs;
    var hits: Hits = .{ .window = &window, .pw = pw, .opts = &opts };
    const hit_test: platform.Window.HitTest = .{ .ctx = &hits, .f = Hits.region };
    pw.setHitTest(&hit_test);
    defer pw.setHitTest(null);
    window.setMaximized(pw.isMaximized());

    var failures: Failures = .{};
    while (true) {
        const deadline = earliest(window.input.deadline(), app.nextTimer());
        var next = if (failures.backingOff()) p.waitEventTimeout(Failures.retry_ms) else if (window.needsFrame()) p.pollEvent() else if (deadline) |d|
            p.waitEventTimeout(@intCast(std.math.clamp(d - p.now(), 0, 1000)))
        else
            p.waitEvent();
        while (next) |e| : (next = p.pollEvent()) {
            switch (e) {
                .quit => return,
                .close_requested => if (allowClose(app, opts)) return else continue,
                .resized, .scale_changed => {
                    window.resize(logicalSize(pw), pw.scale());
                    if (pw.isMaximized() != window.maximized.peek()) window.setMaximized(pw.isMaximized());
                    if (e == .scale_changed) {
                        if (opts.min_size) |s| pw.setMinSize(s[0], s[1]);
                        if (opts.max_size) |s| pw.setMaxSize(s[0], s[1]);
                    }
                },
                else => {},
            }
            const fx = window.handle(e, p.now()) catch |err| {
                try failures.note("an event", err);
                continue;
            };
            p.setCursor(fx.cursor);
            if (fx.window) |action| switch (action) {
                .minimize => pw.minimize(),
                .toggle_maximize => pw.toggleMaximize(),
                .close => if (allowClose(app, opts)) return,
            };
        }
        window.tick(p.now()) catch |err| try failures.note("a timer", err);
        if (window.needsFrame()) {
            if (window.wantsFreeze()) try renderer.freeze(&window.scene, pw.sizePx(), opts.background);
            const fx = window.draw(renderer.atlas()) catch |err| {
                try failures.note("a frame", err);
                continue;
            };
            failures.n = 0;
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

/// Frames, events and timers that fail are dropped and logged, and the window is drawn again
/// a moment later: memory or a font may be back by then. The app ends only when frames keep
/// failing.
const Failures = struct {
    /// Failures since the last frame that drew.
    n: u32 = 0,
    retrying: bool = false,

    /// Failures in a row past which the app gives up: by then it is not passing.
    const limit = 50;
    /// The wait before the next try, so a failure does not spin the processor.
    const retry_ms = 100;

    fn note(self: *Failures, what: []const u8, err: anyerror) anyerror!void {
        self.n += 1;
        self.retrying = true;
        std.log.err("{s} failed ({s}); trying again", .{ what, @errorName(err) });
        if (self.n >= limit) return err;
    }

    /// Whether to wait before the next try, once.
    fn backingOff(self: *Failures) bool {
        defer self.retrying = false;
        return self.retrying;
    }
};

fn earliest(a: ?i64, b: ?i64) ?i64 {
    if (a) |x| return if (b) |y| @min(x, y) else x;
    return b;
}

fn logicalSize(pw: platform.Window) [2]f32 {
    const px = pw.sizePx();
    const s = pw.scale();
    return .{ @as(f32, @floatFromInt(px[0])) / s, @as(f32, @floatFromInt(px[1])) / s };
}

test "allowClose honors on_close_requested callback with app state" {
    const State = struct { allow: bool = false };
    const app = try App.create(std.testing.allocator, .{});
    defer app.destroy();
    const st = try app.global(State);

    const cb = struct {
        fn f(a: *App) bool {
            return (a.global(State) catch return true).allow;
        }
    }.f;

    try std.testing.expect(allowClose(app, .{}));
    try std.testing.expect(!allowClose(app, .{ .on_close_requested = cb }));
    st.allow = true;
    try std.testing.expect(allowClose(app, .{ .on_close_requested = cb }));
}
