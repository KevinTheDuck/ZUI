//! Shows the app's windows to screen readers through UI Automation. The system asks a window for
//! its elements with a message, and asks each of them the rest by calling it on this thread, as
//! the event loop takes messages. Until a window is asked, there is no tree to build.

const std = @import("std");
const platform = @import("platform");
const input = @import("input");
const Tree = @import("../../Tree.zig");
const readers = @import("../../Readers.zig");
const Place = readers.Place;
const Source = readers.Source;
const com = @import("com.zig");
const changes = @import("changes.zig");
const Element = @import("Element.zig");

const Bridge = @This();
const Allocator = std.mem.Allocator;

const get_object = 0x3d;
/// UiaRootObjectId.
const root_object = -25;
/// GWLP_WNDPROC.
const proc_index = -4;
const prop = std.unicode.utf8ToUtf16LeStringLiteral("ZuiReaders");

gpa: Allocator,
source: Source,
/// What elements the system still holds reach the app through.
link: *Link,
windows: std.ArrayList(*Window) = .empty,
requests: std.ArrayList(Request) = .empty,
/// Something has asked for a window.
asked: bool = false,
/// Trees are not taken while readers are told of the last.
telling: bool = false,

pub const Window = struct {
    id: u32,
    app: *Bridge,
    handle: ?com.Handle = null,
    /// What handled its messages before.
    before: ?com.Proc = null,
    tree: Tree,
    /// To be filled before `changed`.
    next: Tree,
    place: Place = .{},
    active: bool = false,
    /// Not shown yet.
    fresh: bool = true,
    /// Its tree is kept as the window is, and readers are told of each change.
    heard: bool = false,
};

pub const Request = struct { window: u32, node: u64, what: input.Act };

pub const Link = struct {
    app: ?*Bridge,
    refs: std.atomic.Value(u32) = .init(1),

    pub fn release(l: *Link) void {
        if (l.refs.fetchSub(1, .acq_rel) == 1) com.gpa.destroy(l);
    }
};

pub fn open(gpa: Allocator, _: []const u8, source: Source) error{OutOfMemory}!Bridge {
    const link = try com.gpa.create(Link);
    link.* = .{ .app = null };
    return .{ .gpa = gpa, .source = source, .link = link };
}

pub fn deinit(self: *Bridge) void {
    self.link.app = null;
    self.link.release();
    while (self.windows.pop()) |w| self.drop(w);
    self.windows.deinit(self.gpa);
    while (self.take()) |r| self.done(r);
    self.requests.deinit(self.gpa);
}

/// Whether anything hears what changes.
pub fn on(self: *Bridge) bool {
    if (self.asked and com.UiaClientsAreListening() != 0) return true;
    for (self.windows.items) |w| w.heard = false;
    return false;
}

pub fn opened(self: *Bridge, id: u32, handle: ?*anyopaque) error{OutOfMemory}!void {
    const w = try self.window(id);
    const h = handle orelse return;
    w.handle = h;
    if (com.SetPropW(h, prop, w) == 0) return;
    const before = com.SetWindowLongPtrW(h, proc_index, @bitCast(@intFromPtr(&heard)));
    w.before = @ptrFromInt(@as(usize, @bitCast(before)));
}

pub fn closed(self: *Bridge, id: u32) void {
    for (self.windows.items, 0..) |w, i| if (w.id == id) return self.drop(self.windows.orderedRemove(i));
}

pub fn window(self: *Bridge, id: u32) error{OutOfMemory}!*Window {
    self.link.app = self;
    if (self.find(id)) |w| return w;
    const w = try self.gpa.create(Window);
    errdefer self.gpa.destroy(w);
    w.* = .{ .id = id, .app = self, .tree = .init(self.gpa), .next = .init(self.gpa) };
    errdefer w.tree.deinit();
    // Its own node is there before its first frame.
    const a = w.tree.arena.allocator();
    try w.tree.nodes.append(a, .{ .id = Tree.window_id, .role = .window });
    try w.tree.by_id.put(a, Tree.window_id, 0);
    try self.windows.append(self.gpa, w);
    return w;
}

fn find(self: *const Bridge, id: u32) ?*Window {
    for (self.windows.items) |w| if (w.id == id) return w;
    return null;
}

fn drop(self: *Bridge, w: *Window) void {
    if (w.handle) |h| if (w.before) |before| {
        // Whoever took its messages after this one still passes them here: then there they go on.
        if (com.GetWindowLongPtrW(h, proc_index) == @as(isize, @bitCast(@intFromPtr(&heard)))) _ = com.SetWindowLongPtrW(h, proc_index, @bitCast(@intFromPtr(before)));
        _ = com.RemovePropW(h, prop);
        // Lets go of what the system holds for the window.
        if (self.asked) _ = com.UiaReturnRawElementProvider(h, 0, 0, null);
    };
    w.tree.deinit();
    w.next.deinit();
    self.gpa.destroy(w);
}

fn heard(h: com.Handle, what: u32, wide: usize, long: isize) callconv(.winapi) isize {
    const w: *Window = @ptrCast(@alignCast(com.GetPropW(h, prop) orelse return com.DefWindowProcW(h, what, wide, long)));
    if (what == get_object and @as(i32, @truncate(long)) == root_object) {
        const self = w.app;
        self.asked = true;
        if (Element.create(self, w.id, Tree.window_id)) |el| {
            defer el.release();
            self.refresh(w);
            return com.UiaReturnRawElementProvider(h, wide, long, el.face(.simple));
        } else |_| {}
    }
    return com.CallWindowProcW(w.before, h, what, wide, long);
}

/// The window as it is now. While nothing hears what changes, it is taken only when asked for.
pub fn look(self: *Bridge, id: u32) ?*Window {
    const w = self.find(id) orelse return null;
    self.refresh(w);
    return w;
}

fn refresh(self: *Bridge, w: *Window) void {
    if (self.telling or (w.heard and self.on())) return;
    self.telling = true;
    defer self.telling = false;
    self.source.show(self.source.ctx, w.id);
    w.heard = self.on();
}

/// Puts `next` in place of the window's tree and tells readers what is different.
pub fn changed(self: *Bridge, w: *Window, place: Place, active: bool) error{OutOfMemory}!void {
    const listening = self.on();
    const was = w.active;
    const known = w.heard;
    std.mem.swap(Tree, &w.tree, &w.next);
    w.place = place;
    w.active = active;
    w.fresh = false;
    w.heard = listening;
    if (!listening or self.telling) return;
    self.telling = true;
    defer self.telling = false;
    var arena: std.heap.ArenaAllocator = .init(self.gpa);
    defer arena.deinit();
    for (try changes.between(arena.allocator(), .{ .tree = &w.next, .active = was }, .{ .tree = &w.tree, .active = active })) |e| {
        // What a reader finds when it comes is not news, but where it is to be is.
        if (!known and e.what != .focus) continue;
        try self.tell(w, e);
    }
}

fn tell(self: *Bridge, w: *const Window, e: changes.Event) error{OutOfMemory}!void {
    const el = try Element.create(self, w.id, e.node);
    defer el.release();
    const at = el.face(.simple);
    _ = switch (e.what) {
        // ChildrenInvalidated.
        .children => com.UiaRaiseStructureChangedEvent(at, 2, null, 0),
        .property => |p| {
            const from: com.Variant = try .of(p.was);
            defer from.free();
            const to: com.Variant = try .of(p.now);
            defer to.free();
            _ = com.UiaRaiseAutomationPropertyChangedEvent(at, @backingInt(p.id), from, to);
        },
        .selected => com.UiaRaiseAutomationEvent(at, 20012),
        .text => com.UiaRaiseAutomationEvent(at, 20015),
        .caret => com.UiaRaiseAutomationEvent(at, 20014),
        .live => try announce(at, &w.tree, w.tree.get(e.node).?),
        .focus => com.UiaRaiseAutomationEvent(at, 20005),
    };
}

/// Has readers say what is in `n`, once. Windows before 1709 can only be told that it changed, for
/// which some read its name and then all that is in it.
pub fn announce(at: *com.Face, tree: *const Tree, n: *const Tree.Node) error{OutOfMemory}!i32 {
    const notify = com.notification() orelse return com.UiaRaiseAutomationEvent(at, 20024);
    var arena: std.heap.ArenaAllocator = .init(com.gpa);
    defer arena.deinit();
    const words = try com.bstr(try tree.said(arena.allocator(), n));
    defer com.SysFreeString(words);
    const id = try com.bstr("zui");
    defer com.SysFreeString(id);
    // NotificationKind_Other; ImportantAll is said first, All in its turn.
    return notify(at, 4, if (n.live == .assertive) 0 else 2, words, id);
}

/// The oldest thing a reader asked for that is not done yet; `done` with it after.
pub fn take(self: *Bridge) ?Request {
    return if (self.requests.items.len == 0) null else self.requests.orderedRemove(0);
}

pub fn done(self: *Bridge, r: Request) void {
    if (r.what == .set_text) self.gpa.free(r.what.set_text);
}

pub fn ask(self: *Bridge, r: Request) error{OutOfMemory}!void {
    var own = r;
    if (r.what == .set_text) own.what = .{ .set_text = try self.gpa.dupe(u8, r.what.set_text) };
    errdefer self.done(own);
    try self.requests.append(self.gpa, own);
    platform.Platform.wake();
}

/// The system calls elements by itself.
pub fn serve(_: *Bridge) void {}

/// Where the window's content starts on the screen, in its pixels.
pub fn originOf(w: *const Window) [2]f32 {
    if (w.handle) |h| {
        var p: com.Pixel = .{ .x = 0, .y = 0 };
        if (com.ClientToScreen(h, &p) != 0) return .{ @floatFromInt(p.x), @floatFromInt(p.y) };
    }
    return w.place.at orelse .{ 0, 0 };
}

test {
    _ = Element;
}
