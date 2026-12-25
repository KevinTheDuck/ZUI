//! Drags out of a window on Windows, by OLE. Its drag does not return before it is over, so each
//! runs on a thread of its own, sharing the pointer with the window's, and the app goes on.

const std = @import("std");
const c = @import("sdl3");
const DragOut = @import("core").event.DragOut;

const Windows = @This();

const Handle = *opaque {};
const Memory = *anyopaque;
const Method = *const anyopaque;
/// An object of COM's, by an interface's table of methods.
const Object = extern struct { table: [*]const Method };
const Guid = extern struct { a: u32, b: u16 = 0, c: u16 = 0, d: [8]u8 = .{ 0xc0, 0, 0, 0, 0, 0, 0, 0x46 } };

const id_unknown: Guid = .{ .a = 0 };
const id_data_object: Guid = .{ .a = 0x10e };
const id_drop_source: Guid = .{ .a = 0x121 };
const id_async: Guid = .{ .a = 0x3d8b0590, .b = 0xf691, .c = 0x11d2, .d = .{ 0x8e, 0xa9, 0x00, 0x60, 0x97, 0xdf, 0x5b, 0xd4 } };

const Format = extern struct { kind: u16, device: ?*anyopaque = null, aspect: u32 = 1, index: i32 = -1, medium: u32 = in_memory };
const Medium = extern struct { kind: u32 = in_memory, memory: Memory, owner: ?*Object = null };
const in_memory = 1;
const as_text = 13;
const as_files = 15;

/// Before the paths of dropped files.
const FilesHeader = extern struct { paths_at: u32 = @sizeOf(FilesHeader), x: i32 = 0, y: i32 = 0, outside: i32 = 0, wide: i32 = 1 };

const ok = 0;
const no_interface: i32 = @bitCast(@as(u32, 0x80004002));
const said_drop = 0x40100;
const said_cancel = 0x40101;
const usual_cursors = 0x40102;
const effect_copy = 1;
const capture_changed = 0x215;

extern "ole32" fn OleInitialize(?*anyopaque) callconv(.winapi) i32;
extern "ole32" fn OleUninitialize() callconv(.winapi) void;
extern "ole32" fn DoDragDrop(*Object, *const Object, u32, *u32) callconv(.winapi) i32;
extern "shell32" fn SHCreateDataObject(?*anyopaque, u32, ?*anyopaque, ?*Object, *const Guid, *?*Object) callconv(.winapi) i32;
extern "user32" fn AttachThreadInput(u32, u32, i32) callconv(.winapi) i32;
extern "user32" fn GetAsyncKeyState(i32) callconv(.winapi) i16;
extern "user32" fn GetSystemMetrics(i32) callconv(.winapi) i32;
extern "user32" fn PostMessageW(Handle, u32, usize, isize) callconv(.winapi) i32;
extern "kernel32" fn GetCurrentThreadId() callconv(.winapi) u32;
extern "kernel32" fn GetFullPathNameW([*:0]const u16, u32, ?[*]u16, ?*anyopaque) callconv(.winapi) u32;
extern "kernel32" fn GlobalAlloc(u32, usize) callconv(.winapi) ?Memory;
extern "kernel32" fn GlobalFree(Memory) callconv(.winapi) ?Memory;

gpa: std.mem.Allocator,
drag: ?*Drag = null,
window: Handle = undefined,

const Drag = struct {
    /// Used on both threads.
    gpa: std.mem.Allocator,
    source: Object = .{ .table = &source_methods },
    /// The drag's thread, and the app until it lets go.
    holders: std.atomic.Value(u8) = .init(2),
    cancelled: std.atomic.Value(bool) = .init(false),
    end: std.atomic.Value(End) = .init(.none),
    files: ?Memory,
    text: ?Memory,
    /// The window's thread.
    app: u32,

    const End = enum(u8) { none, dropped, not_dropped };

    fn release(d: *Drag) void {
        if (d.holders.fetchSub(1, .acq_rel) != 1) return;
        d.free();
    }

    fn free(d: *Drag) void {
        if (d.files) |m| _ = GlobalFree(m);
        if (d.text) |m| _ = GlobalFree(m);
        d.gpa.destroy(d);
    }
};

/// `gpa` is used on other threads too.
pub fn init(gpa: std.mem.Allocator) ?*Windows {
    const self = gpa.create(Windows) catch return null;
    self.* = .{ .gpa = gpa };
    return self;
}

pub fn deinit(self: *Windows) void {
    self.end();
    self.gpa.destroy(self);
}

/// Hands the press under way to other apps as a drag of `out`; false when it cannot.
pub fn start(self: *Windows, window: *c.SDL_Window, out: DragOut) bool {
    self.end();
    const ptr = c.SDL_GetPointerProperty(c.SDL_GetWindowProperties(window), c.SDL_PROP_WINDOW_WIN32_HWND_POINTER, null) orelse return false;
    const d = self.gpa.create(Drag) catch return false;
    d.* = .{ .gpa = self.gpa, .files = null, .text = null, .app = GetCurrentThreadId() };
    if (!fill(d, out)) {
        d.free();
        return false;
    }
    // The drag captures the pointer, which SDL would take back.
    _ = c.SDL_SetHint(c.SDL_HINT_MOUSE_AUTO_CAPTURE, "0");
    const thread = std.Thread.spawn(.{}, run, .{d}) catch {
        _ = c.SDL_ResetHint(c.SDL_HINT_MOUSE_AUTO_CAPTURE);
        d.free();
        return false;
    };
    thread.detach();
    self.window = @ptrCast(ptr);
    self.drag = d;
    return true;
}

/// Whether the drag that is out has ended: null while it has not, or there is none, else
/// whether something took it.
pub fn done(self: *Windows) ?bool {
    const d = self.drag orelse return null;
    return switch (d.end.load(.acquire)) {
        .none => null,
        .dropped => true,
        .not_dropped => false,
    };
}

/// Ends the drag that is out, if one is; nothing is dropped.
pub fn end(self: *Windows) void {
    const d = self.drag orelse return;
    self.drag = null;
    d.cancelled.store(true, .release);
    d.release();
    _ = c.SDL_ResetHint(c.SDL_HINT_MOUSE_AUTO_CAPTURE);
    // The button was let go unseen by SDL, which looks again when told this.
    _ = PostMessageW(self.window, capture_changed, 0, 0);
}

fn fill(d: *Drag, out: DragOut) bool {
    if (out.files.len > 0) d.files = keep(d.gpa, filesOf(d.gpa, out.files) catch return false) orelse return false;
    if (out.text.len > 0) d.text = keep(d.gpa, textOf(d.gpa, out.text) catch return false) orelse return false;
    return d.files != null or d.text != null;
}

/// Moves `bytes` to memory the system can own.
fn keep(gpa: std.mem.Allocator, bytes: []align(2) u8) ?Memory {
    defer gpa.free(bytes);
    const m = GlobalAlloc(0, bytes.len) orelse return null;
    @memcpy(@as([*]u8, @ptrCast(m)), bytes);
    return m;
}

fn run(d: *Drag) void {
    const dropped = carry(d);
    d.end.store(if (dropped) .dropped else .not_dropped, .release);
    d.release();
    var e = std.mem.zeroes(c.SDL_Event);
    e.type = c.SDL_EVENT_USER;
    _ = c.SDL_PushEvent(&e);
}

/// Drags until the button is let go, or it is cancelled; whether something took it.
fn carry(d: *Drag) bool {
    if (OleInitialize(null) < 0) return false;
    defer OleUninitialize();
    const me = GetCurrentThreadId();
    // The window has the press, and the pointer.
    if (AttachThreadInput(me, d.app, 1) == 0) return false;
    defer _ = AttachThreadInput(me, d.app, 0);
    var made: ?*Object = null;
    if (SHCreateDataObject(null, 0, null, null, &id_data_object, &made) < 0) return false;
    const data = made orelse return false;
    defer _ = method(data, 2, fn (*Object) callconv(.winapi) u32)(data);
    // Explorer is to copy before the drag is over: the thread is gone after.
    var other: ?*Object = null;
    if (method(data, 0, fn (*Object, *const Guid, *?*Object) callconv(.winapi) i32)(data, &id_async, &other) >= 0) if (other) |o| {
        _ = method(o, 3, fn (*Object, i32) callconv(.winapi) i32)(o, 0);
        _ = method(o, 2, fn (*Object) callconv(.winapi) u32)(o);
    };
    if (!give(data, as_files, &d.files) or !give(data, as_text, &d.text)) return false;
    var effect: u32 = 0;
    return DoDragDrop(data, &d.source, effect_copy, &effect) == said_drop and effect != 0;
}

fn method(o: *Object, comptime n: usize, comptime F: type) *const F {
    return @ptrCast(o.table[n]);
}

fn give(data: *Object, kind: u16, memory: *?Memory) bool {
    const m = memory.* orelse return true;
    const set = method(data, 7, fn (*Object, *const Format, *const Medium, i32) callconv(.winapi) i32);
    if (set(data, &.{ .kind = kind }, &.{ .memory = m }, 1) < 0) return false;
    // It has it now.
    memory.* = null;
    return true;
}

/// `IDropSource`. It is part of the drag, which outlasts what the system does with it.
const source_methods = [_]Method{ &query, &hold, &hold, &goesOn, &feedback };

fn query(s: *Object, id: *const Guid, into: *?*Object) callconv(.winapi) i32 {
    const same = std.meta.eql(id.*, id_unknown) or std.meta.eql(id.*, id_drop_source);
    into.* = if (same) s else null;
    return if (same) ok else no_interface;
}

fn hold(_: *Object) callconv(.winapi) u32 {
    return 1;
}

fn goesOn(s: *Object, escaped: i32, _: u32) callconv(.winapi) i32 {
    const d: *Drag = @fieldParentPtr("source", s);
    if (escaped != 0 or d.cancelled.load(.acquire)) return said_cancel;
    // The buttons OLE names are those of messages, of which this thread has seen no press.
    const left: i32 = if (GetSystemMetrics(23) != 0) 2 else 1;
    return if (GetAsyncKeyState(left) < 0) ok else said_drop;
}

fn feedback(_: *Object, _: u32) callconv(.winapi) i32 {
    return usual_cursors;
}

/// `paths` as `CF_HDROP` has them: after a header, each ended by a zero, and a zero after all.
fn filesOf(gpa: std.mem.Allocator, paths: []const []const u8) error{ OutOfMemory, InvalidUtf8 }![]align(2) u8 {
    var s: std.ArrayListAligned(u8, .@"2") = .empty;
    errdefer s.deinit(gpa);
    try s.appendSlice(gpa, std.mem.asBytes(&FilesHeader{}));
    for (paths) |path| {
        const wide = try std.unicode.utf8ToUtf16LeAllocZ(gpa, path);
        defer gpa.free(wide);
        // From the root, with the system's own slashes.
        const n = GetFullPathNameW(wide, 0, null, null);
        const full = try gpa.alloc(u16, n);
        defer gpa.free(full);
        const len = GetFullPathNameW(wide, n, full.ptr, null);
        if (len == 0 or len >= n) continue;
        try s.appendSlice(gpa, std.mem.sliceAsBytes(full[0 .. len + 1]));
    }
    try s.appendSlice(gpa, &.{ 0, 0 });
    return s.toOwnedSlice(gpa);
}

/// `text` as `CF_UNICODETEXT` has it: lines end in CRLF, and a zero after all.
fn textOf(gpa: std.mem.Allocator, text: []const u8) error{ OutOfMemory, InvalidUtf8 }![]align(2) u8 {
    var s: std.ArrayList(u8) = .empty;
    defer s.deinit(gpa);
    for (text, 0..) |ch, i| {
        if (ch == '\n' and (i == 0 or text[i - 1] != '\r')) try s.append(gpa, '\r');
        try s.append(gpa, ch);
    }
    const wide = try std.unicode.utf8ToUtf16LeAllocZ(gpa, s.items);
    defer gpa.free(wide);
    const out = try gpa.alignedAlloc(u8, .@"2", (wide.len + 1) * 2);
    @memcpy(out, std.mem.sliceAsBytes(wide[0 .. wide.len + 1]));
    return out;
}

test "files are given by full paths, and text with the system's line ends" {
    const gpa = std.testing.allocator;
    const bytes = try filesOf(gpa, &.{ "C:/a b/é.txt", "D:\\x\\..\\y" });
    defer gpa.free(bytes);
    const paths: []const u16 = @alignCast(std.mem.bytesAsSlice(u16, bytes[@sizeOf(FilesHeader)..]));
    try std.testing.expectEqualSlices(u16, std.unicode.utf8ToUtf16LeStringLiteral("C:\\a b\\é.txt\x00D:\\y\x00\x00"), paths);
    const text = try textOf(gpa, "é\nb\r\nc");
    defer gpa.free(text);
    try std.testing.expectEqualSlices(u16, std.unicode.utf8ToUtf16LeStringLiteral("é\r\nb\r\nc\x00"), @alignCast(std.mem.bytesAsSlice(u16, text)));
}
