//! Work off the UI thread, as GPUI's background tasks: a job runs on a thread of its own with
//! an `Io` of its own, then lands back on the UI thread, where the view that started it takes
//! the result and renders again. A view released meanwhile is not called; its job is dropped.
//!
//! A job is a value of a type with `pub fn run(job: *Job, io: std.Io) void`, which fills in
//! its result, and optionally `pub fn deinit(job: *Job, gpa: std.mem.Allocator) void`. It is
//! copied to the heap; the worker allocates with the app's allocator, which must be safe to
//! use from another thread, as the standard general-purpose ones are.

const std = @import("std");
const core = @import("core");

const Tasks = @This();

gpa: std.mem.Allocator,
/// Guards `done` and `running`, which the workers share.
lock: std.atomic.Mutex = .unlocked,
done: std.ArrayList(*Task) = .empty,
running: usize = 0,
/// Called on a worker when its job is done, to wake the event loop.
wake: ?*const fn () void = null,

pub const Task = struct {
    view: core.Id,
    owner: *anyopaque,
    job: *anyopaque,
    thread: ?std.Thread = null,
    run: *const fn (job: *anyopaque, io: std.Io) void,
    /// Hands the job to its view, on the UI thread.
    land: *const fn (owner: *anyopaque, cx: *anyopaque, job: *anyopaque) void,
    destroy: *const fn (gpa: std.mem.Allocator, job: *anyopaque) void,
};

pub fn init(gpa: std.mem.Allocator) Tasks {
    return .{ .gpa = gpa };
}

/// Waits for the jobs still running, and drops every job not landed.
pub fn deinit(self: *Tasks) void {
    self.finish();
    for (self.done.items) |t| self.drop(t);
    self.done.deinit(self.gpa);
}

pub fn start(self: *Tasks, t: *Task) error{OutOfMemory}!void {
    {
        // Room for every job running to land without allocating on a worker.
        self.hold();
        defer self.release();
        try self.done.ensureUnusedCapacity(self.gpa, self.running + 1);
        self.running += 1;
    }
    t.thread = std.Thread.spawn(.{}, work, .{ self, t }) catch blk: {
        // Without a thread, it runs now.
        work(self, t);
        break :blk null;
    };
}

/// Hands over a task finished elsewhere, as a system dialog's answer, for the UI thread to
/// land; from any thread.
pub fn post(self: *Tasks, t: *Task) void {
    self.hold();
    self.done.append(self.gpa, t) catch {};
    self.release();
    if (self.wake) |f| f();
}

/// The jobs done since the last call, for the UI thread to land; the caller owns the slice.
pub fn collect(self: *Tasks, out: *std.ArrayList(*Task)) error{OutOfMemory}!void {
    self.hold();
    defer self.release();
    try out.appendSlice(self.gpa, self.done.items);
    self.done.clearRetainingCapacity();
}

/// Waits for every job running to be done: for tests and snapshots.
pub fn finish(self: *Tasks) void {
    while (true) {
        self.hold();
        const busy = self.running;
        self.release();
        if (busy == 0) return;
        std.Thread.yield() catch {};
    }
}

pub fn drop(self: *Tasks, t: *Task) void {
    if (t.thread) |th| th.join();
    t.destroy(self.gpa, t.job);
    self.gpa.destroy(t);
}

fn work(self: *Tasks, t: *Task) void {
    // A full `Io`, which can run processes and wait with timeouts; the single-threaded one
    // has no allocator for them.
    var threaded: std.Io.Threaded = .init(self.gpa, .{});
    defer threaded.deinit();
    t.run(t.job, threaded.io());
    self.hold();
    // Room was made when it started.
    self.done.appendAssumeCapacity(t);
    self.running -= 1;
    self.release();
    if (self.wake) |f| f();
}

fn hold(self: *Tasks) void {
    while (!self.lock.tryLock()) std.atomic.spinLoopHint();
}

fn release(self: *Tasks) void {
    self.lock.unlock();
}
