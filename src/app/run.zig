//! Runs an app in SDL windows until the last is closed: events are handled as they come, then
//! each window draws one frame if anything it shows changed, and the loop sleeps while
//! nothing does.

const std = @import("std");
const core = @import("core");
const platform = @import("platform");
const render = @import("render");
const scene = @import("scene");
const trace = @import("trace");
const input = @import("input");
const a11y = @import("a11y");
const App = @import("App.zig");
const Window = @import("Window.zig");
const PopupWindows = @import("popup_windows.zig").PopupWindows;
const Presented = @import("Presented.zig");
const placing = @import("placing.zig");
const image = @import("image");
const outside_mod = @import("outside.zig");

pub const Options = struct {
    title: [:0]const u8 = "zui",
    /// In logical pixels.
    size: [2]u32 = .{ 960, 640 },
    /// The window background. The background color of the current look when null.
    background: ?core.Color = null,
    /// Whether the system draws the title bar and borders. When false, use `window_region` elements
    /// to move and control the window.
    decorated: bool = true,
    /// The width of the resize area at the edges of an undecorated window, in logical pixels.
    resize_border: f32 = 6,
    /// The key that toggles the inspector. Null disables it.
    inspector_hotkey: ?input.Keystroke = .{ .code = core.event.KeyCode.function(12) },
    /// The minimum size in logical pixels, or null for no limit.
    min_size: ?[2]u32 = null,
    /// The maximum size in logical pixels, or null for no limit.
    max_size: ?[2]u32 = null,
    /// Called when the user requests to close the window. Return false to keep it open.
    on_close_requested: ?*const fn (*App, *const Window) bool = null,
    /// Hides the window instead of closing it while the app has a tray icon. Use `cx.raiseWindow()`
    /// to display it again.
    hide_on_close: bool = false,
    /// Called after the window is closed and before its root view is released.
    on_closed: ?*const fn (*App, core.Id) void = null,
    /// Whether to release the root view when the window is closed. By default, true for windows
    /// opened with `App.openWindow` and false for the window opened by `run`.
    release_on_close: ?bool = null,
    /// The initial position. A position restored by `remember` takes precedence.
    position: platform.Window.Position = .auto,
    state: platform.Window.State = .normal,
    always_on_top: bool = false,
    /// The encoded image to use as the window icon, such as `@embedFile("icon.png")`.
    icon: ?[]const u8 = null,
    /// The name under which the size and position of the window are saved and restored: `.remember
    /// = "main"`. Requires `App.Options.id`.
    remember: ?[]const u8 = null,
    /// The GPU to use on systems with more than one. By default, the GPU used by the desktop.
    /// Applies to the first window; other windows use the same GPU.
    gpu: render.Device.Gpu = .auto,
    /// Whether to initialize `app.locale` from the system settings.
    system_locale: bool = true,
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

/// Wakes the event loop. Can be called from any thread.
pub fn wake() void {
    platform.Platform.wake();
}

pub fn allowClose(app: *App, window: *const Window, opts: Options) bool {
    return if (opts.on_close_requested) |f| f(app, window) else true;
}

pub fn finishClose(app: *App, root: core.Id, opts: Options, default_release: bool) void {
    if (opts.on_closed) |f| f(app, root);
    if (opts.release_on_close orelse default_release) app.releaseId(root);
}

/// Opens a window showing `root` and runs until the last window closes: events are handled as
/// they come, then each window draws a frame if anything it shows changed, and the loop
/// sleeps while nothing does. `App.openWindow` opens more. In a browser it does not return: the
/// page calls for each step.
pub fn run(app: *App, root: anytype, opts: Options) !void {
    const loop = try Loop.open(app, root.id, opts);
    if (platform.web) platform.Platform.hold(.{ .ctx = loop, .turn = Loop.turn, .take = Loop.takeOne });
    defer loop.close();
    while (try loop.step()) {}
}

const Loop = struct {
    app: *App,
    opts: Options,
    p: platform.Platform,
    gpu: Gpu,
    readers: a11y.Readers,
    hosts: std.ArrayList(*Host) = .empty,
    outside: outside_mod.Outside = .{},
    /// The window used last: menus and notifications act there.
    front: core.event.WindowId = 0,
    /// The last event did something in its window: see `Input.Effects`.
    taken: bool = false,
    ended: bool = false,
    /// What failed in `meanwhile`, for the next step to end the app with.
    failed: ?anyerror = null,
    /// The app's clipboard before the system's took its place.
    own_clipboard: @FieldType(App, "clipboard"),

    fn open(app: *App, root: core.Id, opts: Options) !*Loop {
        if (app.id) |id| platform.Platform.setApp(opts.title, id);
        const self = try app.gpa.create(Loop);
        errdefer app.gpa.destroy(self);
        self.* = .{
            .app = app,
            .opts = opts,
            .p = try .init(),
            .gpu = .{ .gpa = app.gpa, .which = opts.gpu },
            .readers = undefined,
            .own_clipboard = app.clipboard,
        };
        errdefer self.p.deinit();
        errdefer self.gpu.stop(&.{});
        try self.gpu.start(&.{});
        self.readers = try .open(app.gpa, opts.title, .{ .ctx = &self.hosts, .show = showReaders });
        errdefer self.readers.deinit();
        self.hook();
        errdefer self.unhook();
        try self.hosts.ensureUnusedCapacity(app.gpa, 1);
        errdefer self.hosts.deinit(app.gpa);
        self.hosts.appendAssumeCapacity(try Host.open(app, &self.p, self.gpu.device.?, &self.readers, root, opts, opts.title, false));
        errdefer self.hosts.items[0].close();
        if (!platform.web) try self.p.setMeanwhile(.{ .ctx = self, .f = meanwhile });
        return self;
    }

    fn close(self: *Loop) void {
        const app = self.app;
        // No dialog opens over a window on its way out.
        app.dialogs = null;
        while (self.hosts.pop()) |h| h.close();
        self.hosts.deinit(app.gpa);
        self.unhook();
        self.readers.deinit();
        self.outside.deinit(app.gpa);
        self.gpu.stop(&.{});
        self.p.deinit();
        app.gpa.destroy(self);
    }

    /// Gives the app what the system does for it.
    fn hook(self: *Loop) void {
        const app = self.app;
        app.clipboard = platformClipboard(&self.p);
        app.images.wake.store(wake, .release);
        app.tasks.setWake(wake);
        app.dialogs = .{ .ctx = &self.hosts, .show = showDialog };
        app.open_url = platform.Platform.openUrl;
        app.wall_clock = platform.Platform.dateTime;
        app.setSystemTheme(platform.Platform.systemTheme());
        app.setSystemReducedMotion(platform.Platform.reducedMotion());
        if (self.opts.system_locale) platform.Platform.readLocale(&app.locale);
    }

    fn unhook(self: *Loop) void {
        const app = self.app;
        app.dialogs = null;
        app.wall_clock = null;
        app.open_url = null;
        app.tasks.setWake(null);
        app.images.wake.store(null, .release);
        app.clipboard = self.own_clipboard;
    }

    /// A step a web page asked for; false once the app ended.
    fn turn(ctx: *anyopaque) bool {
        const self: *Loop = @ptrCast(@alignCast(ctx));
        const on = self.step() catch |err| on: {
            std.log.err("the app stopped ({s})", .{@errorName(err)});
            break :on false;
        };
        if (!on) self.close();
        if (on and platform.web) for (self.hosts.items) |h| h.pw.setTextInputField(editedIn(&h.window));
        return on;
    }

    /// Handles an event of the web page, whose next step draws what it changed; whether it did
    /// something, so that it is not for the page.
    fn takeOne(ctx: *anyopaque, e: core.event.Event) bool {
        const self: *Loop = @ptrCast(@alignCast(ctx));
        self.taken = false;
        const on = self.answered(e) catch |err| on: {
            std.log.err("the app stopped ({s})", .{@errorName(err)});
            break :on false;
        };
        if (!on) self.ended = true;
        return self.taken;
    }

    fn answered(self: *Loop, e: core.event.Event) !bool {
        // A reader may have moved the focus to what a key is for.
        try self.answer();
        return self.hosts.items.len > 0 and try self.take(e);
    }

    /// Does what screen readers asked for.
    fn answer(self: *Loop) !void {
        const hosts = &self.hosts;
        while (self.readers.take()) |r| {
            defer self.readers.done(r);
            const at = for (hosts.items, 0..) |h, n| {
                if (h.pw.id() == r.window) break n;
            } else continue;
            const h = hosts.items[at];
            _ = h.window.act(r.node, r.what, self.p.now()) catch |err| try h.failures.note("a screen reader's action", err);
            if (!h.applyPending()) hosts.orderedRemove(at).close();
        }
    }

    /// Waits for what happens next, handles it and draws what it changed; false once the last
    /// window closed.
    fn step(self: *Loop) !bool {
        const app = self.app;
        const p = &self.p;
        const hosts = &self.hosts;
        if (self.ended) return false;
        while (app.opening.items.len > 0) {
            const o = app.opening.orderedRemove(0);
            defer app.gpa.free(o.title);
            if (app.views.get(o.root) == null) continue;
            if (platform.web and hosts.items.len > 0) {
                hosts.items[0].window.openInner(o) catch |err| {
                    finishClose(app, o.root, o.opts, true);
                    return err;
                };
                continue;
            }
            try hosts.ensureUnusedCapacity(app.gpa, 1);
            const h = Host.open(app, p, self.gpu.device.?, &self.readers, o.root, o.opts, o.title, true) catch |err| {
                // The windows there are go on without it.
                std.log.err("a window could not open ({s})", .{@errorName(err)});
                finishClose(app, o.root, o.opts, true);
                continue;
            };
            hosts.appendAssumeCapacity(h);
        }

        if (app.quitting) {
            app.quitting = false;
            if (allowQuit(app, hosts.items)) return false;
        }
        if (app.only) |only| if (only.pending()) {
            const h = shows(app, hosts.items, only.view);
            h.bringUp();
            try only.land(&h.window);
        };

        try self.outside.sync(app, p);
        for (hosts.items) |h| if (h.failures.wantsGpu()) {
            try self.gpu.restart(hosts.items);
            break;
        };
        self.readers.serve();
        try self.answer();
        if (hosts.items.len == 0) return false;
        _ = app.landImages(false);
        app.advanceClock(p.now());
        _ = app.landTasks(false);
        var deadline = app.nextTimer();
        var pace_ms: ?i32 = null;
        var backing_off = false;
        for (hosts.items) |h| {
            deadline = earliest(deadline, h.window.deadline());
            if (h.failures.backingOff()) backing_off = true;
            if (h.window.needsFrame() and h.turn.ready()) {
                const ms = h.pacer.waitMs(platform.Platform.ticksNs(), h.pw.refreshHz());
                pace_ms = if (pace_ms) |m| @min(m, ms) else ms;
            }
        }
        var next = if (backing_off) p.waitEventTimeout(Failures.retry_ms) else if (pace_ms) |ms| (if (ms > 0) p.waitEventTimeout(ms) else p.pollEvent()) else if (deadline) |d|
            p.waitEventTimeout(@intCast(std.math.clamp(d - p.now(), 0, 1000)))
        else
            p.waitEvent();
        if (self.failed) |err| return err;
        while (next) |e| : (next = p.pollEvent()) if (!try self.take(e)) return false;
        var hi: usize = 0;
        while (hi < hosts.items.len) {
            if (hosts.items[hi].closing or !try hosts.items[hi].frame(p)) {
                hosts.orderedRemove(hi).close();
            } else {
                hi += 1;
            }
        }
        if (self.readers.on()) for (hosts.items) |h| try h.read();
        app.workHere();
        return hosts.items.len > 0;
    }

    /// Draws while the system keeps the wait for events. What closes or opens a window is left for
    /// after it.
    fn meanwhile(ctx: *anyopaque) void {
        const self: *Loop = @ptrCast(@alignCast(ctx));
        if (self.failed != null) return;
        self.drawMeanwhile() catch |err| {
            self.failed = err;
        };
    }

    fn drawMeanwhile(self: *Loop) !void {
        const app = self.app;
        _ = app.landImages(false);
        app.advanceClock(self.p.now());
        _ = app.landTasks(false);
        for (self.hosts.items) |h| {
            if (h.closing or h.renderer == null or h.failures.wants_gpu) continue;
            h.window.resize(logicalSize(h.pw), h.pw.scale());
            if (!try h.frame(&self.p)) h.closing = true;
        }
    }

    /// Handles an event; false when it ends the app.
    fn take(self: *Loop, e: core.event.Event) !bool {
        const app = self.app;
        const p = &self.p;
        const hosts = &self.hosts;
        switch (e) {
            .quit => return !allowQuit(app, hosts.items),
            .system_theme => |to| app.setSystemTheme(to),
            .reduced_motion => |on| app.setSystemReducedMotion(on),
            .menu_picked, .notification_clicked => {
                const at = for (hosts.items, 0..) |h, n| {
                    if (h.pw.id() == self.front) break n;
                } else 0;
                const h = hosts.items[at];
                if (e == .notification_clicked) h.bringUp();
                const action = (if (e == .menu_picked) app.menus.picked(e.menu_picked) else app.menus.clicked(e.notification_clicked)) orelse return true;
                _ = h.window.dispatch(action, p.now()) catch |err| try h.failures.note("an action", err);
                if (!h.applyPending()) hosts.orderedRemove(at).close();
            },
            else => {
                const id = e.window() orelse {
                    var hi: usize = 0;
                    while (hi < hosts.items.len) {
                        if (!try hosts.items[hi].handle(p, e)) {
                            hosts.orderedRemove(hi).close();
                        } else {
                            hi += 1;
                        }
                    }
                    return true;
                };
                const at = for (hosts.items, 0..) |h, n| {
                    if (h.pw.id() == id or h.popups.find(id) != null) break n;
                } else return true;
                const host = hosts.items[at];
                if (e == .mouse_down or e == .key_down) self.front = host.pw.id();
                const mine = if (host.popups.find(id)) |s| host.fromPopup(s, e) orelse return true else e;
                const stays = try host.handle(p, mine);
                self.taken = host.taken;
                if (!stays) hosts.orderedRemove(at).close();
            },
        }
        return true;
    }
};

/// As closing each would: a window that refuses keeps them all.
fn allowQuit(app: *App, hosts: []const *Host) bool {
    for (hosts) |h| {
        if (!allowClose(app, &h.window, h.opts)) return false;
        if (h.window.innerWindows()) |w| if (!w.allowQuit()) return false;
    }
    return true;
}

/// The host whose window shows view `id`, or the first.
fn shows(app: *App, hosts: []const *Host, id: core.Id) *Host {
    const owner = if (app.views.get(id)) |n| n.*.owner_window else 0;
    for (hosts) |h| if (h.window.id == owner) return h;
    return hosts[0];
}

/// The text the user edits, for a page's keyboards, which correct words; null where it is not an
/// input's.
fn editedIn(w: *const Window) ?platform.Window.TextInputField {
    const el = w.input.typedIn(&w.frame) orelse return null;
    const in = el.data.input;
    const at = in.field.selection();
    return .{
        .id = el.gid,
        .text = in.field.text(),
        .selection = at,
        .multiline = in.multiline,
        .secret = in.field.secret,
        .keyboard = @backingInt(in.keyboard),
        .away = w.input.keyboard_away != .none and w.input.keyboard_away == w.input.focused,
    };
}

/// Shows a system file dialog over the host of `window`.
fn showDialog(ctx: *anyopaque, gpa: std.mem.Allocator, window: ?*Window, d: platform.Platform.FileDialog, done: platform.Platform.FileDialogDone, done_ctx: *anyopaque) error{OutOfMemory}!void {
    const hosts: *std.ArrayList(*Host) = @ptrCast(@alignCast(ctx));
    var parent: ?*const platform.Window = null;
    if (window) |w| for (hosts.items) |h| if (&h.window == w) {
        parent = &h.pw;
    };
    try platform.Platform.showFileDialog(gpa, parent, d, done, done_ctx);
}

/// Shows screen readers a window that is not in the middle of an event or a frame.
fn showReaders(ctx: *anyopaque, id: u32) void {
    const hosts: *std.ArrayList(*Host) = @ptrCast(@alignCast(ctx));
    for (hosts.items) |h| if (h.pw.id() == id and h.app.busy == 0) return h.read() catch {};
}

fn platformClipboard(p: *platform.Platform) App.Clipboard {
    const Wrap = struct {
        fn get(ctx: *anyopaque, gpa: std.mem.Allocator) error{ Clipboard, OutOfMemory }![]u8 {
            const plat: *platform.Platform = @ptrCast(@alignCast(ctx));
            return plat.clipboardText(gpa) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return error.Clipboard,
            };
        }
        fn set(ctx: *anyopaque, gpa: std.mem.Allocator, text_val: []const u8) error{ Clipboard, OutOfMemory }!void {
            const plat: *platform.Platform = @ptrCast(@alignCast(ctx));
            return plat.setClipboardText(gpa, text_val) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return error.Clipboard,
            };
        }
        fn ask(_: *anyopaque) void {
            platform.Platform.askClipboard();
        }
        fn getPrimary(ctx: *anyopaque, gpa: std.mem.Allocator) error{ Clipboard, OutOfMemory }![]u8 {
            const plat: *platform.Platform = @ptrCast(@alignCast(ctx));
            return plat.primarySelection(gpa) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return error.Clipboard,
            };
        }
        fn setPrimary(ctx: *anyopaque, gpa: std.mem.Allocator, text_val: []const u8) error{ Clipboard, OutOfMemory }!void {
            const plat: *platform.Platform = @ptrCast(@alignCast(ctx));
            return plat.setPrimarySelection(gpa, text_val) catch |err| switch (err) {
                error.OutOfMemory => return error.OutOfMemory,
                else => return error.Clipboard,
            };
        }
    };
    // Only X11 and Wayland have a primary selection.
    const primary = @import("builtin").os.tag == .linux;
    return .{
        .ctx = p,
        .get = Wrap.get,
        .set = Wrap.set,
        .ask = if (platform.web) Wrap.ask else null,
        .get_primary = if (primary) Wrap.getPrimary else null,
        .set_primary = if (primary) Wrap.setPrimary else null,
    };
}

/// The GPU all windows draw with. It can be lost while the app runs: its driver is updated or
/// stops responding, or the computer sleeps. Nothing made on it works then, so it is started
/// again and every window gets a new renderer.
const Gpu = struct {
    gpa: std.mem.Allocator,
    which: render.Device.Gpu,
    device: ?*render.Device = null,
    restarts: u32 = 0,

    /// Tries in a row, `wait_ms` apart: a driver being updated is away for some seconds.
    const tries = 20;
    const wait_ms = 500;

    fn restart(self: *Gpu, hosts: []const *Host) !void {
        std.log.warn("the GPU does not draw; starting it again", .{});
        self.restarts += 1;
        for (0..tries) |n| {
            if (n > 0) platform.Platform.sleepNs(wait_ms * std.time.ns_per_ms);
            // All of the old goes first: some systems give the lost device again while it is held.
            self.stop(hosts);
            if (self.start(hosts)) return else |err| std.log.err("the GPU did not start ({s})", .{@errorName(err)});
        }
        return error.GpuDevice;
    }

    fn start(self: *Gpu, hosts: []const *Host) !void {
        const device = try render.Device.create(self.gpa, .{ .gpu = self.which });
        device.restarts = self.restarts;
        self.device = device;
        for (hosts) |h| {
            h.renderer = try render.Renderer.initShared(device, h.pw);
            h.device = device;
            h.presented.forget();
            h.window.scene.reduced_effects = device.isSoftware();
            h.window.dirty = true;
            h.failures.wants_gpu = false;
        }
    }

    fn stop(self: *Gpu, hosts: []const *Host) void {
        for (hosts) |h| {
            h.turn.forget();
            h.popups.closeFrom(0);
            if (h.renderer) |*old| old.deinit();
            h.renderer = null;
        }
        if (self.device) |d| d.destroy();
        self.device = null;
    }
};

/// A window the loop runs: the system's window, its renderer on the shared device and the
/// app's window.
const Host = struct {
    app: *App,
    p: *platform.Platform,
    pw: platform.Window,
    device: *render.Device,
    readers: *a11y.Readers,
    /// Null only while the GPU is started again.
    renderer: ?render.Renderer,
    window: Window,
    popups: PopupWindows = .{},
    /// The last event did something here: see `Input.Effects`.
    taken: bool = false,
    /// It has the pointer kept in place.
    holds: bool = false,
    /// The pointer left the window or a popup of it, and has not come to another yet.
    left: bool = false,
    /// It closes at the end of this step.
    closing: bool = false,
    /// The scale its size in pixels was chosen at.
    sized_at: f32,
    opts: Options,
    hits: Hits,
    hit_test: platform.Window.HitTest,
    default_release: bool,
    turn: platform.FrameTurn,
    pacer: Pacer = .{},
    presented: Presented = .{},
    failures: Failures = .{},
    /// It drew since screen readers were last told of it.
    unread: bool = true,
    /// Its size and place when neither maximized nor full screen, to remember.
    place: placing.Place,
    back: placing.Back = .{},

    fn open(app: *App, p: *platform.Platform, device: *render.Device, readers: *a11y.Readers, root: core.Id, opts: Options, title: [:0]const u8, default_release: bool) !*Host {
        const h = try app.gpa.create(Host);
        errdefer app.gpa.destroy(h);
        var place: placing.Place = .{ .size = opts.size, .state = opts.state };
        var position = opts.position;
        if (opts.remember) |name| if (app.id) |id| {
            if (try placing.load(app.gpa, id, name)) |was| {
                place = was;
                if (was.at) |at| position = .{ .at = at };
            }
        } else std.log.warn("the window \"{s}\" is not remembered: the app has no id", .{name});
        const pw = try platform.Window.open(.{
            .title = title,
            .width = place.size[0],
            .height = place.size[1],
            .decorated = opts.decorated,
            .position = position,
            .state = place.state,
            .always_on_top = opts.always_on_top,
        });
        errdefer pw.close();
        if (opts.icon) |bytes| if (image.Image.decode(app.gpa, bytes)) |im| {
            defer im.destroy(app.gpa);
            try setIcon(app.gpa, pw, im);
        } else |err| std.log.warn("the window's icon cannot be shown ({s})", .{@errorName(err)});
        if (opts.min_size) |s| pw.setMinSize(s[0], s[1]);
        if (opts.max_size) |s| pw.setMaxSize(s[0], s[1]);
        h.* = .{
            .app = app,
            .p = p,
            .pw = pw,
            .device = device,
            .readers = readers,
            .renderer = try render.Renderer.initShared(device, pw),
            .window = .init(app, .{ .id = root }, logicalSize(pw), pw.scale()),
            .sized_at = pw.scale(),
            .opts = opts,
            .place = place,
            .turn = .init(pw),
            .default_release = default_release,
            .hits = undefined,
            .hit_test = undefined,
        };
        // The title is the caller's: the system has its copy.
        h.opts.title = "";
        const w = &h.window;
        w.inspector_hotkey = opts.inspector_hotkey;
        w.setVisible(!pw.isMinimized() and !pw.isOccluded());
        w.scene.reduced_effects = device.isSoftware();
        w.clock = platform.Platform.ticksNs;
        w.input.tab_leaves = platform.web;
        w.setMaximized(pw.isMaximized());
        w.setFullScreen(pw.isFullscreen());
        h.hits = .{ .window = w, .pw = pw, .opts = &h.opts };
        h.hit_test = .{ .ctx = &h.hits, .f = Hits.region };
        pw.setHitTest(&h.hit_test);
        try readers.opened(pw.id(), pw.native());
        return h;
    }

    fn close(h: *Host) void {
        const app = h.app;
        const root = h.window.root;
        const opts = h.opts;
        const default_release = h.default_release;
        // A page has the place of its canvas.
        if (!platform.web) if (opts.remember) |name| if (app.id) |id| {
            h.notePlace();
            const kept = placing.save(app.gpa, id, name, h.place) catch false;
            if (!kept) std.log.warn("the window's place was not kept", .{});
        };
        h.pw.setHitTest(null);
        h.p.endDragOut(h.pw.id());
        h.readers.closed(h.pw.id());
        h.popups.deinit(app.gpa);
        h.window.deinit();
        if (h.renderer) |*r| r.deinit();
        h.turn.deinit();
        h.pw.close();
        app.gpa.destroy(h);
        finishClose(app, root, opts, default_release);
    }

    /// Whether the window goes now that it was asked to close, rather than stay or hide.
    fn closes(h: *Host) bool {
        if (!allowClose(h.app, &h.window, h.opts)) return false;
        if (!h.opts.hide_on_close or !h.p.desktop.inTray()) return true;
        h.hide();
        return false;
    }

    fn hide(h: *Host) void {
        h.notePlace();
        h.pw.hide();
        h.turn.forget();
        h.presented.forget();
        h.window.setVisible(false);
    }

    fn bringUp(h: *Host) void {
        h.pw.raise();
        h.window.setVisible(true);
    }

    /// Takes note of where the window is, for the next run.
    fn notePlace(h: *Host) void {
        h.place.state = if (h.pw.isFullscreen()) .full_screen else if (h.pw.isMaximized()) .maximized else .normal;
        if (h.place.state != .normal or h.pw.isMinimized()) return;
        const size = logicalSize(h.pw);
        if (size[0] < 1 or size[1] < 1) return;
        h.place.size = .{ @intFromFloat(@round(size[0])), @intFromFloat(@round(size[1])) };
        h.place.at = h.pw.position();
    }

    fn background(h: *const Host) core.Color {
        return h.opts.background orelse h.window.app.shown.named.get(.background);
    }

    /// An event of popup `s` as the window's own, or null when it is not one for it.
    fn fromPopup(h: *Host, s: anytype, e: core.event.Event) ?core.event.Event {
        var out = e;
        switch (out) {
            inline .mouse_moved, .mouse_down, .mouse_up, .mouse_wheel, .scroll_released, .touch, .pinch, .drop_moved, .dropped => |*v| {
                v.x += s.bounds.x;
                v.y += s.bounds.y;
            },
            .exposed => {
                s.content = 0;
                h.window.dirty = true;
                return null;
            },
            // The system closed it.
            .close_requested => |id| return .{ .moved = id },
            .resized, .scale_changed, .moved, .minimized, .restored, .occluded, .focus_lost, .focus_gained => return null,
            else => {},
        }
        return out;
    }

    /// Windows keeps a window's pixels as the display's scale changes, so it would show less as the
    /// scale grows. A maximized window waits until it is restored.
    fn keepSize(h: *Host) void {
        if (@import("builtin").os.tag != .windows) return;
        const now = h.pw.scale();
        if (now == h.sized_at or h.pw.isMaximized() or h.pw.isFullscreen() or h.pw.isMinimized()) return;
        const px = h.pw.sizePx();
        h.pw.setSize(@intFromFloat(@round(@as(f32, @floatFromInt(px[0])) / h.sized_at)), @intFromFloat(@round(@as(f32, @floatFromInt(px[1])) / h.sized_at)));
        h.sized_at = now;
    }

    /// Handles an event for this window; false when the window is to close.
    fn handle(h: *Host, p: *platform.Platform, e: core.event.Event) !bool {
        const w = &h.window;
        h.taken = false;
        h.presented.saw(e);
        switch (e) {
            .resized, .scale_changed, .moved, .restored => {
                const was = h.place;
                h.notePlace();
                if (@import("builtin").os.tag == .macos) if (h.back.changed(was, h.place)) |to| {
                    h.pw.setSize(to.size[0], to.size[1]);
                    if (to.at) |at| h.pw.setPosition(at);
                };
                if (h.pw.isMaximized() != w.maximized.peek()) w.setMaximized(h.pw.isMaximized());
                if (h.pw.isFullscreen() != w.full_screen.peek()) w.setFullScreen(h.pw.isFullscreen());
            },
            else => {},
        }
        switch (e) {
            .close_requested => return !h.closes(),
            .resized, .scale_changed => {
                if (e == .scale_changed) {
                    if (h.opts.min_size) |s| h.pw.setMinSize(s[0], s[1]);
                    if (h.opts.max_size) |s| h.pw.setMaxSize(s[0], s[1]);
                }
                h.keepSize();
                w.resize(logicalSize(h.pw), h.pw.scale());
            },
            // It may be on its way between the window and a popup.
            .mouse_left => if (h.popups.open.items.len > 0) {
                h.left = true;
                return true;
            },
            .mouse_moved => h.left = false,
            else => {},
        }
        const fx = w.handle(e, p.now()) catch |err| {
            try h.failures.note("an event", err);
            return true;
        };
        h.taken = fx.taken;
        p.setCursor(fx.cursor);
        if (w.input.holding != h.holds) {
            h.holds = w.input.holding;
            if (h.holds) p.holdPointer(e.window() orelse h.pw.id()) else p.releasePointer();
        }
        const dragging = &w.input.dragging;
        if (fx.drag_out) |out| {
            if (!p.startDragOut(h.pw, out)) dragging.trip = .refused;
        } else if (!dragging.isOut()) p.endDragOut(h.pw.id());
        if (fx.window) |action| switch (action) {
            .minimize => h.pw.minimize(),
            .toggle_maximize => h.pw.toggleMaximize(),
            .close => if (h.closes()) return false,
        };
        return h.applyPending();
    }

    fn applyPending(h: *Host) bool {
        const w = &h.window;
        if (w.pending.title) |t| {
            h.pw.setTitle(t);
            h.app.gpa.free(t);
            w.pending.title = null;
        }
        if (w.pending.full_screen) |on| h.pw.setFullScreen(on);
        w.pending.full_screen = null;
        if (w.pending.always_on_top) |on| h.pw.setAlwaysOnTop(on);
        w.pending.always_on_top = null;
        if (w.pending.size) |s| {
            h.back.resized(s);
            h.pw.setSize(s[0], s[1]);
        }
        w.pending.size = null;
        if (w.pending.position) |at| {
            h.back.moved(at);
            h.pw.setPosition(at);
        }
        w.pending.position = null;
        if (w.pending.hide) h.hide();
        w.pending.hide = false;
        if (w.pending.raise) h.bringUp();
        w.pending.raise = false;
        if (w.pending.text_input) |on| {
            if (on) h.pw.startTextInput() else h.pw.stopTextInput();
            w.pending.text_input = null;
        }
        if (w.pending.text_input_area) |area| {
            h.pw.setTextInputArea(area.x, area.y, area.w, area.h, area.cursor);
            w.pending.text_input_area = null;
        }
        if (w.pending.window_action) |action| {
            w.pending.window_action = null;
            switch (action) {
                .minimize => h.pw.minimize(),
                .toggle_maximize => h.pw.toggleMaximize(),
                .close => return !h.closes(),
            }
        }
        return true;
    }

    /// Shows screen readers the window as it is now.
    fn read(h: *Host) error{OutOfMemory}!void {
        const shown = try h.readers.window(h.pw.id());
        const active = h.pw.hasFocus();
        const title = h.pw.title();
        const renamed = if (shown.tree.get(a11y.Tree.window_id)) |n| !std.mem.eql(u8, n.name, title) else true;
        if (!shown.fresh and !h.unread and active == shown.active and !renamed) return;
        try h.window.access(&shown.next, title);
        const at = h.pw.position();
        try h.readers.changed(shown, .{
            .at = if (at) |xy| .{ @floatFromInt(xy[0]), @floatFromInt(xy[1]) } else null,
            // Wayland's own units are logical.
            .scale = if (at != null) h.pw.scale() else 1,
        }, active);
        h.unread = false;
    }

    /// Runs the window's timers and draws a frame if it needs one and its pacing allows.
    /// Returns `false` when a pending close action requested shutting down this window.
    fn frame(h: *Host, p: *platform.Platform) !bool {
        const w = &h.window;
        if (h.left) {
            h.left = false;
            _ = w.handle(.{ .mouse_left = h.pw.id() }, p.now()) catch |err| try h.failures.note("an event", err);
        }
        w.tick(p.now()) catch |err| try h.failures.note("a timer", err);
        if (!h.applyPending()) return false;
        if (!w.needsFrame() or !h.turn.ready()) return true;
        const hz = h.pw.refreshHz();
        if (h.pacer.waitMs(platform.Platform.ticksNs(), hz) > 0) return true;
        platform.Platform.sleepNs(h.pacer.left(platform.Platform.ticksNs(), hz));
        const renderer = &h.renderer.?;
        const before = h.presented;
        // Until this one is drawn whole.
        h.presented.forget();
        const freezes = w.wantsFreeze();
        if (freezes) renderer.freeze(&w.scene, h.pw.sizePx(), h.background()) catch |err| {
            try h.failures.undrawn("a freeze", err);
            return true;
        };
        h.popups.look(w, h.pw);
        const begun = platform.Platform.ticksNs();
        const fx = w.draw(renderer.atlas()) catch |err| {
            try h.failures.undrawn("a frame", err);
            return true;
        };
        const start = platform.Platform.ticksNs();
        var repeats = false;
        {
            const z = trace.zone(@src(), "render");
            defer z.end();
            const with: Presented.With = .{ .size = h.pw.sizePx(), .background = h.background() };
            // Only the swapchain paces on a display that does not say its rate; a page paces itself.
            const paced = hz > 0 or platform.web;
            const changes: scene.Changes = if (freezes or !before.matches(with)) .everything else .between(&w.scene, &w.last, with.size);
            repeats = paced and changes.none() and before.recent(start) and renderer.repeat(&w.scene);
            if (repeats) h.presented = before else {
                h.turn.take();
                const presented = renderer.drawChanges(&w.scene, with.background, &changes) catch |err| {
                    h.turn.forget();
                    w.dirty = true;
                    try h.failures.undrawn("rendering", err);
                    return true;
                };
                if (presented) h.presented.took(with, start) else h.turn.forget();
            }
            h.popups.show(w, h.pw, h.device) catch |err| {
                w.dirty = true;
                try h.failures.undrawn("a popup", err);
                return true;
            };
        }
        h.failures.drew();
        h.unread = true;
        w.stats.render_ns = platform.Platform.ticksNs() - start;
        const done = platform.Platform.ticksNs();
        h.pacer.drew(done, done - begun -| renderer.waited_ns);
        h.pacer.alone = repeats;
        trace.frame();
        p.setCursor(fx.cursor);
        return h.applyPending();
    }
};

/// Spaces frames about a refresh apart. After a pause the window's images are all free, so
/// the swapchain holds nothing back: frames drawn back to back would wait in its queue and
/// reach the screen a refresh apart each, showing motion sampled a moment apart (a stall, then
/// a jump). Paced, each frame samples motion when it will show; the swapchain's wait keeps
/// them on the refresh. A frame starts as much earlier as the ones before it took to draw.
const Pacer = struct {
    /// When the last frame was handed to the swapchain; 0 before the first.
    last_ns: u64 = 0,
    /// The work of a frame, waiting left out: the last one's, or a longer one's a little before.
    work_ns: u64 = 0,
    /// The last frame was not given to the swapchain, whose wait holds back none after it.
    alone: bool = false,

    fn drew(self: *Pacer, now_ns: u64, work_ns: u64) void {
        self.last_ns = now_ns;
        self.work_ns = @max(work_ns, self.work_ns - self.work_ns / 8);
    }

    /// A refresh, less a little, so the swapchain and not this sets the rhythm while it waits.
    fn spacing(self: *const Pacer, hz: f32) u64 {
        if (!(hz > 0)) return 0;
        return @intFromFloat(1e9 / @as(f64, @max(hz, 1)) * @as(f64, if (self.alone) 1 else 0.875));
    }

    /// Nanoseconds until the next frame may start.
    fn left(self: *const Pacer, now_ns: u64, hz: f32) u64 {
        if (self.last_ns == 0) return 0;
        const due = self.last_ns + (self.spacing(hz) -| self.work_ns);
        return if (now_ns >= due) 0 else due - now_ns;
    }

    /// Whole milliseconds the loop can wait for events before the next frame, keeping the
    /// last one for a precise sleep.
    fn waitMs(self: *const Pacer, now_ns: u64, hz: f32) i32 {
        const ns = self.left(now_ns, hz);
        return if (ns < 2 * std.time.ns_per_ms) 0 else @intCast((ns - std.time.ns_per_ms) / std.time.ns_per_ms);
    }
};

/// Frames, events and timers that fail are dropped and logged, and the window is drawn again
/// a moment later: memory or a font may be back by then. The app ends only when frames keep
/// failing.
const Failures = struct {
    /// Failures since the last frame that drew.
    n: u32 = 0,
    retrying: bool = false,
    /// Frames in a row that failed.
    frames: u32 = 0,
    wants_gpu: bool = false,

    /// Failures in a row past which the app gives up: by then it is not passing.
    const limit = 50;
    /// The wait before the next try, so a failure does not spin the processor.
    const retry_ms = 100;

    fn note(self: *Failures, what: []const u8, err: anyerror) anyerror!void {
        self.n += 1;
        self.retrying = true;
        if (!@import("builtin").is_test) std.log.err("{s} failed ({s}); trying again", .{ what, @errorName(err) });
        if (self.n >= limit) return err;
    }

    /// A frame failed: the GPU is known to be lost, or may be after a few in a row, and again some
    /// after that.
    fn undrawn(self: *Failures, what: []const u8, err: anyerror) anyerror!void {
        self.frames += 1;
        self.wants_gpu = err == error.GpuDevice or (err != error.OutOfMemory and self.frames % 10 == 3);
        try self.note(what, err);
    }

    fn drew(self: *Failures) void {
        self.n = 0;
        self.frames = 0;
    }

    /// Whether to start the GPU again, once.
    fn wantsGpu(self: *Failures) bool {
        defer self.wants_gpu = false;
        return self.wants_gpu;
    }

    /// Whether to wait before the next try, once.
    fn backingOff(self: *Failures) bool {
        defer self.retrying = false;
        return self.retrying;
    }
};

fn setIcon(gpa: std.mem.Allocator, pw: platform.Window, im: *const image.Image) error{OutOfMemory}!void {
    const level = im.levels[0];
    const rgba = try outside_mod.straight(gpa, level.pixels);
    defer gpa.free(rgba);
    pw.setIcon(level.width, level.height, rgba);
}

fn earliest(a: ?i64, b: ?i64) ?i64 {
    if (a) |x| return if (b) |y| @min(x, y) else x;
    return b;
}

fn logicalSize(pw: platform.Window) [2]f32 {
    const px = pw.sizePx();
    const s = pw.scale();
    return .{ @as(f32, @floatFromInt(px[0])) / s, @as(f32, @floatFromInt(px[1])) / s };
}

test "allowClose honors on_close_requested callback with app state and window identity" {
    const Dummy = struct {
        pub fn render(_: *@This(), cx: *App.RenderCx) *@import("element").Element {
            return @import("element").ui.div(cx, .{});
        }
    };
    const State = struct {
        allow: bool = false,
        seen_root: core.Id = .none,
    };
    const app = try App.create(std.testing.allocator, .{});
    defer app.destroy();
    const st = try app.global(State);
    const v = try app.view(Dummy, .{});
    var w: Window = .init(app, v, .{ 100, 100 }, 1);
    defer w.deinit();

    const cb = struct {
        fn f(a: *App, win: *const Window) bool {
            const s = a.global(State) catch return true;
            s.seen_root = win.root;
            return s.allow;
        }
    }.f;

    try std.testing.expect(allowClose(app, &w, .{}));
    try std.testing.expect(!allowClose(app, &w, .{ .on_close_requested = cb }));
    try std.testing.expectEqual(v.id, st.seen_root);
    st.allow = true;
    try std.testing.expect(allowClose(app, &w, .{ .on_close_requested = cb }));
}

test "finishClose runs on_closed before optionally releasing the root view" {
    const Dummy = struct {
        pub fn render(_: *@This(), cx: *App.RenderCx) *@import("element").Element {
            return @import("element").ui.div(cx, .{});
        }
    };
    const State = struct {
        calls: u32 = 0,
        last_root: core.Id = .none,
        alive_in_hook: bool = false,
    };
    const app = try App.create(std.testing.allocator, .{});
    defer app.destroy();
    const st = try app.global(State);

    const onClosed = struct {
        fn f(a: *App, root: core.Id) void {
            const s = a.global(State) catch return;
            s.calls += 1;
            s.last_root = root;
            s.alive_in_hook = a.views.get(root) != null;
        }
    }.f;

    // Main `run` window defaults to preserving its root view.
    const primary = try app.view(Dummy, .{});
    finishClose(app, primary.id, .{ .on_closed = onClosed }, false);
    try std.testing.expectEqual(@as(u32, 1), st.calls);
    try std.testing.expectEqual(primary.id, st.last_root);
    try std.testing.expect(st.alive_in_hook);
    try std.testing.expect(primary.get(app) != null);
    app.release(primary);

    // Secondary `openWindow` defaults to releasing its root view after running `on_closed`.
    const secondary = try app.view(Dummy, .{});
    finishClose(app, secondary.id, .{ .on_closed = onClosed }, true);
    try std.testing.expectEqual(@as(u32, 2), st.calls);
    try std.testing.expectEqual(secondary.id, st.last_root);
    try std.testing.expect(st.alive_in_hook);
    try std.testing.expect(secondary.get(app) == null);
    try std.testing.expectEqual(@as(u32, 0), app.views.len);

    // Explicit `release_on_close = false` keeps even secondary views alive.
    const kept = try app.view(Dummy, .{});
    finishClose(app, kept.id, .{ .on_closed = onClosed, .release_on_close = false }, true);
    try std.testing.expectEqual(@as(u32, 3), st.calls);
    try std.testing.expect(kept.get(app) != null);
    app.release(kept);
}

test "frames after a pause are spaced a refresh apart, not drawn back to back" {
    var pacer: Pacer = .{};
    const hz: f32 = 144;
    try std.testing.expectEqual(@as(u64, 0), pacer.left(5_000_000, hz));
    pacer.last_ns = 5_000_000;
    // 6.07 ms after a frame at 144 Hz.
    try std.testing.expectEqual(@as(u64, 6_076_388), pacer.left(5_000_000, hz));
    try std.testing.expectEqual(@as(i32, 5), pacer.waitMs(5_000_000, hz));
    try std.testing.expectEqual(@as(i32, 0), pacer.waitMs(10_000_000, hz));
    try std.testing.expectEqual(@as(u64, 1_076_388), pacer.left(10_000_000, hz));
    try std.testing.expectEqual(@as(u64, 0), pacer.left(12_000_000, hz));
    // A display that does not say its rate: the swapchain alone paces.
    try std.testing.expectEqual(@as(u64, 0), pacer.left(5_000_001, 0));
    // Nothing given to the swapchain, so nothing waits there: a whole refresh.
    pacer.alone = true;
    try std.testing.expectEqual(@as(u64, 6_944_444), pacer.left(5_000_000, hz));
}

test "frames that take a while to draw still make every refresh" {
    const hz: f32 = 144;
    const refresh: u64 = 6_944_444;
    var pacer: Pacer = .{};
    var now: u64 = 0;
    var shown: u64 = 0;
    for (0..200) |i| {
        now += pacer.left(now, hz);
        const work: u64 = if (i % 3 == 0) 3_000_000 else 2_500_000;
        // Drawn, it waits for the refresh after the last one it was shown at.
        now = @max(now + work, shown * refresh);
        const at = now / refresh + 1;
        if (i > 1) try std.testing.expect(at <= shown + 1);
        shown = at;
        pacer.drew(now, work);
    }
}

test "the GPU is started again when lost or after three frames in a row fail, not for one or for want of memory" {
    var f: Failures = .{};
    for (0..2) |_| try f.undrawn("rendering", error.Frame);
    try std.testing.expect(!f.wantsGpu());
    f.drew();
    for (0..3) |_| {
        try std.testing.expect(!f.wantsGpu());
        try f.undrawn("rendering", error.Frame);
    }
    try std.testing.expect(f.wantsGpu());
    try std.testing.expect(!f.wantsGpu());
    f.drew();
    for (0..3) |_| try f.undrawn("a frame", error.OutOfMemory);
    try std.testing.expect(!f.wantsGpu());
    try f.undrawn("rendering", error.GpuDevice);
    try std.testing.expect(f.wantsGpu());
}

test "Failures backs off and only fails after reaching limit" {
    var f: Failures = .{};
    for (1..Failures.limit) |n| {
        try f.note("rendering", error.Frame);
        try std.testing.expectEqual(@as(u32, @intCast(n)), f.n);
        try std.testing.expect(f.backingOff());
        try std.testing.expect(!f.backingOff());
    }
    try std.testing.expectError(error.Frame, f.note("rendering", error.Frame));
}
