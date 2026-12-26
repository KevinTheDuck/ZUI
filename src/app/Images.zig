//! The app's images, by where they come from. Asking for one the first time starts loading
//! it on a worker thread; it shows once it lands, when the windows lay out again around its
//! size. A file shown twice loads once. Past `budget`, the pixels of those not drawn for a
//! while are let go, least recently drawn first; drawn again, one loads again, keeping its
//! size meanwhile.
//!
//! The worker allocates with the app's allocator, which must be safe to use from another
//! thread, as the standard general-purpose ones are. Without threads, as in a browser, images load
//! on the UI thread, one after each frame (`loadHere`).

const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const image = @import("image");

const Images = @This();

gpa: std.mem.Allocator,
slots: std.AutoHashMapUnmanaged(u64, *Slot) = .empty,
/// Stands for one there was no memory to ask for.
out_of_memory: image.Entry = .{ .state = .failed, .failure = error.OutOfMemory },
/// Guards `queue`, `done` and `working`, which the worker shares.
lock: std.atomic.Mutex = .unlocked,
/// Loads to make, first asked first, and those made; linked through their slots.
queue: List = .{},
done: List = .{},
working: bool = false,
worker: ?std.Thread = null,
/// Counts loads that landed: a window that saw fewer lays out again.
version: u64 = 0,
/// Called on the worker when a load lands, to wake the event loop; set from the UI thread.
wake: std.atomic.Value(?*const fn () void) = .init(null),
/// The views that showed images which have landed since they rendered, for the app to render
/// again.
woken: std.ArrayList(core.Id) = .empty,
/// How much memory decoded images may take before unused ones are let go.
budget: usize = 256 << 20,
/// How much they take: those the app loaded, not those it made and handed over.
held: usize = 0,
/// An image let go has loaded again since `collect` last said so: no view is known to show
/// it, so every one renders again.
reloaded: bool = false,

/// How long one goes undrawn before it may be let go.
pub const idle_ms = 2000;

/// Most a file may be.
pub const max_file = 256 << 20;

const Slot = struct {
    entry: image.Entry = .{},
    /// What it loads from; a path is the slot's own copy.
    source: image.Source,
    /// The copy of the app's bytes the worker decodes, while it does.
    bytes: ?[]u8 = null,
    /// What the worker made of it, which `collect` hands to `entry`.
    made: ?*image.Image = null,
    failure: ?anyerror = null,
    /// A hash of what it was decoded from: other content gets another atlas id.
    hash: u64 = 0,
    next: ?*Slot = null,
    /// The views that showed it while it loaded.
    views: std.ArrayList(core.Id) = .empty,
    /// Its atlas id once loaded, kept when it loads again so the GPU's copy still serves.
    id: ?u64 = null,
    id_hash: u64 = 0,
    /// Queued or loading on the worker.
    busy: bool = false,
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
    if (s.bytes) |b| self.gpa.free(b);
    s.views.deinit(self.gpa);
    self.gpa.destroy(s);
}

/// The image from `source`, loading it if it is new or was let go; asked for at `now_ms`.
pub fn get(self: *Images, source: image.Source, now_ms: i64) *const image.Entry {
    const e = self.getOrLoad(source) catch return &self.out_of_memory;
    e.touch(now_ms);
    return e;
}

/// As `get`, for `view`, which renders again when it lands.
pub fn getFor(self: *Images, source: image.Source, view: core.Id, now_ms: i64) *const image.Entry {
    const e = self.get(source, now_ms);
    if (e.state != .loading) return e;
    const s: *Slot = @fieldParentPtr("entry", @constCast(e));
    for (s.views.items) |v| {
        if (v == view) break;
    } else s.views.append(self.gpa, view) catch {};
    return e;
}

fn getOrLoad(self: *Images, source: image.Source) error{OutOfMemory}!*const image.Entry {
    const key = source.key();
    if (self.slots.get(key)) |s| {
        if (source == .image) show(s, source.image);
        return &s.entry;
    }
    try self.slots.ensureUnusedCapacity(self.gpa, 1);
    const s = try self.gpa.create(Slot);
    errdefer self.gpa.destroy(s);
    s.* = .{ .source = switch (source) {
        .path => |p| .{ .path = try self.gpa.dupe(u8, p) },
        else => source,
    } };
    errdefer if (s.source == .path) self.gpa.free(s.source.path);
    if (source == .image) {
        show(s, source.image);
        self.slots.putAssumeCapacityNoClobber(key, s);
        return &s.entry;
    }
    s.entry.reload = .{ .ctx = self, .f = reloadEntry };
    if (source == .bytes) s.bytes = try self.gpa.dupe(u8, source.bytes);
    self.slots.putAssumeCapacityNoClobber(key, s);
    self.enqueue(s);
    return &s.entry;
}

/// Points an entry at an image of the app's; another may have come to be where one was.
fn show(s: *Slot, im: *const image.Image) void {
    if (s.id != im.id) s.entry.started_ms = null;
    s.id = im.id;
    s.entry.state = .ready;
    s.entry.image = im;
    s.entry.natural = .{ @floatFromInt(im.width), @floatFromInt(im.height) };
}

fn reloadEntry(ctx: *anyopaque, e: *image.Entry) void {
    const self: *Images = @ptrCast(@alignCast(ctx));
    const s: *Slot = @fieldParentPtr("entry", e);
    if (s.busy) return;
    // Without the memory for it, the next draw asks again.
    if (s.source == .bytes) s.bytes = self.gpa.dupe(u8, s.source.bytes) catch return;
    self.enqueue(s);
}

fn enqueue(self: *Images, s: *Slot) void {
    s.busy = true;
    self.hold();
    self.queue.push(s);
    if (builtin.single_threaded) {
        self.release();
        return self.wakeLoop();
    }
    const start = !self.working;
    if (start) self.working = true;
    self.release();
    if (start) {
        if (self.worker) |t| t.join();
        self.worker = std.Thread.spawn(.{}, work, .{self}) catch null;
        // Without a thread, it loads now.
        if (self.worker == null) work(self);
    }
}

/// Lets go of the pixels of images undrawn since `now_ms - idle_ms`, least recently drawn
/// first, until they take no more than `budget`.
pub fn trim(self: *Images, now_ms: i64) void {
    while (self.held > self.budget) {
        var oldest: ?*Slot = null;
        var it = self.slots.valueIterator();
        while (it.next()) |p| {
            const s = p.*;
            if (s.source == .image or s.entry.state != .ready or s.entry.used_ms > now_ms - idle_ms) continue;
            if (oldest == null or s.entry.used_ms < oldest.?.entry.used_ms) oldest = s;
        }
        const s = oldest orelse return;
        const im: *image.Image = @constCast(s.entry.image.?);
        self.held -|= im.memory();
        im.destroy(self.gpa);
        s.entry.image = null;
        s.entry.state = .loading;
    }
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
        if (s.id != null and s.views.items.len == 0) self.reloaded = true;
        s.views.clearAndFree(self.gpa);
        s.busy = false;
        if (s.bytes) |b| self.gpa.free(b);
        s.bytes = null;
        if (s.made) |im| {
            if (s.id != null and s.id_hash == s.hash) im.id = s.id.? else s.id = im.id;
            s.id_hash = s.hash;
            s.entry.state = .ready;
            s.entry.image = im;
            s.entry.natural = .{ @floatFromInt(im.width), @floatFromInt(im.height) };
            self.held += im.memory();
            s.made = null;
        } else {
            s.entry.state = .failed;
            s.entry.failure = s.failure;
        }
    }
    self.version +%= 1;
    return true;
}

/// Waits for every load asked for to land, and hands them over: for tests and snapshots.
pub fn finish(self: *Images) bool {
    self.join();
    return self.collect();
}

/// Loads the image that has waited longest on this thread, for want of others; whether one did.
pub fn loadHere(self: *Images) bool {
    var threaded: std.Io.Threaded = .init_single_threaded;
    self.loadOne(threaded.io(), self.queue.pop() orelse return false);
    return true;
}

fn join(self: *Images) void {
    if (builtin.single_threaded) {
        while (self.loadHere()) {}
        return;
    }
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
        self.loadOne(io, s);
    }
}

fn loadOne(self: *Images, io: std.Io, s: *Slot) void {
    if (load(self.gpa, io, s)) |im| s.made = im else |err| s.failure = err;
    self.hold();
    self.done.push(s);
    self.release();
    self.wakeLoop();
}

fn wakeLoop(self: *Images) void {
    if (self.wake.load(.acquire)) |f| f();
}

fn load(gpa: std.mem.Allocator, io: std.Io, s: *Slot) !*image.Image {
    return switch (s.source) {
        .path => |p| {
            const bytes = try std.Io.Dir.cwd().readFileAlloc(io, p, gpa, .limited(max_file));
            defer gpa.free(bytes);
            s.hash = std.hash.Wyhash.hash(0, bytes);
            return image.Image.decode(gpa, bytes);
        },
        .bytes => image.Image.decode(gpa, s.bytes.?),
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

    const a = images.get(.{ .bytes = buf.written() }, 0);
    try testing.expectEqual(a, images.get(.{ .bytes = buf.written() }, 0));
    const missing = images.get(.{ .path = "no/such/image.png" }, 0);
    const bad = images.get(.{ .bytes = "nope" }, 0);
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
    try testing.expectEqual(image.Entry.State.ready, images.get(.{ .image = own }, 0).state);
}

test "past the budget, images undrawn for a while are let go, and load again when drawn" {
    const core_ = @import("core");
    var images: Images = .init(testing.allocator);
    defer images.deinit();
    var bufs: [3]std.Io.Writer.Allocating = undefined;
    for (&bufs, 0..) |*b, i| {
        b.* = .init(testing.allocator);
        var px: [16 * 16 * 4]u8 = undefined;
        @memset(&px, @intCast(i * 60));
        try core_.png.writeRgba(&b.writer, 16, 16, &px);
    }
    defer for (&bufs) |*b| b.deinit();
    const a = images.get(.{ .bytes = bufs[0].written() }, 0);
    const b = images.get(.{ .bytes = bufs[1].written() }, 0);
    _ = images.finish();
    const each = a.image.?.memory();
    try testing.expectEqual(2 * each, images.held);
    const id = a.image.?.id;
    // Over budget with one: the one drawn longest ago goes, keeping its size.
    images.budget = each;
    a.touch(500);
    b.touch(1000);
    images.trim(1500);
    try testing.expectEqual(image.Entry.State.ready, a.state);
    images.trim(3000);
    try testing.expectEqual(image.Entry.State.loading, a.state);
    try testing.expectEqual(image.Entry.State.ready, b.state);
    try testing.expectEqual([2]f32{ 16, 16 }, a.size().?);
    try testing.expectEqual(each, images.held);
    // Drawn again, it loads again, under the same id.
    a.touch(3100);
    _ = images.finish();
    try testing.expectEqual(image.Entry.State.ready, a.state);
    try testing.expectEqual(id, a.image.?.id);
    try testing.expect(images.reloaded);
    // A third goes over again: b goes, as a was drawn just now.
    a.touch(5900);
    _ = images.get(.{ .bytes = bufs[2].written() }, 6000);
    _ = images.finish();
    images.trim(6000);
    try testing.expectEqual(image.Entry.State.loading, b.state);
    try testing.expectEqual(image.Entry.State.ready, a.state);
}

test "a file that changed while let go shows its new content, and bytes may be freed or reused" {
    const gpa = testing.allocator;
    const io = testing.io;
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    const encode = struct {
        fn f(shade: u8) !std.Io.Writer.Allocating {
            var out: std.Io.Writer.Allocating = .init(gpa);
            errdefer out.deinit();
            const px: [16]u8 = @splat(shade);
            try core.png.writeRgba(&out.writer, 2, 2, &px);
            return out;
        }
    }.f;
    var one = try encode(10);
    defer one.deinit();
    var two = try encode(200);
    defer two.deinit();
    try tmp.dir.writeFile(io, .{ .sub_path = "a.png", .data = one.written() });
    const path = try std.fmt.allocPrint(gpa, ".zig-cache/tmp/{s}/a.png", .{&tmp.sub_path});
    defer gpa.free(path);

    var images: Images = .init(gpa);
    defer images.deinit();
    const e = images.get(.{ .path = path }, 0);
    _ = images.finish();
    const id = e.image.?.id;
    images.budget = 0;
    images.trim(5000);
    e.touch(5000);
    _ = images.finish();
    try testing.expectEqual(id, e.image.?.id);
    images.trim(10000);
    try tmp.dir.writeFile(io, .{ .sub_path = "a.png", .data = two.written() });
    e.touch(10000);
    _ = images.finish();
    try testing.expect(id != e.image.?.id);

    // The app's buffer is its own again at once, and other bytes in it are another image.
    const buf = try gpa.dupe(u8, one.written());
    defer gpa.free(buf);
    const a = images.get(.{ .bytes = buf }, 0);
    @memset(buf, 0);
    _ = images.finish();
    try testing.expectEqual(image.Entry.State.ready, a.state);
    try testing.expect(a != images.get(.{ .bytes = buf }, 0));
}
