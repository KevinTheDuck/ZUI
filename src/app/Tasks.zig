//! Work off the UI thread, as GPUI's background tasks: a job runs on a worker thread, then
//! lands back on the UI thread, where the view that started it takes the result and renders
//! again. A view released meanwhile is not called, nor one whose state the owner lived in;
//! the job is dropped. As many run at once as there are processors, and eight at least; the
//! others wait their turn, first come first served.
//!
//! A job is a value of a type with `pub fn run(self: *Clone, io: std.Io) void`, which fills in
//! its result, and optionally `pub fn deinit(self: *Clone, gpa: std.mem.Allocator) void`. One
//! that takes long can have `run(self: *Clone, io: std.Io, progress: zui.Progress) void`, to
//! say how far it is and stop when it is not wanted any more. It is copied to the heap; the worker allocates with the app's allocator, which must be safe to
//! use from another thread, as the standard general-purpose ones are. Jobs run with the
//! `Io` the app was given (`App.Options.io`, the process's own, with its environment for
//! the processes a job starts); without one, with an `Io` of the app's that has none.
//!
//! What a system dialog answers lands the same way (`begin`, then `answer` from any thread).
//! A dialog still open when the app goes away answers into nothing: the hub they share
//! outlives the app until the last of them answers.
//!
//! Where a program has no threads, as in a browser, jobs run on the UI thread between frames,
//! one after each (`runHere`): one that takes long holds the app up.

const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");

const Tasks = @This();

gpa: std.mem.Allocator,
/// The `Io` jobs run with: the app's, or `fallback`.
io: ?std.Io = null,
fallback: ?*std.Io.Threaded = null,
hub: *Hub,
last_id: u64 = 0,
/// How many jobs run at once.
limit: usize,

/// What the UI thread, the workers and open dialogs share. Freed by the last of the app and
/// the dialogs still open.
pub const Hub = struct {
    gpa: std.mem.Allocator,
    lock: std.atomic.Mutex = .unlocked,
    /// False once the app is gone.
    alive: bool = true,
    /// The app, and each dialog still open.
    refs: u32 = 1,
    /// Every task not yet dropped, through `Task.live_next`: running, waiting for a dialog,
    /// or done.
    live: ?*Task = null,
    /// Tasks done, first done first, through `Task.done_next`.
    done_head: ?*Task = null,
    done_tail: ?*Task = null,
    /// Jobs started and not done, waiting ones included.
    running: usize = 0,
    /// Jobs no worker has taken yet, first come first, through `Task.queue_next`.
    queue_head: ?*Task = null,
    queue_tail: ?*Task = null,
    workers: [max_workers]Worker = @splat(.{}),
    /// Called when a task is done, to wake the event loop: from any thread.
    wake: ?*const fn () void = null,

    fn hold(self: *Hub) void {
        while (!self.lock.tryLock()) std.atomic.spinLoopHint();
    }

    fn release(self: *Hub) void {
        self.lock.unlock();
    }

    fn link(self: *Hub, t: *Task) void {
        t.live_next = self.live;
        t.live_prev = null;
        if (self.live) |l| l.live_prev = t;
        self.live = t;
    }

    fn unlink(self: *Hub, t: *Task) void {
        if (t.live_prev) |p| p.live_next = t.live_next else self.live = t.live_next;
        if (t.live_next) |n| n.live_prev = t.live_prev;
        t.live_next = null;
        t.live_prev = null;
    }

    /// The next job to run, or null, when the worker that asked is to end.
    fn next(self: *Hub, worker: *Worker) ?*Task {
        self.hold();
        defer self.release();
        const t = self.queue_head orelse {
            worker.state = .done;
            return null;
        };
        self.queue_head = t.queue_next;
        if (self.queue_head == null) self.queue_tail = null;
        return t;
    }

    fn pushDone(self: *Hub, t: *Task) void {
        t.done_next = null;
        if (self.done_tail) |tail| tail.done_next = t else self.done_head = t;
        self.done_tail = t;
    }

    /// With the lock held, so it neither outlives the hub nor runs after `setWake(null)`.
    fn wakeLoop(self: *Hub) void {
        if (self.wake) |f| f();
    }
};

const max_workers = 64;

/// A thread that runs jobs until there are none waiting.
const Worker = struct {
    /// The UI thread's own.
    thread: ?std.Thread = null,
    state: enum { free, busy, done } = .free,
};

pub const Task = struct {
    /// What a `Job` knows it by.
    id: u64 = 0,
    view: core.Id,
    owner: *anyopaque,
    job: *anyopaque,
    /// The window it was started from, where it lands; null once that window closes.
    window: ?*anyopaque = null,
    run: *const fn (job: *anyopaque, io: std.Io, progress: Progress) void,
    /// Hands the job to its view, on the UI thread.
    land: *const fn (owner: *anyopaque, cx: *anyopaque, job: *anyopaque) void,
    destroy: *const fn (gpa: std.mem.Allocator, job: *anyopaque) void,
    /// Its owner went away: it is dropped, not landed.
    cancelled: bool = false,
    /// Its `Job` was cancelled: it is dropped, and does not run if it has not begun.
    stopped: std.atomic.Value(bool) = .init(false),
    /// Being handed to its view, so no longer under way.
    landing: bool = false,
    /// How far it is, as the bits of an `f32`, and whether the UI thread has yet to see it.
    far: std.atomic.Value(u32) = .init(0),
    reported: std.atomic.Value(bool) = .init(false),
    /// A dialog's, which answers from outside.
    external: bool = false,
    live_next: ?*Task = null,
    live_prev: ?*Task = null,
    done_next: ?*Task = null,
    queue_next: ?*Task = null,
};

/// Passed to a running job to report progress and check for cancellation. Used from the thread of
/// the job.
pub const Progress = struct {
    hub: *Hub,
    task: *Task,

    /// Reports progress from 0 to 1. Views that display the progress render again. Can be called
    /// frequently.
    pub fn report(self: Progress, part: f32) void {
        const t = self.task;
        t.far.store(@bitCast(std.math.clamp(part, 0, 1)), .release);
        if (t.reported.swap(true, .acq_rel)) return;
        self.hub.hold();
        defer self.hub.release();
        self.hub.wakeLoop();
    }

    /// Returns whether the job was cancelled or the view that started it was released.
    pub fn cancelled(self: Progress) bool {
        return self.task.stopped.load(.acquire) or @atomicLoad(bool, &self.task.cancelled, .acquire);
    }
};

pub fn init(gpa: std.mem.Allocator, io: ?std.Io) error{OutOfMemory}!Tasks {
    const hub = try gpa.create(Hub);
    hub.* = .{ .gpa = gpa };
    return .{ .gpa = gpa, .io = io, .hub = hub, .limit = std.math.clamp(std.Thread.getCpuCount() catch 8, 8, max_workers) };
}

/// Waits for the jobs still running and drops every task; dialogs still open answer into
/// nothing.
pub fn deinit(self: *Tasks) void {
    self.finish();
    const hub = self.hub;
    if (!builtin.single_threaded) for (&hub.workers) |*w| if (w.thread) |th| {
        th.join();
        w.* = .{};
    };
    var last = false;
    {
        hub.hold();
        defer hub.release();
        hub.alive = false;
        hub.wake = null;
        var it = hub.live;
        while (it) |t| {
            it = t.live_next;
            // An open dialog's task is its own to free when it answers.
            if (t.external and !isDone(hub, t)) continue;
            hub.unlink(t);
            dropTask(self.gpa, t);
        }
        hub.done_head = null;
        hub.done_tail = null;
        hub.refs -= 1;
        last = hub.refs == 0;
    }
    if (last) self.gpa.destroy(hub);
    if (self.fallback) |f| {
        f.deinit();
        self.gpa.destroy(f);
    }
}

fn isDone(hub: *Hub, t: *Task) bool {
    var it = hub.done_head;
    while (it) |d| : (it = d.done_next) if (d == t) return true;
    return false;
}

/// Sets what wakes the event loop when a task is done, from any thread; null to stop.
pub fn setWake(self: *Tasks, f: ?*const fn () void) void {
    const hub = self.hub;
    hub.hold();
    defer hub.release();
    hub.wake = f;
}

fn ioOf(self: *Tasks) error{OutOfMemory}!std.Io {
    if (self.io) |io| return io;
    if (self.fallback == null) {
        const f = try self.gpa.create(std.Io.Threaded);
        f.* = .init(self.gpa, .{});
        self.fallback = f;
    }
    return self.fallback.?.io();
}

/// Runs `t` on a worker once one is free, or here after the next frame when there are no threads.
pub fn start(self: *Tasks, t: *Task) error{OutOfMemory}!void {
    const io = try self.ioOf();
    const hub = self.hub;
    self.last_id += 1;
    t.id = self.last_id;
    var busy: usize = 0;
    var free: ?*Worker = null;
    {
        hub.hold();
        defer hub.release();
        hub.link(t);
        hub.running += 1;
        if (hub.queue_tail) |tail| tail.queue_next = t else hub.queue_head = t;
        hub.queue_tail = t;
        if (builtin.single_threaded) return hub.wakeLoop();
        for (&hub.workers) |*w| {
            if (w.state == .busy) busy += 1 else if (free == null) free = w;
        }
        if (busy >= self.limit) return;
        free.?.state = .busy;
    }
    const w = free.?;
    // It has ended, or is about to.
    if (w.thread) |th| th.join();
    w.thread = std.Thread.spawn(.{}, work, .{ hub, w, io }) catch null;
    if (w.thread != null) return;
    // Without a thread, a worker takes it when done with its own, or it runs now.
    if (busy == 0) return work(hub, w, io);
    hub.hold();
    defer hub.release();
    w.state = .free;
}

/// The job `id` that is under way, waiting or running; null once it landed or was cancelled.
/// Its owner's own to look at: only the UI thread frees one.
pub fn find(self: *Tasks, id: u64) ?*Task {
    if (id == 0) return null;
    const hub = self.hub;
    hub.hold();
    defer hub.release();
    var it = hub.live;
    while (it) |t| : (it = t.live_next) {
        if (t.id == id) return if (t.landing or t.stopped.load(.acquire)) null else t;
    }
    return null;
}

/// The newest task older than `before` that reported since it was last asked, and its view.
pub fn nextReport(self: *Tasks, before: u64) ?struct { id: u64, view: core.Id } {
    const hub = self.hub;
    hub.hold();
    defer hub.release();
    var it = hub.live;
    while (it) |t| : (it = t.live_next) {
        if (t.id < before and t.reported.swap(false, .acq_rel)) return .{ .id = t.id, .view = t.view };
    }
    return null;
}

/// Notes `t`, a dialog's, which `answer` hands over when the dialog answers.
pub fn begin(self: *Tasks, t: *Task) void {
    t.external = true;
    const hub = self.hub;
    hub.hold();
    defer hub.release();
    hub.link(t);
    hub.refs += 1;
}

/// Undoes `begin` for a dialog that did not open.
pub fn abandon(self: *Tasks, t: *Task) void {
    const hub = self.hub;
    hub.hold();
    defer hub.release();
    hub.unlink(t);
    hub.refs -= 1;
}

/// Hands over `t`, begun with `begin`, for the UI thread to land: from any thread, even after
/// the app is gone, when it is freed instead. `hub` is `Tasks.hub`, which the caller kept.
pub fn answer(hub: *Hub, t: *Task) void {
    // Past the lock the hub may be another's to free, unless this was the last of it.
    const gpa = hub.gpa;
    hub.hold();
    hub.refs -= 1;
    const alive = hub.alive;
    const last = hub.refs == 0;
    if (alive) {
        hub.pushDone(t);
        hub.wakeLoop();
    }
    hub.release();
    if (alive) return;
    dropTask(gpa, t);
    if (last) gpa.destroy(hub);
}

/// Cancels the tasks whose owner lies in `[start, start + len)`: state going away.
pub fn cancelWithin(self: *Tasks, start_addr: usize, len: usize) void {
    if (len == 0) return;
    const hub = self.hub;
    hub.hold();
    defer hub.release();
    var it = hub.live;
    while (it) |t| : (it = t.live_next) {
        const a = @intFromPtr(t.owner);
        if (a >= start_addr and a < start_addr + len) @atomicStore(bool, &t.cancelled, true, .release);
    }
}

/// Forgets `window`, closing: its tasks land without one.
pub fn forgetWindow(self: *Tasks, window: *anyopaque) void {
    const hub = self.hub;
    hub.hold();
    defer hub.release();
    var it = hub.live;
    while (it) |t| : (it = t.live_next) if (t.window == window) {
        t.window = null;
    };
}

/// Takes the tasks done since the last call, first done first, through `done_next`; the
/// caller lands or drops each with `drop`.
pub fn collect(self: *Tasks) ?*Task {
    const hub = self.hub;
    hub.hold();
    defer hub.release();
    const head = hub.done_head;
    hub.done_head = null;
    hub.done_tail = null;
    return head;
}

/// Waits for every job running to be done: for tests and snapshots. Dialogs are not waited
/// for.
pub fn finish(self: *Tasks) void {
    const hub = self.hub;
    while (true) {
        hub.hold();
        const busy = hub.running;
        hub.release();
        if (busy == 0) return;
        if (builtin.single_threaded) _ = self.runHere() else std.Thread.yield() catch {};
    }
}

/// Runs the job that has waited longest on this thread, for want of others; whether one did.
pub fn runHere(self: *Tasks) bool {
    const t = self.hub.queue_head orelse return false;
    self.hub.queue_head = t.queue_next;
    if (self.hub.queue_head == null) self.hub.queue_tail = null;
    // `start` made sure of it.
    runTask(self.hub, t, self.ioOf() catch unreachable);
    return true;
}

/// Frees a task taken with `collect`.
pub fn drop(self: *Tasks, t: *Task) void {
    const hub = self.hub;
    {
        hub.hold();
        defer hub.release();
        hub.unlink(t);
    }
    dropTask(self.gpa, t);
}

fn dropTask(gpa: std.mem.Allocator, t: *Task) void {
    t.destroy(gpa, t.job);
    gpa.destroy(t);
}

fn work(hub: *Hub, worker: *Worker, io: std.Io) void {
    while (hub.next(worker)) |t| runTask(hub, t, io);
}

fn runTask(hub: *Hub, t: *Task, io: std.Io) void {
    if (!t.stopped.load(.acquire)) t.run(t.job, io, .{ .hub = hub, .task = t });
    hub.hold();
    defer hub.release();
    hub.pushDone(t);
    hub.running -= 1;
    hub.wakeLoop();
}

test "a dialog that answers after the app is gone frees itself and the hub" {
    const gpa = std.testing.allocator;
    var tasks = try Tasks.init(gpa, null);
    const Noop = struct {
        fn run(_: *anyopaque, _: std.Io, _: Progress) void {}
        fn land(_: *anyopaque, _: *anyopaque, _: *anyopaque) void {}
        fn destroy(g: std.mem.Allocator, p: *anyopaque) void {
            g.destroy(@as(*u8, @ptrCast(p)));
        }
    };
    const job = try gpa.create(u8);
    const t = try gpa.create(Task);
    t.* = .{ .view = .none, .owner = job, .job = job, .run = Noop.run, .land = Noop.land, .destroy = Noop.destroy };
    tasks.begin(t);
    const hub = tasks.hub;
    tasks.deinit();
    // Nothing leaks: the testing allocator checks.
    answer(hub, t);
}
