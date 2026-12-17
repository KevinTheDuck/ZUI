//! The app's images, by where they come from. Asking for one the first time starts loading
//! it on a worker thread; it shows once it lands, when the windows lay out again around its
//! size. Each stays for as long as the app runs, so a file shown twice loads once.
//!
//! The worker allocates with the app's allocator, which must be safe to use from another
//! thread, as the standard general-purpose ones are.

const std = @import("std");
const core = @import("core");
const image = @import("image");

const Images = @This();

gpa: std.mem.Allocator,
slots: std.AutoHashMapUnmanaged(u64, *Slot) = .empty,
/// Guards `queue`, `done` and `working`, which the worker shares.
lock: std.atomic.Mutex = .unlocked,
/// Loads to make, first asked first, and those made; linked through their slots.
queue: List = .{},
done: List = .{},
working: bool = false,
worker: ?std.Thread = null,
/// Counts loads that landed: a window that saw fewer lays out again.
version: u64 = 0,
/// Called on the worker when a load lands, to wake the event loop.
wake: ?*const fn () void = null,
/// The views that showed images which have landed since they rendered, for the app to render
/// again.
woken: std.ArrayList(core.Id) = .empty,

/// Most a file may be.
pub const max_file = 256 << 20;

const Slot = struct {
    entry: image.Entry = .{},
    /// What it loads from; a path is the slot's own copy.
    source: image.Source,
    /// What the worker made of it, which `collect` hands to `entry`.
    made: ?*image.Image = null,
    failure: ?anyerror = null,
    next: ?*Slot = null,
    /// The views that showed it while it loaded.
    views: std.ArrayList(core.Id) = .empty,
};

const List = struct {
    head: ?*Slot = null,
    tail: ?*Slot = null,

    fn push(l: *List, s: *Slot) void {
        s.next = null;
        if (l.tail) |t| t.next = s else l.head = s;
        l.tail = s;
    }

    fn pop(l: *List) ?*Slot {
        const s = l.head orelse return null;
        l.head = s.next;
        if (l.head == null) l.tail = null;
        return s;
    }
};

/// The entry that stands for one there was no memory to ask for.
var out_of_memory: image.Entry = .{ .state = .failed, .failure = error.OutOfMemory };

pub fn init(gpa: std.mem.Allocator) Images {
    return .{ .gpa = gpa };
}

pub fn deinit(self: *Images) void {
    self.join();
    var it = self.slots.valueIterator();
    while (it.next()) |s| self.free(s.*);
    self.slots.deinit(self.gpa);
    self.woken.deinit(self.gpa);
}

fn free(self: *Images, s: *Slot) void {
    if (s.source != .image) if (s.entry.image) |im| @constCast(im).destroy(self.gpa);
    if (s.made) |im| im.destroy(self.gpa);
    if (s.source == .path) self.gpa.free(s.source.path);
    s.views.deinit(self.gpa);
    self.gpa.destroy(s);
}

/// The image from `source`, loading it if it is new.
pub fn get(self: *Images, source: image.Source) *const image.Entry {
    return self.getOrLoad(source) catch &out_of_memory;
}

/// As `get`, for `view`, which renders again when it lands.
pub fn getFor(self: *Images, source: image.Source, view: core.Id) *const image.Entry {
    const e = self.get(source);
    if (e.state != .loading) return e;
    const s: *Slot = @fieldParentPtr("entry", @constCast(e));
    for (s.views.items) |v| {
        if (v == view) break;
    } else s.views.append(self.gpa, view) catch {};
    return e;
}

fn getOrLoad(self: *Images, source: image.Source) error{OutOfMemory}!*const image.Entry {
    const key = source.key();
    if (self.slots.get(key)) |s| return &s.entry;
    try self.slots.ensureUnusedCapacity(self.gpa, 1);
    const s = try self.gpa.create(Slot);
    errdefer self.gpa.destroy(s);
    s.* = .{ .source = switch (source) {
        .path => |p| .{ .path = try self.gpa.dupe(u8, p) },
        else => source,
    } };
    errdefer if (s.source == .path) self.gpa.free(s.source.path);
    if (source == .image) {
        s.entry = .{ .state = .ready, .image = source.image };
        self.slots.putAssumeCapacityNoClobber(key, s);
        return &s.entry;
    }
    self.slots.putAssumeCapacityNoClobber(key, s);
    self.hold();
    self.queue.push(s);
    const start = !self.working;
    if (start) self.working = true;
    self.release();
    if (start) {
        if (self.worker) |t| t.join();
        self.worker = std.Thread.spawn(.{}, work, .{self}) catch null;
        // Without a thread, it loads now.
        if (self.worker == null) work(self);
    }
    return &s.entry;
}

/// Hands loads that landed to their entries; whether any did.
pub fn collect(self: *Images) bool {
    self.hold();
    var landed = self.done;
    self.done = .{};
    self.release();
    if (landed.head == null) return false;
    while (landed.pop()) |s| {
        for (s.views.items) |v| for (self.woken.items) |w| {
            if (w == v) break;
        } else self.woken.append(self.gpa, v) catch {};
        s.views.clearAndFree(self.gpa);
        if (s.made) |im| {
            s.entry = .{ .state = .ready, .image = im };
            s.made = null;
        } else s.entry = .{ .state = .failed, .failure = s.failure };
    }
    self.version +%= 1;
    return true;
}

/// Waits for every load asked for to land, and hands them over: for tests and snapshots.
pub fn finish(self: *Images) bool {
    self.join();
    return self.collect();
}

fn join(self: *Images) void {
    while (true) {
        self.hold();
        const busy = self.working;
        self.release();
        if (!busy) break;
        std.Thread.yield() catch {};
    }
    if (self.worker) |t| t.join();
    self.worker = null;
}

fn hold(self: *Images) void {
    while (!self.lock.tryLock()) std.atomic.spinLoopHint();
}

fn release(self: *Images) void {
    self.lock.unlock();
}

/// Loads what is queued until nothing is.
fn work(self: *Images) void {
    var threaded: std.Io.Threaded = .init_single_threaded;
    const io = threaded.io();
    while (true) {
        self.hold();
        const s = self.queue.pop() orelse {
            self.working = false;
            self.release();
            return;
        };
        self.release();
        if (load(self.gpa, io, s.source)) |im| s.made = im else |err| s.failure = err;
        self.hold();
        self.done.push(s);
        self.release();
        if (self.wake) |f| f();
    }
}

fn load(gpa: std.mem.Allocator, io: std.Io, source: image.Source) !*image.Image {
    return switch (source) {
        .path => |p| {
            const bytes = try std.Io.Dir.cwd().readFileAlloc(io, p, gpa, .limited(max_file));
            defer gpa.free(bytes);
            return image.Image.decode(gpa, bytes);
        },
        .bytes => |b| image.Image.decode(gpa, b),
        .image => unreachable,
    };
}

const testing = std.testing;

test "images load once on a thread, and a bad one fails with why" {
    var images: Images = .init(testing.allocator);
    defer images.deinit();
    var buf: std.Io.Writer.Allocating = .init(testing.allocator);
    defer buf.deinit();
    const px: [24]u8 = @splat(255);
    try core.png.writeRgba(&buf.writer, 3, 2, &px);

    const a = images.get(.{ .bytes = buf.written() });
    try testing.expectEqual(a, images.get(.{ .bytes = buf.written() }));
    const missing = images.get(.{ .path = "no/such/image.png" });
    const bad = images.get(.{ .bytes = "nope" });
    try testing.expect(images.finish());
    try testing.expectEqual(image.Entry.State.ready, a.state);
    try testing.expectEqual([2]f32{ 3, 2 }, a.size().?);
    try testing.expectEqual(image.Entry.State.failed, missing.state);
    try testing.expectEqual(@as(?anyerror, error.FileNotFound), missing.failure);
    try testing.expectEqual(@as(?anyerror, error.InvalidImage), bad.failure);
    try testing.expectEqual(@as(u64, 1), images.version);
    try testing.expect(!images.collect());

    // One the app made is ready at once, and stays the app's.
    const own = try image.Image.fromRgba(testing.allocator, 1, 1, &.{ 1, 2, 3, 255 }, .straight);
    defer own.destroy(testing.allocator);
    try testing.expectEqual(image.Entry.State.ready, images.get(.{ .image = own }).state);
}
