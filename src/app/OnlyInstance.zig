//! Restricts an app to one running instance. Later instances pass their arguments to the first one
//! and exit.
//!
//!   const only = try zui.OnlyInstance.claim(gpa, init.io, "com.example.notes", args) orelse return;
//!   defer only.release();
//!   ...
//!   only.onOpen(app, view, Notes.open); // fn open(self: *Notes, cx: *EventCx, from: Opened) void
//!
//! The first instance holds a lock on a file, which is released if the process crashes. Arguments
//! are passed over a local socket, or a window message on Windows.

const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const platform = @import("platform");
const App = @import("App.zig");
const Window = @import("Window.zig");

const OnlyInstance = @This();
const net = std.Io.net;
const Handover = platform.Handover;
const windows = builtin.os.tag == .windows;

/// The arguments of a later instance.
pub const Opened = struct {
    args: []const []const u8,
    /// The working directory of the later instance, for resolving relative paths in `args`.
    cwd: []const u8,
};

const longest = 1 << 20;
/// How long a second copy tries to reach a first that is still starting.
const patience_ms = 3000;

gpa: std.mem.Allocator,
io: std.Io,
lock: std.Io.File,
/// Null when the system has no such sockets: later copies just end.
server: ?net.Server = null,
handover: if (windows) Handover else void = if (windows) undefined else {},
receiver: if (windows) Handover.Receiver else void = if (windows) undefined else {},
socket_path: []u8,
listening: ?std.Io.Future(void) = null,
mutex: std.Io.Mutex = .init,
/// Messages waiting for the loop, oldest first.
waiting: std.ArrayList([]u8) = .empty,
app: ?*App = null,
view: core.Id = .none,
call: ?*const fn (app: *App, view: core.Id, cx: *App.EventCx, from: Opened) void = null,

/// Claims the app `id`. Returns null if another instance is running, after passing `args` to it.
pub fn claim(gpa: std.mem.Allocator, io: std.Io, id: [:0]const u8, args: []const []const u8) !?*OnlyInstance {
    const dir = try platform.Platform.runtimeDir(gpa, id) orelse return error.NoFolder;
    defer gpa.free(dir);
    return claimIn(gpa, io, dir, id, args);
}

/// `dir` ends with a separator.
fn claimIn(gpa: std.mem.Allocator, io: std.Io, dir: []const u8, id: []const u8, args: []const []const u8) !?*OnlyInstance {
    const lock_path = try std.fmt.allocPrint(gpa, "{s}{s}.lock", .{ dir, id });
    defer gpa.free(lock_path);
    const socket_path = try std.fmt.allocPrint(gpa, "{s}{s}.sock", .{ dir, id });
    errdefer gpa.free(socket_path);
    const lock = std.Io.Dir.createFileAbsolute(io, lock_path, .{ .truncate = false, .lock = .exclusive, .lock_nonblocking = true }) catch |err| switch (err) {
        error.WouldBlock => {
            try send(gpa, io, socket_path, args);
            gpa.free(socket_path);
            return null;
        },
        else => return err,
    };
    errdefer lock.close(io);
    const self = try gpa.create(OnlyInstance);
    errdefer gpa.destroy(self);
    if (windows) {
        self.* = .{ .gpa = gpa, .io = io, .lock = lock, .socket_path = socket_path, .receiver = .{ .ctx = self, .take = took } };
        self.handover = try Handover.open(gpa, socket_path, &self.receiver);
        return self;
    }
    // Of a copy that did not get to remove it.
    std.Io.Dir.deleteFileAbsolute(io, socket_path) catch {};
    const at: net.UnixAddress = try .init(socket_path);
    self.* = .{ .gpa = gpa, .io = io, .lock = lock, .socket_path = socket_path, .server = at.listen(io, .{}) catch |err| switch (err) {
        error.AddressFamilyUnsupported => null,
        else => return err,
    } };
    errdefer if (self.server) |*s| s.deinit(io);
    if (self.server != null) self.listening = try io.concurrent(listen, .{self});
    return self;
}

pub fn release(self: *OnlyInstance) void {
    if (self.app) |app| app.only = null;
    if (windows) self.handover.close();
    if (self.listening) |*l| l.cancel(self.io);
    if (self.server) |*s| s.deinit(self.io);
    std.Io.Dir.deleteFileAbsolute(self.io, self.socket_path) catch {};
    self.lock.close(self.io);
    for (self.waiting.items) |m| self.gpa.free(m);
    self.waiting.deinit(self.gpa);
    self.gpa.free(self.socket_path);
    self.gpa.destroy(self);
}

/// Calls `f` on the main thread with `view` when another instance is started. The window of the
/// view is brought to the front first. Instances that were started before this call are also
/// reported.
pub fn onOpen(self: *OnlyInstance, app: *App, view: anytype, comptime f: anytype) void {
    const V = @TypeOf(view);
    self.app = app;
    app.only = self;
    self.view = view.id;
    self.call = struct {
        fn call(a: *App, id: core.Id, cx: *App.EventCx, from: Opened) void {
            const v: V = .{ .id = id };
            if (v.get(a)) |state| f(state, cx, from);
        }
    }.call;
}

/// Hands over what came since the last time, for the event loop; `window` shows the view.
pub fn land(self: *OnlyInstance, window: ?*Window) error{OutOfMemory}!void {
    const app = self.app orelse return;
    while (self.next()) |message| {
        defer self.gpa.free(message);
        var parts: std.ArrayList([]const u8) = .empty;
        defer parts.deinit(self.gpa);
        if (!try split(self.gpa, message, &parts)) continue;
        app.busy += 1;
        defer app.rest();
        var cx: App.EventCx = .{ .app = app, .graph = &app.graph, .window = window, .view = self.view };
        self.call.?(app, self.view, &cx, .{ .cwd = parts.items[0], .args = parts.items[1..] });
        app.wantFrame();
    }
}

pub fn pending(self: *OnlyInstance) bool {
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    return self.waiting.items.len > 0;
}

fn next(self: *OnlyInstance) ?[]u8 {
    self.mutex.lockUncancelable(self.io);
    defer self.mutex.unlock(self.io);
    return if (self.waiting.items.len == 0) null else self.waiting.orderedRemove(0);
}

fn listen(self: *OnlyInstance) void {
    while (true) {
        const stream = self.server.?.accept(self.io) catch |err| switch (err) {
            error.Canceled, error.SocketNotListening => return,
            else => {
                // Out of handles or memory for now.
                self.io.sleep(.fromMilliseconds(100), .awake) catch return;
                continue;
            },
        };
        defer stream.close(self.io);
        var buf: [4096]u8 = undefined;
        var r = stream.reader(self.io, &buf);
        const message = r.interface.allocRemaining(self.gpa, .limited(longest)) catch {
            if (r.err) |e| if (e == error.Canceled) return;
            continue;
        };
        self.keep(message);
    }
}

fn took(ctx: *anyopaque, bytes: []const u8) void {
    const self: *OnlyInstance = @ptrCast(@alignCast(ctx));
    if (bytes.len > longest) return;
    self.keep(self.gpa.dupe(u8, bytes) catch return);
}

/// Leaves `message` for the loop, which frees it.
fn keep(self: *OnlyInstance, message: []u8) void {
    {
        self.mutex.lockUncancelable(self.io);
        defer self.mutex.unlock(self.io);
        self.waiting.append(self.gpa, message) catch return self.gpa.free(message);
    }
    platform.Platform.wake();
}

/// Gives the first copy the folder this one is in and its arguments, each after its length.
fn send(gpa: std.mem.Allocator, io: std.Io, socket_path: []const u8, args: []const []const u8) !void {
    const cwd = std.process.currentPathAlloc(io, gpa) catch null;
    defer if (cwd) |p| gpa.free(p);
    var waited: i64 = 0;
    if (windows) {
        var message: std.Io.Writer.Allocating = .init(gpa);
        defer message.deinit();
        try write(&message.writer, cwd orelse "", args);
        while (!try Handover.send(gpa, socket_path, message.written())) : (waited += 50) {
            if (waited >= patience_ms) return error.FileNotFound;
            try io.sleep(.fromMilliseconds(50), .awake);
        }
        return;
    }
    if (!net.has_unix_sockets) return;
    const at: net.UnixAddress = try .init(socket_path);
    const stream = while (true) : (waited += 50) {
        break at.connect(io) catch |err| switch (err) {
            // It has the lock and does not listen yet.
            error.FileNotFound, error.ConnectionRefused => if (waited < patience_ms) {
                try io.sleep(.fromMilliseconds(50), .awake);
                continue;
            } else return err,
            else => return err,
        };
    };
    defer stream.close(io);
    var buf: [4096]u8 = undefined;
    var w = stream.writer(io, &buf);
    try write(&w.interface, cwd orelse "", args);
    try w.interface.flush();
}

fn write(w: *std.Io.Writer, cwd: []const u8, args: []const []const u8) !void {
    try part(w, cwd);
    for (args) |a| try part(w, a);
}

fn part(w: *std.Io.Writer, bytes: []const u8) !void {
    try w.writeInt(u32, @intCast(bytes.len), .little);
    try w.writeAll(bytes);
}

/// Whether `message` was whole, with the folder at least.
fn split(gpa: std.mem.Allocator, message: []const u8, out: *std.ArrayList([]const u8)) error{OutOfMemory}!bool {
    var left = message;
    while (left.len > 0) {
        if (left.len < 4) return false;
        const n = std.mem.readInt(u32, left[0..4], .little);
        if (n > left.len - 4) return false;
        try out.append(gpa, left[4..][0..n]);
        left = left[4 + n ..];
    }
    return out.items.len > 0;
}

test "a second copy hands the first its arguments, and a crashed one leaves nothing in the way" {
    if (!windows and !net.has_unix_sockets) return error.SkipZigTest;
    const testing = std.testing;
    const gpa = testing.allocator;
    const Notes = struct {
        opened: std.ArrayList(u8) = .empty,

        fn open(self: *@This(), _: *App.EventCx, from: Opened) void {
            std.debug.assert(std.fs.path.isAbsolute(from.cwd));
            for (from.args) |a| self.opened.print(testing.allocator, "[{s}]", .{a}) catch unreachable;
        }

        pub fn deinit(self: *@This(), _: anytype) void {
            self.opened.deinit(testing.allocator);
        }

        pub fn render(_: *@This(), cx: *App.RenderCx) *@import("element").Element {
            return @import("element").ui.div(cx, .{});
        }
    };
    var tmp = testing.tmpDir(.{});
    defer tmp.cleanup();
    // What a crash leaves: files nobody holds.
    for ([_][]const u8{ "notes.lock", "notes.sock" }) |name| try tmp.dir.writeFile(testing.io, .{ .sub_path = name, .data = "" });
    const real = try tmp.dir.realPathFileAlloc(testing.io, ".", gpa);
    defer gpa.free(real);
    const dir = try std.fmt.allocPrint(gpa, "{s}{c}", .{ real, std.fs.path.sep });
    defer gpa.free(dir);
    const first = claimIn(gpa, testing.io, dir, "notes", &.{"unused"}) catch |err| switch (err) {
        // A checkout deeper than a socket's path may be.
        error.NameTooLong => return error.SkipZigTest,
        else => return err,
    } orelse return error.TestUnexpectedResult;
    {
        defer first.release();
        try testing.expectEqual(@as(?*OnlyInstance, null), try claimIn(gpa, testing.io, dir, "notes", &.{ "a b.txt", "" }));
        try testing.expectEqual(@as(?*OnlyInstance, null), try claimIn(gpa, testing.io, dir, "notes", &.{"ü"}));
        const app = try App.create(gpa, .{});
        defer app.destroy();
        const view = try app.view(Notes, .{});
        first.onOpen(app, view, Notes.open);
        for (0..200) |_| {
            try first.land(null);
            if (view.get(app).?.opened.items.len >= 15) break;
            try testing.io.sleep(.fromMilliseconds(10), .awake);
        }
        try testing.expectEqualStrings("[a b.txt][][ü]", view.get(app).?.opened.items);
    }
    const again = (try claimIn(gpa, testing.io, dir, "notes", &.{})).?;
    again.release();
}

test "a message cut short is refused" {
    const gpa = std.testing.allocator;
    var parts: std.ArrayList([]const u8) = .empty;
    defer parts.deinit(gpa);
    for ([_][]const u8{ "", "\x01", "\x01\x00\x00\x00", "\xff\xff\xff\xffabc", "\x01\x00\x00\x00ab" }) |bad| {
        parts.clearRetainingCapacity();
        try std.testing.expect(!try split(gpa, bad, &parts));
    }
}
