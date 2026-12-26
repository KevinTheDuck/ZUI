//! A handle to a job that runs on a worker thread. Store it in a view to start, track and cancel
//! the job.
//!
//!     clone: zui.Job = .{},
//!
//!     fn clicked(self: *Library, cx: *zui.EventCx) void {
//!         self.clone.start(cx, self, Clone{ .url = self.url }, cloned) catch return;
//!     }
//!     fn cloned(self: *Library, cx: *zui.EventCx, job: *Clone) void { ... }
//!
//! In `render`, `self.clone.running(cx)` returns whether the job is running and
//! `self.clone.progress(cx)` returns its last reported progress. A `Job` does not need to be
//! released. Jobs are cancelled when their view is released. Use `cx.spawn` to run a job without a
//! handle.

const App = @import("App.zig");
const Tasks = @import("Tasks.zig");

const Job = @This();

id: u64 = 0,

/// Runs `job` on a worker thread, then calls `land` with `owner`, which must be the view of this
/// handler. If a job is already running, it is cancelled first.
pub fn start(self: *Job, cx: *const App.EventCx, owner: anytype, job: anytype, comptime land: fn (@TypeOf(owner), *App.EventCx, *@TypeOf(job)) void) error{OutOfMemory}!void {
    self.cancel(cx);
    self.id = try cx.app.spawnTask(cx.window, cx.view, owner, job, land);
    cx.notify();
}

/// Cancels the job. Its result is discarded. A job that is already running continues until it
/// checks `Progress.cancelled`.
pub fn cancel(self: *Job, cx: *const App.EventCx) void {
    const t = cx.app.tasks.find(self.id) orelse return;
    t.stopped.store(true, .release);
    self.id = 0;
    cx.notify();
}

/// Returns whether the job is queued or running. Can be called from `render` and from handlers.
pub fn running(self: Job, cx: anytype) bool {
    return cx.app.tasks.find(self.id) != null;
}

/// Returns the last reported progress, from 0 to 1. Returns 0 if the job is not running.
pub fn progress(self: Job, cx: anytype) f32 {
    const t: *Tasks.Task = cx.app.tasks.find(self.id) orelse return 0;
    return @bitCast(t.far.load(.acquire));
}

const std = @import("std");
const builtin = @import("builtin");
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
    if (builtin.single_threaded) return error.SkipZigTest;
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
    if (builtin.single_threaded) return error.SkipZigTest;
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

test "without threads, a job runs after a frame and not as it starts" {
    if (!builtin.single_threaded) return error.SkipZigTest;
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Follows, .{});
    const f = v.get(app).?;
    var open: std.atomic.Value(bool) = .init(true);
    var begun: std.atomic.Value(u32) = .init(0);
    var cx: App.EventCx = .{ .app = app, .graph = &app.graph, .window = null, .view = v.id };
    for (0..2) |_| try cx.spawn(f, Gate{ .open = &open, .begun = &begun }, Follows.done);
    try testing.expectEqual(0, begun.load(.acquire));
    app.workHere();
    try testing.expectEqual(1, begun.load(.acquire));
    try testing.expect(app.landTasks(false));
    try testing.expectEqual(1, f.landed);
    app.workHere();
    app.workHere();
    try testing.expect(app.landTasks(false));
    try testing.expectEqual(2, f.landed);
}
