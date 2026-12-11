//! The application: the reactive graph, the views, fonts and the text cache, the keymap and the
//! theme, shared by its windows.
//!
//! A view is a struct with `pub fn render(self: *T, cx: *RenderCx) *Element`. It renders into
//! its own arena, and the signals it reads while rendering are recorded, so it renders again
//! only when one of them changed (or `notify` asks); otherwise its tree from an earlier frame
//! is reused. A parent places a child view with `child.element(cx)`, which the frame replaces
//! by the child's current tree, so a child renders without its parent and the other way round.
//! A view with a `props` field takes them from its parent with `child.withProps(cx, p)`, and
//! renders again when they differ.
//!
//! Stores are app-wide state (Pinia's stores): `app.global(T)` makes the one `T` on first use.
//! `app.watch(&signal, ctx, f)` calls `f` with the old and new value after each change.

const std = @import("std");
const core = @import("core");
const reactive = @import("reactive");
const text = @import("text");
const style = @import("style");
const element = @import("element");
const input = @import("input");
const bundled_fonts = @import("bundled_fonts");
const ui = element.ui;
const Element = element.Element;

const App = @This();

gpa: std.mem.Allocator,
graph: reactive.Graph,
views: core.SlotMap(*ViewNode) = .empty,
fonts: text.Fonts,
texts: text.Cache = .{},
/// For text none of whose `font` families is registered: the bundled Outfit.
default_family: text.Fonts.FamilyId,
keymap: input.Keymap,
theme: *const style.Theme,
/// A view changed or the theme did: windows draw a new frame.
frame_requested: bool = true,
/// The window's size in logical pixels, for views that change with it beyond what `@media`
/// rules do.
size: reactive.Signal([2]f32) = .init(.{ 0, 0 }),
/// Whether the window is maximized, for a title bar that draws its own restore button.
maximized: reactive.Signal(bool) = .init(false),
globals: std.AutoArrayHashMapUnmanaged(u64, Owned) = .empty,
watchers: core.SlotMap(Owned) = .empty,

/// Something the app made and frees: a store or a watcher.
const Owned = struct {
    ptr: *anyopaque,
    destroy: *const fn (app: *App, ptr: *anyopaque) void,
};

pub const Error = error{OutOfMemory} || text.Fonts.Error;

pub const Options = struct {
    theme: *const style.Theme = &empty_theme,
};

const empty_theme: style.Theme = .{};

/// The app lives on the heap, as windows and views point at it.
pub fn create(gpa: std.mem.Allocator, opts: Options) Error!*App {
    const app = try gpa.create(App);
    errdefer gpa.destroy(app);
    var fonts = try text.Fonts.init(gpa);
    errdefer fonts.deinit();
    const outfit = try fonts.addFamily("Outfit", bundled_fonts.outfit);
    app.* = .{
        .gpa = gpa,
        .graph = .init(gpa),
        .fonts = fonts,
        .default_family = outfit,
        .keymap = .init(gpa),
        .theme = opts.theme,
    };
    return app;
}

pub fn destroy(app: *App) void {
    var it = app.views.iterator();
    while (it.next()) |id| app.releaseId(id);
    app.views.deinit(app.gpa);
    var ws = app.watchers.iterator();
    while (ws.next()) |id| app.unwatch(.{ .id = id });
    app.watchers.deinit(app.gpa);
    // Stores last, newest first, as later ones may use earlier ones.
    while (app.globals.pop()) |kv| kv.value.destroy(app, kv.value.ptr);
    app.globals.deinit(app.gpa);
    app.keymap.deinit();
    app.texts.deinit(app.gpa);
    app.fonts.deinit();
    app.graph.deinit();
    app.gpa.destroy(app);
}

pub fn setTheme(app: *App, theme: *const style.Theme) void {
    app.theme = theme;
    app.frame_requested = true;
}

/// Asks every window for a new frame.
pub fn requestFrame(app: *App) void {
    app.frame_requested = true;
}

/// The app's one `T`, made on first use from `T.init(app)` if it has one (which may fail),
/// else from its field defaults. It lives as long as the app, and its `Signal` and `Derived`
/// fields are released with it, after its `deinit(self, app)` if it has one.
pub fn global(app: *App, comptime T: type) error{OutOfMemory}!*T {
    const key = comptime std.hash.Wyhash.hash(0, @typeName(T));
    if (app.globals.get(key)) |g| return @ptrCast(@alignCast(g.ptr));
    const ptr = try app.gpa.create(T);
    errdefer app.gpa.destroy(ptr);
    ptr.* = if (@hasDecl(T, "init")) switch (@typeInfo(@typeInfo(@TypeOf(T.init)).@"fn".return_type.?)) {
        .error_union => try T.init(app),
        else => T.init(app),
    } else .{};
    try app.globals.put(app.gpa, key, .{ .ptr = ptr, .destroy = destroyer(T) });
    return ptr;
}

fn destroyer(comptime T: type) *const fn (*App, *anyopaque) void {
    return struct {
        fn f(a: *App, p: *anyopaque) void {
            const t: *T = @ptrCast(@alignCast(p));
            if (@hasDecl(T, "deinit")) t.deinit(a);
            reactive.release(&a.graph, t);
            a.gpa.destroy(t);
        }
    }.f;
}

/// A watcher made by `watch`; stop it with `unwatch`.
pub const Watch = struct { id: core.Id };

/// Calls `f(ctx, old, new)` whenever the value of `source` (a `*Signal(T)` or `*Derived(T)`)
/// changes, as Vue's `watch` does: not at first, and after the events of a frame are handled,
/// before it renders. Values are compared as signal writes compare them.
pub fn watch(app: *App, source: anytype, ctx: anytype, comptime f: fn (@TypeOf(ctx), Value(@TypeOf(source)), Value(@TypeOf(source))) void) error{OutOfMemory}!Watch {
    const T = Value(@TypeOf(source));
    const W = struct {
        source: @TypeOf(source),
        ctx: @TypeOf(ctx),
        last: T = undefined,
        node: core.Id = .none,

        fn read(w: *@This(), g: *reactive.Graph) error{OutOfMemory}!T {
            const prev = g.begin(w.node);
            const v = w.source.get(g);
            try g.end(prev);
            return v;
        }

        fn run(p: *anyopaque, g: *reactive.Graph, _: core.Id) error{OutOfMemory}!void {
            const w: *@This() = @ptrCast(@alignCast(p));
            const v = try w.read(g);
            if (reactive.same(T, w.last, v)) return;
            const old = w.last;
            w.last = v;
            f(w.ctx, old, v);
        }

        fn destroy(a: *App, p: *anyopaque) void {
            const w: *@This() = @ptrCast(@alignCast(p));
            a.graph.remove(w.node);
            a.gpa.destroy(w);
        }
    };
    const w = try app.gpa.create(W);
    errdefer app.gpa.destroy(w);
    w.* = .{ .source = source, .ctx = ctx };
    w.node = try app.graph.observer(w, W.run);
    errdefer app.graph.remove(w.node);
    w.last = try w.read(&app.graph);
    return .{ .id = try app.watchers.insert(app.gpa, .{ .ptr = w, .destroy = W.destroy }) };
}

fn Value(comptime S: type) type {
    return @FieldType(@typeInfo(S).pointer.child, "value");
}

pub fn unwatch(app: *App, w: Watch) void {
    const o = app.watchers.remove(w.id) orelse return;
    o.destroy(app, o.ptr);
}

/// A handle to a view of type `T`; stale once the view is released.
pub fn View(comptime T: type) type {
    return struct {
        id: core.Id,

        /// The view's state, or null once it is released.
        pub fn get(self: @This(), app: *App) ?*T {
            const n = app.views.get(self.id) orelse return null;
            return @ptrCast(@alignCast(n.*.ptr));
        }

        /// Where the view goes in a parent's tree.
        pub fn element(self: @This(), cx: *RenderCx) *Element {
            return ui.viewElement(cx, .none, @backingInt(self.id));
        }

        /// Where the view goes, with `props` from its parent: when they differ from the ones
        /// it has (compared as signal writes compare), it takes them and renders again.
        pub fn withProps(self: @This(), cx: *RenderCx, props: @FieldType(T, "props")) *Element {
            const n = (cx.app.views.get(self.id) orelse return self.element(cx)).*;
            const v: *T = @ptrCast(@alignCast(n.ptr));
            if (!reactive.same(@TypeOf(props), v.props, props)) {
                v.props = props;
                n.dirty = true;
            }
            return self.element(cx);
        }

        /// Renders the view again on the next frame, after a change no signal records.
        pub fn notify(self: @This(), app: *App) void {
            const n = app.views.get(self.id) orelse return;
            n.*.dirty = true;
            app.frame_requested = true;
        }
    };
}

/// What `render` gets: the app, its graph (so signals read here are recorded) and the view's
/// arena (so `ui` builders allocate there).
pub const RenderCx = struct {
    app: *App,
    graph: *reactive.Graph,
    build: *ui.Build,
    view: core.Id,
};

const ViewNode = struct {
    app: *App,
    ptr: *anyopaque,
    render: *const fn (ptr: *anyopaque, cx: *RenderCx) *Element,
    destroy: *const fn (app: *App, ptr: *anyopaque) void,
    node: core.Id = .none,
    arena: std.heap.ArenaAllocator,
    root: ?*Element = null,
    dirty: bool = true,

    fn run(ctx: *anyopaque, _: *reactive.Graph, _: core.Id) error{OutOfMemory}!void {
        const n: *ViewNode = @ptrCast(@alignCast(ctx));
        n.dirty = true;
        n.app.frame_requested = true;
    }
};

/// Makes a view from `value`. Its `Signal` and `Derived` fields are released with it, after
/// its `deinit(self, app)` if it has one.
pub fn view(app: *App, comptime T: type, value: T) error{OutOfMemory}!View(T) {
    const gpa = app.gpa;
    const ptr = try gpa.create(T);
    errdefer gpa.destroy(ptr);
    ptr.* = value;
    const node = try gpa.create(ViewNode);
    errdefer gpa.destroy(node);
    node.* = .{
        .app = app,
        .ptr = ptr,
        .arena = .init(gpa),
        .render = struct {
            fn f(p: *anyopaque, cx: *RenderCx) *Element {
                return T.render(@ptrCast(@alignCast(p)), cx);
            }
        }.f,
        .destroy = struct {
            fn f(a: *App, p: *anyopaque) void {
                const t: *T = @ptrCast(@alignCast(p));
                if (@hasDecl(T, "deinit")) t.deinit(a);
                reactive.release(&a.graph, t);
                a.gpa.destroy(t);
            }
        }.f,
    };
    node.node = try app.graph.observer(node, ViewNode.run);
    errdefer app.graph.remove(node.node);
    const id = try app.views.insert(gpa, node);
    app.frame_requested = true;
    return .{ .id = id };
}

/// Destroys a view and its state. A view placed in a tree is released by whoever made it,
/// once no tree places it.
pub fn release(app: *App, v: anytype) void {
    app.releaseId(v.id);
}

fn releaseId(app: *App, id: core.Id) void {
    const node = app.views.remove(id) orelse return;
    app.graph.remove(node.node);
    node.destroy(app, node.ptr);
    node.arena.deinit();
    app.gpa.destroy(node);
}

/// The frame's hook for view elements.
pub fn viewResolver(app: *App) element.Frame.Views {
    return .{ .ctx = app, .f = resolve };
}

fn resolve(ctx: *anyopaque, id: u64) element.Frame.Error!?*Element {
    const app: *App = @ptrCast(@alignCast(ctx));
    return app.rootOf(@fromBackingInt(id));
}

/// The view's tree, rendering it first if it changed.
pub fn rootOf(app: *App, id: core.Id) error{OutOfMemory}!?*Element {
    const node = (app.views.get(id) orelse return null).*;
    if (node.dirty or node.root == null or app.graph.stale(node.node)) {
        _ = node.arena.reset(.retain_capacity);
        var b: ui.Build = .{ .arena = node.arena.allocator() };
        var cx: RenderCx = .{ .app = app, .graph = &app.graph, .build = &b, .view = id };
        const prev = app.graph.begin(node.node);
        const root = node.render(node.ptr, &cx);
        try app.graph.end(prev);
        if (b.failed) {
            node.root = null;
            return error.OutOfMemory;
        }
        node.root = root;
        node.dirty = false;
    }
    return node.root;
}

const testing = std.testing;
const Headless = @import("Headless.zig");

const Reset = struct {};

const Counter = struct {
    app: *App,
    count: reactive.Signal(u32) = .init(0),
    other: reactive.Signal(u32) = .init(0),
    label: View(Label) = undefined,
    renders: u32 = 0,

    pub fn render(self: *Counter, cx: *RenderCx) *Element {
        self.renders += 1;
        const n: f32 = @floatFromInt(self.count.get(cx));
        return ui.div(cx, .{
            .style = .{ .display = .flex, .gap = .px(10), .padding = .all(.px(10)), .align_items = .start },
            .key_context = "Counter",
            .actions = &.{.of(Reset, self, Counter.reset)},
        })
            .child(ui.div(cx, .{ .style = .{ .width = .px(40 + 10 * n), .height = .px(20) }, .focus = .of("button"), .on_click = .of(self, Counter.click) }))
            .child(self.label.element(cx));
    }

    fn click(self: *Counter, _: *element.MouseEvent) void {
        self.count.set(self.app, self.count.peek() + 1);
    }

    fn reset(self: *Counter, _: *const Reset) void {
        self.count.set(self.app, 0);
    }
};

const Label = struct {
    source: *reactive.Signal(u32),
    renders: u32 = 0,

    pub fn render(self: *Label, cx: *RenderCx) *Element {
        self.renders += 1;
        const n: f32 = @floatFromInt(self.source.get(cx));
        return ui.div(cx, .{}).child(ui.textf(cx, .{ .style = .{ .width = .px(20 + n), .font_size = .px(10) } }, "{d}", .{n}));
    }
};

fn expectDump(h: *Headless, want: []const u8) !void {
    const got = try h.dumpAlloc(testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

test "views render again only when what they read changed" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    try app.keymap.bind("ctrl-r", .of(Reset{}), "Counter");
    const counter = try app.view(Counter, .{ .app = app });
    const c = counter.get(app).?;
    const label = try app.view(Label, .{ .source = &c.other });
    c.label = label;
    var h: Headless = .init(app, counter, .{ 300, 100 });
    defer h.deinit();
    try h.settle();
    try expectDump(&h,
        \\div 0 0 300x100
        \\  div 10 10 40x20
        \\  div 60 10 20x13
        \\    text "0" 60 10 20x13
        \\
    );
    try testing.expectEqual(1, c.renders);
    try testing.expectEqual(1, label.get(app).?.renders);

    // A click writes the counter's signal: only the counter renders.
    try h.click(20, 20);
    try testing.expectEqual(2, c.renders);
    try testing.expectEqual(1, label.get(app).?.renders);
    try testing.expectEqual(Element.Key.of("button"), h.window.input.focused);

    // A signal only the label reads: only the label renders, inside the counter's cached tree.
    c.other.set(app, 5);
    try h.settle();
    try testing.expectEqual(2, c.renders);
    try testing.expectEqual(2, label.get(app).?.renders);
    try expectDump(&h,
        \\div 0 0 300x100
        \\  div 10 10 50x20
        \\  div 70 10 25x13
        \\    text "5" 70 10 25x13
        \\
    );

    // Keys reach the action through the focused button's context.
    try h.press("ctrl-r");
    try testing.expectEqual(0, c.count.peek());
    try testing.expectEqual(3, c.renders);

    // A released view leaves its place empty.
    app.release(label);
    app.requestFrame();
    try h.settle();
    try expectDump(&h,
        \\div 0 0 300x100
        \\  div 10 10 40x20
        \\
    );
}

const List = struct {
    scroll: element.Scroll = .{},

    pub fn render(self: *List, cx: *RenderCx) *Element {
        const b = cx.build;
        const box = ui.div(b, .{ .style = .{ .height = .px(100), .overflow_y = .auto }, .scroll = &self.scroll });
        for (0..10) |_| _ = box.child(ui.div(b, .{ .style = .{ .height = .px(40) } }));
        return box;
    }
};

test "a smooth scroll draws frames until it ends" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const list = try app.view(List, .{});
    const l = list.get(app).?;
    var h: Headless = .init(app, list, .{ 200, 100 });
    defer h.deinit();
    try h.settle();
    try testing.expectEqual([2]f32{ 0, 300 }, l.scroll.max);

    try h.wheel(50, 50, 1);
    try h.advance(100);
    try testing.expectApproxEqAbs(@as(f32, 60), l.scroll.offset[1], 0.01);
    try testing.expect(h.window.needsFrame());
    try h.advance(100);
    try testing.expectEqual(@as(f32, 120), l.scroll.offset[1]);
    try testing.expect(!h.window.needsFrame());
}

const Prefs = struct {
    theme: reactive.Signal(u8) = .init(0),
    seen: std.ArrayList([2]u8) = .empty,

    pub fn deinit(self: *Prefs, app: *App) void {
        self.seen.deinit(app.gpa);
    }

    fn saw(self: *Prefs, old: u8, new: u8) void {
        self.seen.append(testing.allocator, .{ old, new }) catch {};
    }
};

const Sessions = struct {
    prefs: *Prefs,

    pub fn init(app: *App) error{OutOfMemory}!Sessions {
        return .{ .prefs = try app.global(Prefs) };
    }
};

test "stores are made once on first use; watchers see each change once" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const s = try app.global(Sessions);
    const p = try app.global(Prefs);
    try testing.expectEqual(p, s.prefs);
    try testing.expectEqual(s, try app.global(Sessions));

    const w = try app.watch(&p.theme, p, Prefs.saw);
    try app.graph.flush();
    try testing.expectEqual(@as(usize, 0), p.seen.items.len);
    p.theme.set(app, 2);
    p.theme.set(app, 3);
    try app.graph.flush();
    try testing.expectEqualSlices([2]u8, &.{.{ 0, 3 }}, p.seen.items);
    p.theme.set(app, 3);
    try app.graph.flush();
    try testing.expectEqual(@as(usize, 1), p.seen.items.len);
    app.unwatch(w);
    p.theme.set(app, 4);
    try app.graph.flush();
    try testing.expectEqual(@as(usize, 1), p.seen.items.len);
}

const Badge = struct {
    props: struct { n: u32 = 0 } = .{},
    renders: u32 = 0,

    pub fn render(self: *Badge, cx: *RenderCx) *Element {
        self.renders += 1;
        return ui.div(cx, .{ .style = .{ .width = .px(@floatFromInt(10 * self.props.n)), .height = .px(10) } });
    }
};

const Parent = struct {
    n: reactive.Signal(u32) = .init(1),
    other: reactive.Signal(u32) = .init(0),
    badge: View(Badge) = undefined,

    pub fn render(self: *Parent, cx: *RenderCx) *Element {
        _ = self.other.get(cx);
        return ui.div(cx, .{}).child(self.badge.withProps(cx, .{ .n = self.n.get(cx) }));
    }
};

test "a child view renders again only when its props change" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const parent = try app.view(Parent, .{});
    const badge = try app.view(Badge, .{});
    parent.get(app).?.badge = badge;
    var h: Headless = .init(app, parent, .{ 100, 50 });
    defer h.deinit();
    try h.settle();
    const b = badge.get(app).?;
    try testing.expectEqual(1, b.renders);
    try expectDump(&h,
        \\div 0 0 100x50
        \\  div 0 0 10x10
        \\
    );
    // The parent renders with the same props: the badge keeps its tree.
    parent.get(app).?.other.set(app, 1);
    try h.settle();
    try testing.expectEqual(1, b.renders);
    parent.get(app).?.n.set(app, 3);
    try h.settle();
    try testing.expectEqual(2, b.renders);
    try expectDump(&h,
        \\div 0 0 100x50
        \\  div 0 0 30x10
        \\
    );
}
