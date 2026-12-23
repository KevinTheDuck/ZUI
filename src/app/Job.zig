//! Work off the UI thread that a view follows: kept in its state, to start, cancel and show how
//! far it is.
//!
//!     clone: zui.Job = .{},
//!
//!     fn clicked(self: *Library, cx: *zui.EventCx) void {
//!         self.clone.start(cx, self, Clone{ .url = self.url }, cloned) catch return;
//!     }
//!     fn cloned(self: *Library, cx: *zui.EventCx, job: *Clone) void { ... }
//!
//! In `render`, `self.clone.running(cx)` says whether it is under way and
//! `self.clone.progress(cx)` how far its `run` last reported. A `Job` holds no memory: there is
//! nothing to release, and a view that goes away leaves its own behind. See `Tasks` for what a
//! job is; `cx.spawn` runs one without a `Job`.

const App = @import("App.zig");
const Tasks = @import("Tasks.zig");

const Job = @This();

id: u64 = 0,

/// Runs `job`, then calls `land` with `owner`, this handler's view. One already under way is
/// cancelled first, so that the last started is the one that lands.
pub fn start(self: *Job, cx: *const App.EventCx, owner: anytype, job: anytype, comptime land: fn (@TypeOf(owner), *App.EventCx, *@TypeOf(job)) void) error{OutOfMemory}!void {
    self.cancel(cx);
    self.id = try cx.app.spawnTask(cx.window, cx.view, owner, job, land);
    cx.notify();
}

/// Drops it: it does not land, and does not run if it had yet to. One that runs goes on until
/// it asks its `Progress`.
pub fn cancel(self: *Job, cx: *const App.EventCx) void {
    const t = cx.app.tasks.find(self.id) orelse return;
    t.stopped.store(true, .release);
    self.id = 0;
    cx.notify();
}

/// Whether it is under way, waiting for its turn included. From a render or a handler.
pub fn running(self: Job, cx: anytype) bool {
    return cx.app.tasks.find(self.id) != null;
}

/// How far it is, from 0 to 1, as it last reported; 0 when it is not under way.
pub fn progress(self: Job, cx: anytype) f32 {
    const t: *Tasks.Task = cx.app.tasks.find(self.id) orelse return 0;
    return @bitCast(t.far.load(.acquire));
}

const std = @import("std");
const element = @import("element");
const Headless = @import("Headless.zig");
const testing = std.testing;

/// Runs until told to go on or cancelled.
const Gate = struct {
    open: *std.atomic.Value(bool),
    begun: *std.atomic.Value(u32),
    cancelled: bool = false,

    pub fn run(self: *Gate, _: std.Io, p: Tasks.Progress) void {
        _ = self.begun.fetchAdd(1, .acq_rel);
        p.report(0.5);
        while (!self.open.load(.acquire)) {
            if (p.cancelled()) return;
            std.Thread.yield() catch {};
        }
    }
};

const Follows = struct {
    job: Job = .{},
    landed: u32 = 0,
    shown: f32 = 0,

    fn done(self: *Follows, cx: *App.EventCx, _: *Gate) void {
        self.landed += 1;
        testing.expect(!self.job.running(cx)) catch @panic("a job lands once it is not running");
        cx.notify();
    }

    pub fn render(self: *Follows, cx: *App.RenderCx) *element.Element {
        self.shown = self.job.progress(cx);
        return element.ui.div(cx, .{});
    }
};

test "a job is followed: its progress renders its view again, cancelled it never lands" {
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Follows, .{});
    var h: Headless = .init(app, v, .{ 100, 100 });
    defer h.deinit();
    try h.settle();
    const f = v.get(app).?;
    var open: std.atomic.Value(bool) = .init(false);
    var begun: std.atomic.Value(u32) = .init(0);
    var cx: App.EventCx = .{ .app = app, .graph = &app.graph, .window = null, .view = v.id };

    try f.job.start(&cx, f, Gate{ .open = &open, .begun = &begun }, Follows.done);
    try testing.expect(f.job.running(&cx));
    while (begun.load(.acquire) == 0 or f.job.progress(&cx) == 0) std.Thread.yield() catch {};
    while (f.shown == 0) {
        _ = app.landTasks(false);
        try h.settle();
    }
    try testing.expectEqual(@as(f32, 0.5), f.shown);

    // Starting it again leaves the first behind, which ends by itself.
    try f.job.start(&cx, f, Gate{ .open = &open, .begun = &begun }, Follows.done);
    open.store(true, .release);
    try h.finishTasks();
    try testing.expectEqual(@as(u32, 1), f.landed);

    open.store(false, .release);
    try f.job.start(&cx, f, Gate{ .open = &open, .begun = &begun }, Follows.done);
    f.job.cancel(&cx);
    try testing.expect(!f.job.running(&cx));
    try h.finishTasks();
    try testing.expectEqual(@as(u32, 1), f.landed);
}

test "more jobs than workers wait their turn, and every one lands" {
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    app.tasks.limit = 3;
    const v = try app.view(Follows, .{});
    var h: Headless = .init(app, v, .{ 100, 100 });
    defer h.deinit();
    try h.settle();
    const f = v.get(app).?;
    var open: std.atomic.Value(bool) = .init(false);
    var begun: std.atomic.Value(u32) = .init(0);
    var cx: App.EventCx = .{ .app = app, .graph = &app.graph, .window = null, .view = v.id };
    for (0..200) |_| try cx.spawn(f, Gate{ .open = &open, .begun = &begun }, Follows.done);
    while (begun.load(.acquire) < 3) std.Thread.yield() catch {};
    for (0..200) |_| std.Thread.yield() catch {};
    try testing.expectEqual(@as(u32, 3), begun.load(.acquire));
    open.store(true, .release);
    try h.finishTasks();
    try testing.expectEqual(@as(u32, 200), f.landed);
}
