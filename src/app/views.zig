//! The life of the app's views: rendered when what they read changes, with the states and views
//! mounted in them, kept while boxes that leave still show them, then released.

const std = @import("std");
const core = @import("core");
const builtin = @import("builtin");
const element = @import("element");
const reactive = @import("reactive");
const App = @import("App.zig");
const EventCx = @import("EventCx.zig");
const InnerWindows = @import("InnerWindows.zig");
const RenderCx = @import("RenderCx.zig");
const Window = @import("Window.zig");
const ui = element.ui;
const Element = element.Element;

pub const MountedKey = struct {
    key: Element.Key,
    type_id: usize,
    /// How many of the same came before it in the render.
    nth: u32 = 0,

    /// Its box's key, which siblings must not share.
    pub fn element(self: MountedKey) Element.Key {
        return if (self.key == .none or self.nth == 0) self.key else self.key.with(self.nth);
    }
};

pub const StateEntry = struct { ptr: *anyopaque, destroy: *const fn (*App, *anyopaque) void, gen: u64 };

pub fn stateDestroyer(comptime T: type) *const fn (*App, *anyopaque) void {
    return struct {
        fn f(a: *App, p: *anyopaque) void {
            const t: *T = @ptrCast(@alignCast(p));
            endState(a, t);
            a.gpa.destroy(t);
        }
    }.f;
}

/// Releases all a state holds, and what is under way for it.
pub fn endState(app: *App, state: anytype) void {
    const T = @TypeOf(state.*);
    if (@hasDecl(T, "deinit")) state.deinit(app);
    app.cancelWithin(@intFromPtr(state), @sizeOf(T));
    app.unwatchWithin(@intFromPtr(state), @sizeOf(T));
    reactive.release(&app.graph, state);
}

pub const MountedEntry = struct { id: core.Id, gen: u64 };

/// Where a view's tree lives. A render reuses it, unless leaving boxes hold it: then it
/// retires, freed once the last of them lets go.
pub const Memory = struct {
    arena: std.heap.ArenaAllocator,
    view: core.Id = .none,
    holds: u32 = 0,
    retired: bool = false,
    /// State the tree in it used and the view dropped while leaving boxes still showed it,
    /// freed with it: a scroll view's `Scroll` as the view fades out.
    deferred: std.ArrayList(StateEntry) = .empty,
    /// Views mounted in it that the view dropped meanwhile, released with it.
    dropped: std.ArrayList(core.Id) = .empty,

    pub fn create(gpa: std.mem.Allocator) error{OutOfMemory}!*Memory {
        const m = try gpa.create(Memory);
        m.* = .{ .arena = .init(gpa) };
        return m;
    }

    /// Frees it now, or once nothing holds it, with the state it kept.
    pub fn retire(m: *Memory, app: *App) void {
        if (m.holds > 0) {
            m.retired = true;
            return;
        }
        for (m.dropped.items) |id| app.releaseId(id);
        m.dropped.deinit(app.gpa);
        for (m.deferred.items) |e| e.destroy(app, e.ptr);
        m.deferred.deinit(app.gpa);
        m.arena.deinit();
        app.gpa.destroy(m);
    }
};

/// The states a view asks for without a key, each known by how many of its type came before it
/// in the render, or in its row of a list.
pub const Asked = struct {
    counts: std.AutoHashMapUnmanaged(struct { scope: u64, type_id: usize }, u32) = .empty,
    /// Who asked for each in the last render, in debug builds: one that another asks for next
    /// is not the one it was.
    by: if (checked) std.AutoHashMapUnmanaged(struct { scope: u64, type_id: usize, n: u32 }, Asker) else void = if (checked) .empty else {},
    render: u32 = 0,

    const checked = builtin.mode == .debug;
    const Asker = struct { from: usize, render: u32 };

    pub fn deinit(self: *Asked, gpa: std.mem.Allocator) void {
        self.counts.deinit(gpa);
        if (checked) self.by.deinit(gpa);
    }

    pub fn begin(self: *Asked) void {
        self.counts.clearRetainingCapacity();
        self.render +%= 1;
    }

    pub fn next(self: *Asked, gpa: std.mem.Allocator, scope: u64, type_id: usize, from: usize) error{OutOfMemory}!struct { n: u32, moved: bool } {
        const count = try self.counts.getOrPutValue(gpa, .{ .scope = scope, .type_id = type_id }, 0);
        const n = count.value_ptr.*;
        count.value_ptr.* += 1;
        // Rows come and go, and go by their own keys.
        if (!checked or scope != 0) return .{ .n = n, .moved = false };
        const was = try self.by.getOrPut(gpa, .{ .scope = scope, .type_id = type_id, .n = n });
        const moved = was.found_existing and was.value_ptr.render +% 1 == self.render and was.value_ptr.from != from;
        was.value_ptr.* = .{ .from = from, .render = self.render };
        return .{ .n = n, .moved = moved };
    }
};

pub const Node = struct {
    app: *App,
    ptr: *anyopaque,
    /// The view's type, for messages.
    name: []const u8,
    /// The size of the view's state, so timers whose context lies in it go with it.
    size: usize,
    render: *const fn (ptr: *anyopaque, cx: *RenderCx) *Element,
    destroy: *const fn (app: *App, ptr: *anyopaque) void,
    /// Its `mounted`, until called.
    mount: ?*const fn (ptr: *anyopaque, cx: *EventCx) void = null,
    node: core.Id = .none,
    memory: *Memory,
    /// Leaving boxes that hold its trees, this one and any before it.
    holds: u32 = 0,
    /// Released, but kept while `holds`.
    gone: bool = false,
    /// No longer in its parent's tree: shown only by boxes that leave, as it last was.
    leaving: bool = false,
    root: ?*Element = null,
    dirty: bool = true,
    owner_window: u64 = 0,
    /// The view of the window it shows in that is drawn in another: see `InnerWindows`.
    inner: core.Id = .none,
    mounted: std.AutoHashMapUnmanaged(MountedKey, MountedEntry) = .empty,
    mount_gen: u64 = 0,
    states: std.AutoHashMapUnmanaged(MountedKey, StateEntry) = .empty,
    asked: Asked = .{},
    /// The view whose handlers its own stand for: a list's rows act for the view that shows
    /// the list, which renders the list again in turn.
    host: ?core.Id = null,

    pub fn run(ctx: *anyopaque, _: *reactive.Graph, _: core.Id) error{OutOfMemory}!void {
        const n: *Node = @ptrCast(@alignCast(ctx));
        n.dirty = true;
        n.app.wantFrame();
        n.app.views_version +%= 1;
    }
};

pub fn releaseId(app: *App, id: core.Id) void {
    {
        const node = (app.views.get(id) orelse return).*;
        if (node.holds > 0 and !app.closing) {
            if (!node.gone) leaveTree(app, node);
            node.gone = true;
            app.views_version +%= 1;
            return;
        }
    }
    const node = app.views.remove(id).?;
    var mounted = node.mounted;
    node.mounted = .empty;
    var mit = mounted.valueIterator();
    while (mit.next()) |e| app.releaseId(e.id);
    mounted.deinit(app.gpa);
    app.graph.remove(node.node);
    app.cancelWithin(@intFromPtr(node.ptr), node.size);
    app.unwatchWithin(@intFromPtr(node.ptr), node.size);
    const r: Released = .{ .window = node.owner_window, .memory = node.memory, .view = .{ .states = node.states, .ptr = node.ptr, .destroy = node.destroy } };
    node.asked.deinit(app.gpa);
    app.gpa.destroy(node);
    app.views_version +%= 1;
    freeLater(app, r);
}

/// Takes a view out of the app's life, with those mounted in it, while boxes that leave still
/// show them: nothing calls into them any more.
pub fn leaveTree(app: *App, node: *Node) void {
    node.leaving = true;
    app.cancelWithin(@intFromPtr(node.ptr), node.size);
    app.unwatchWithin(@intFromPtr(node.ptr), node.size);
    var it = node.mounted.valueIterator();
    while (it.next()) |e| if (app.views.get(e.id)) |n| leaveTree(app, n.*);
}

/// What waits for a window to draw without it: a released view, or a tree of one done leaving.
pub const Released = struct {
    /// The window that showed it, 0 for none.
    window: u64,
    memory: *Memory,
    view: ?struct {
        states: std.AutoHashMapUnmanaged(MountedKey, StateEntry),
        ptr: *anyopaque,
        destroy: *const fn (app: *App, ptr: *anyopaque) void,
    } = null,

    pub fn free(r: Released, app: *App) void {
        if (r.view) |v| {
            var states = v.states;
            var sit = states.valueIterator();
            while (sit.next()) |e| e.destroy(app, e.ptr);
            states.deinit(app.gpa);
            v.destroy(app, v.ptr);
        }
        r.memory.retire(app);
    }
};

pub fn freeLater(app: *App, r: Released) void {
    if (app.closing or (r.window == 0 and app.busy == 0)) return r.free(app);
    app.released.append(app.gpa, r) catch r.free(app);
}

/// Frees what window `wid` showed before the frame it just drew, or before it closed; with 0,
/// what no window showed.
pub fn freeReleased(app: *App, wid: u64) void {
    var i: usize = 0;
    // One's `deinit` may release more, which joins the end.
    while (i < app.released.items.len) {
        const w = app.released.items[i].window;
        if (w == wid or w == 0) app.released.orderedRemove(i).free(app) else i += 1;
    }
}

/// Ends what `busy` counted.
pub fn rest(app: *App) void {
    app.busy -= 1;
    if (app.busy == 0) app.freeReleased(0);
}

/// The frame's hook for view elements.
pub fn resolver(app: *App) element.Frame.Views {
    return .{ .ctx = app, .f = resolve, .left = lastTree, .hold = hold, .invalidate = invalidate };
}

/// The last tree of a view that boxes that leave show.
fn lastTree(ctx: *anyopaque, id: u64) ?*Element {
    const app: *App = @ptrCast(@alignCast(ctx));
    const n = (app.views.get(@fromBackingInt(id)) orelse return null).*;
    return if (n.leaving) n.root else null;
}

fn invalidate(ctx: *anyopaque, id: u64) void {
    const app: *App = @ptrCast(@alignCast(ctx));
    const n = (app.views.get(@fromBackingInt(id)) orelse return).*;
    n.dirty = true;
    app.views_version +%= 1;
}

fn hold(ctx: *anyopaque, id: u64) ?element.Presence.Hold {
    const app: *App = @ptrCast(@alignCast(ctx));
    const node = (app.views.get(@fromBackingInt(id)) orelse return null).*;
    node.memory.holds += 1;
    node.holds += 1;
    return .{ .ptr = node.memory, .ctx = app, .drop = drop };
}

fn drop(ctx: *anyopaque, ptr: *anyopaque) void {
    const app: *App = @ptrCast(@alignCast(ctx));
    const m: *Memory = @ptrCast(@alignCast(ptr));
    m.holds -= 1;
    const node = if (app.views.get(m.view)) |n| n.* else null;
    if (m.holds == 0 and m.retired) freeLater(app, .{ .window = if (node) |n| n.owner_window else 0, .memory = m });
    const n = node orelse return;
    n.holds -= 1;
    if (n.holds == 0 and n.gone) app.releaseId(m.view);
}

fn resolve(ctx: *anyopaque, id: u64) element.Frame.Error!?*Element {
    const app: *App = @ptrCast(@alignCast(ctx));
    const view_id: core.Id = @fromBackingInt(id);
    if (app.active_window) |w| if (w.innerWindows()) |all| if (app.views.get(view_id)) |n| {
        const parent = app.views.get(@fromBackingInt(w.frame.view_now));
        n.*.inner = if (all.of(view_id) != null) view_id else if (parent) |p| p.*.inner else .none;
    };
    return app.rootOf(view_id);
}

/// An element that shows view `id`, for the tree of view `shown`.
pub fn viewIn(app: *App, shown: core.Id, id: core.Id) error{OutOfMemory}!*Element {
    const el = try app.views.get(shown).?.*.memory.arena.allocator().create(Element);
    el.* = .{ .kind = .view, .key = .of("inner windows"), .data = .{ .view = .{ .id = @backingInt(id) } } };
    return el;
}

/// The window view `id` shows in, where it is drawn in `window`.
pub fn innerOf(app: *App, window: ?*Window, id: core.Id) ?*InnerWindows.Inner {
    const all = (window orelse return null).innerWindows() orelse return null;
    return all.of((app.views.get(id) orelse return null).*.inner);
}

/// The tree a window of the view shows: one whose tree is another view, as one that returns a
/// list, shows that one's.
pub fn shownRoot(app: *App, id: core.Id) error{OutOfMemory}!?struct { view: core.Id, root: *Element } {
    var shown = id;
    while (true) {
        const root = try app.rootOf(shown) orelse return null;
        if (root.kind != .view) return .{ .view = shown, .root = root };
        shown = @fromBackingInt(root.data.view.id);
    }
}

/// What stands in for one type's states when there is no memory for them.
pub const StandIn = struct {
    release: *const fn (app: *App) void,
    used: bool = false,
    next: ?*StandIn = null,
};

pub fn releaseStandIns(app: *App) void {
    while (app.stand_ins) |s| {
        app.stand_ins = s.next;
        s.next = null;
        s.used = false;
        s.release(app);
    }
}

/// The view's tree, rendering it first if it changed.
pub fn rootOf(app: *App, id: core.Id) error{OutOfMemory}!?*Element {
    const node = (app.views.get(id) orelse return null).*;
    if (node.leaving) return null;
    if (app.active_window) |w| app.claimView(id, w.id);
    if (node.mount) |f| {
        node.mount = null;
        var cx: EventCx = .{ .app = app, .graph = &app.graph, .window = app.active_window, .view = node.host orelse id };
        f(node.ptr, &cx);
        // It may have released itself.
        if (app.views.get(id) == null or node.gone) return null;
    }
    if (node.dirty or node.root == null or app.graph.stale(node.node)) {
        // Leaving boxes of the last tree still show: it stays, with the state it points at.
        const leaving: ?*Memory = if (node.memory.holds > 0) node.memory else null;
        if (leaving) |old| {
            const fresh = try Memory.create(app.gpa);
            fresh.view = id;
            old.retire(app);
            node.memory = fresh;
        } else _ = node.memory.arena.reset(.retain_capacity);
        // The last tree is gone with its memory, until this render makes the next.
        node.root = null;
        node.mount_gen +%= 1;
        node.asked.begin();
        var b: ui.Build = .{ .arena = node.memory.arena.allocator(), .stack_top = if (builtin.mode == .debug) @frameAddress() else 0 };
        var cx: RenderCx = .{ .app = app, .graph = &app.graph, .build = &b, .view = id, .owner = node.host orelse id };
        const prev = app.graph.begin(node.node);
        const root = node.render(node.ptr, &cx);
        const ended = app.graph.end(prev);
        releaseStandIns(app);
        try ended;
        if (b.failed) {
            node.root = null;
            return error.OutOfMemory;
        }
        var mit = node.mounted.iterator();
        while (mit.next()) |kv| {
            if (kv.value_ptr.gen != node.mount_gen) {
                const child_id = kv.value_ptr.id;
                node.mounted.removeByPtr(kv.key_ptr);
                if (leaving) |old| if (app.views.get(child_id)) |child| {
                    if (old.dropped.append(app.gpa, child_id)) {
                        leaveTree(app, child.*);
                        continue;
                    } else |_| {}
                };
                app.releaseId(child_id);
            }
        }
        var sit = node.states.iterator();
        while (sit.next()) |kv| {
            if (kv.value_ptr.gen != node.mount_gen) {
                const e = kv.value_ptr.*;
                node.states.removeByPtr(kv.key_ptr);
                if (leaving) |old| {
                    old.deferred.append(app.gpa, e) catch e.destroy(app, e.ptr);
                } else e.destroy(app, e.ptr);
            }
        }
        node.root = root;
        node.dirty = false;
        app.views_version +%= 1;
    }
    return node.root;
}
