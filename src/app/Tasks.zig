//! Work off the UI thread, as GPUI's background tasks: a job runs on a thread of its own, then
//! lands back on the UI thread, where the view that started it takes the result and renders
//! again. A view released meanwhile is not called, nor one whose state the owner lived in;
//! the job is dropped.
//!
//! A job is a value of a type with `pub fn run(job: *Job, io: std.Io) void`, which fills in
//! its result, and optionally `pub fn deinit(job: *Job, gpa: std.mem.Allocator) void`. It is
//! copied to the heap; the worker allocates with the app's allocator, which must be safe to
//! use from another thread, as the standard general-purpose ones are. Jobs run with the
//! `Io` the app was given (`App.Options.io`, the process's own, with its environment for
//! the processes a job starts); without one, with an `Io` of the app's that has none.
//!
//! What a system dialog answers lands the same way (`begin`, then `answer` from any thread).
//! A dialog still open when the app goes away answers into nothing: the hub they share
//! outlives the app until the last of them answers.

const std = @import("std");
const core = @import("core");

const Tasks = @This();

gpa: std.mem.Allocator,
/// The `Io` jobs run with: the app's, or `fallback`.
io: ?std.Io = null,
fallback: ?*std.Io.Threaded = null,
hub: *Hub,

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
    running: usize = 0,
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

pub const Task = struct {
    view: core.Id,
    owner: *anyopaque,
    job: *anyopaque,
    /// The window it was started from, where it lands; null once that window closes.
    window: ?*anyopaque = null,
    thread: ?std.Thread = null,
    run: *const fn (job: *anyopaque, io: std.Io) void,
    /// Hands the job to its view, on the UI thread.
    land: *const fn (owner: *anyopaque, cx: *anyopaque, job: *anyopaque) void,
    destroy: *const fn (gpa: std.mem.Allocator, job: *anyopaque) void,
    /// Its owner went away: it is dropped, not landed.
    cancelled: bool = false,
    /// A dialog's, which answers from outside.
    external: bool = false,
    live_next: ?*Task = null,
    live_prev: ?*Task = null,
    done_next: ?*Task = null,
};

pub fn init(gpa: std.mem.Allocator, io: ?std.Io) error{OutOfMemory}!Tasks {
    const hub = try gpa.create(Hub);
    hub.* = .{ .gpa = gpa };
    return .{ .gpa = gpa, .io = io, .hub = hub };
}

/// Waits for the jobs still running and drops every task; dialogs still open answer into
/// nothing.
pub fn deinit(self: *Tasks) void {
    self.finish();
    const hub = self.hub;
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

/// Runs `t` on a thread of its own.
pub fn start(self: *Tasks, t: *Task) error{OutOfMemory}!void {
    const io = try self.ioOf();
    const hub = self.hub;
    {
        hub.hold();
        defer hub.release();
        hub.link(t);
        hub.running += 1;
    }
    t.thread = std.Thread.spawn(.{}, work, .{ hub, t, io }) catch blk: {
        // Without a thread, it runs now.
        work(hub, t, io);
        break :blk null;
    };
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
        if (a >= start_addr and a < start_addr + len) t.cancelled = true;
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
        std.Thread.yield() catch {};
    }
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
    if (t.thread) |th| th.join();
    t.destroy(gpa, t.job);
    gpa.destroy(t);
}

fn work(hub: *Hub, t: *Task, io: std.Io) void {
    t.run(t.job, io);
    {
        hub.hold();
        defer hub.release();
        hub.pushDone(t);
        hub.running -= 1;
        hub.wakeLoop();
    }
}

test "a dialog that answers after the app is gone frees itself and the hub" {
    const gpa = std.testing.allocator;
    var tasks = try Tasks.init(gpa, null);
    const Noop = struct {
        fn run(_: *anyopaque, _: std.Io) void {}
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
