//! Panes with tabs that can be rearranged by dragging. Dropping a tab in the middle of a pane adds
//! it to that pane, and dropping it at an edge splits the pane. Tabs are identified by values of a
//! type defined by the app.
//!
//!   dock: kit.Dock(Panel) = .{},   // released with `deinit`
//!
//!   try self.dock.set(app, .{ .row = .{ .share = 0.25,
//!       .first = &.{ .pane = .{ .tabs = &.{ .files, .search } } },
//!       .second = &.{ .pane = .{ .tabs = &.{.editor} } },
//!   } });
//!
//!   kit.dock(cx, .{ .dock = &self.dock }, self, .{ .tab = tabOf, .view = panelOf })
//!
//!   fn tabOf(self: *Self, p: Panel) kit.DockTab { return .{ .text = @tagName(p) }; }
//!   fn panelOf(self: *Self, cx: *RenderCx, p: Panel) *Element { ... }
//!
//! `dock.layout(arena)` returns the current layout, which can be saved and loaded with `std.json`.
//! The optional function `.empty` builds the content displayed when no tab is open.
//!
//! Keyboard: Alt+Left and Alt+Right move a tab within its row. Alt+Shift with an arrow key moves it
//! to the pane in that direction, or splits its pane. Delete closes it.

const std = @import("std");
const scene = @import("scene");
const style = @import("style");
const element = @import("element");
const App = @import("app").App;
const kit = @import("root.zig");
const state = @import("state.zig");
const tabs_mod = @import("tabs.zig");

const ui = element.ui;
const Element = element.Element;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;

/// The content of a tab.
pub const Tab = struct {
    text: []const u8,
    icon: ?*const scene.Icon = null,
    /// Whether the tab can be closed.
    closes: bool = true,
};

pub const Side = enum {
    /// Among a pane's tabs.
    middle,
    left,
    right,
    top,
    bottom,
};

/// A layout of panes and tabs. Can be serialized.
pub fn Layout(comptime T: type) type {
    return union(enum) {
        pane: Pane,
        /// Side by side.
        row: Split,
        /// Two layouts, one above the other.
        column: Split,

        pub const Pane = struct { tabs: []const T = &.{}, active: usize = 0 };
        pub const Split = struct {
            /// The fraction of the space used by the first part.
            share: f32 = 0.5,
            first: *const Layout(T),
            second: *const Layout(T),
        };
    };
}

/// The state of a dock. Each tab appears once. Tabs are copied and compared by value.
pub fn Dock(comptime T: type) type {
    return struct {
        root: ?*Node = null,
        /// The most recently used pane. `open` adds tabs to it.
        current: ?*Node = null,
        /// The current drop position of a dragged tab.
        drop: ?Drop = null,

        const Self = @This();

        pub const Node = struct {
            parent: ?*Node = null,
            is: union(enum) { pane: Pane, split: Split },

            fn index(self: *const Node) usize {
                return @intFromBool(self.parent.?.is.split.kids[1] == self);
            }
        };
        const Pane = struct { tabs: std.ArrayList(T) = .empty, active: usize = 0 };
        const Split = struct { stacked: bool, share: f32, kids: [2]*Node };
        const Drop = struct { pane: *Node, side: Side = .middle, at: ?usize = null };
        const Place = struct { pane: *Node, at: usize };

        pub fn deinit(self: *Self, app: *App) void {
            if (self.root) |r| free(app.gpa, r);
            self.* = .{};
        }

        fn free(gpa: std.mem.Allocator, n: *Node) void {
            switch (n.is) {
                .pane => |*p| p.tabs.deinit(gpa),
                .split => |s| for (s.kids) |k| free(gpa, k),
            }
            gpa.destroy(n);
        }

        /// Replaces the layout.
        pub fn set(self: *Self, app: *App, l: Layout(T)) error{OutOfMemory}!void {
            const root = try make(app.gpa, l, null);
            self.deinit(app);
            self.root = root;
        }

        fn make(gpa: std.mem.Allocator, l: Layout(T), parent: ?*Node) error{OutOfMemory}!*Node {
            const n = try gpa.create(Node);
            errdefer gpa.destroy(n);
            switch (l) {
                .pane => |p| {
                    n.* = .{ .parent = parent, .is = .{ .pane = .{ .active = p.active } } };
                    try n.is.pane.tabs.appendSlice(gpa, p.tabs);
                },
                .row, .column => |s| {
                    const a = try make(gpa, s.first.*, n);
                    errdefer free(gpa, a);
                    n.* = .{ .parent = parent, .is = .{ .split = .{ .stacked = l == .column, .share = s.share, .kids = .{ a, try make(gpa, s.second.*, n) } } } };
                },
            }
            return n;
        }

        /// Returns the current layout, allocated in `arena`.
        pub fn layout(self: *const Self, arena: std.mem.Allocator) error{OutOfMemory}!Layout(T) {
            return if (self.root) |r| tell(arena, r) else .{ .pane = .{} };
        }

        fn tell(arena: std.mem.Allocator, n: *const Node) error{OutOfMemory}!Layout(T) {
            switch (n.is) {
                .pane => |p| return .{ .pane = .{ .tabs = try arena.dupe(T, p.tabs.items), .active = p.active } },
                .split => |s| {
                    const kids = try arena.alloc(Layout(T), 2);
                    for (kids, s.kids) |*to, k| to.* = try tell(arena, k);
                    const out: Layout(T).Split = .{ .share = s.share, .first = &kids[0], .second = &kids[1] };
                    return if (s.stacked) .{ .column = out } else .{ .row = out };
                },
            }
        }

        pub fn has(self: *const Self, tab: T) bool {
            return self.find(tab) != null;
        }

        /// Returns the selected tab of the most recently used pane.
        pub fn active(self: *const Self) ?T {
            const p = &(self.current orelse self.firstPane() orelse return null).is.pane;
            return if (p.active < p.tabs.items.len) p.tabs.items[p.active] else null;
        }

        /// Selects `tab`. If it is not open, adds it to the most recently used pane.
        pub fn open(self: *Self, app: *App, tab: T) error{OutOfMemory}!void {
            if (self.show(tab)) return;
            const pane = try self.somePane(app.gpa);
            const p = &pane.is.pane;
            const at = @min(p.active + 1, p.tabs.items.len);
            try p.tabs.insert(app.gpa, at, tab);
            p.active = at;
            self.current = pane;
        }

        /// Moves or adds `tab` relative to the pane that contains `other`: at one of its sides or
        /// among its tabs.
        pub fn openBeside(self: *Self, app: *App, tab: T, other: T, side: Side) error{OutOfMemory}!void {
            const to = self.find(other) orelse return self.open(app, tab);
            try self.put(app.gpa, tab, to.pane, side, to.at + 1);
        }

        /// Selects `tab` in its pane. Returns whether it is open.
        pub fn show(self: *Self, tab: T) bool {
            const at = self.find(tab) orelse return false;
            at.pane.is.pane.active = at.at;
            self.current = at.pane;
            return true;
        }

        /// Closes `tab`. Removes its pane if it was the last tab.
        pub fn close(self: *Self, app: *App, tab: T) void {
            const at = self.find(tab) orelse return;
            self.take(at);
            self.prune(app.gpa, at.pane);
        }

        fn find(self: *const Self, tab: T) ?Place {
            return in(self.root orelse return null, tab);
        }

        fn in(n: *Node, tab: T) ?Place {
            switch (n.is) {
                .pane => |p| for (p.tabs.items, 0..) |t, i| {
                    if (state.same(t, tab)) return .{ .pane = n, .at = i };
                },
                .split => |s| for (s.kids) |k| {
                    if (in(k, tab)) |at| return at;
                },
            }
            return null;
        }

        /// Whether pane `n` is still there: one closed since the last render is not.
        fn holds(self: *const Self, n: *const Node) bool {
            return within(self.root orelse return false, n);
        }

        fn within(at: *const Node, n: *const Node) bool {
            if (at == n) return true;
            return at.is == .split and (within(at.is.split.kids[0], n) or within(at.is.split.kids[1], n));
        }

        fn firstPane(self: *const Self) ?*Node {
            var n = self.root orelse return null;
            while (n.is == .split) n = n.is.split.kids[0];
            return n;
        }

        fn somePane(self: *Self, gpa: std.mem.Allocator) error{OutOfMemory}!*Node {
            if (self.current orelse self.firstPane()) |p| return p;
            const n = try gpa.create(Node);
            n.* = .{ .is = .{ .pane = .{} } };
            self.root = n;
            return n;
        }

        fn take(_: *Self, from: Place) void {
            const p = &from.pane.is.pane;
            _ = p.tabs.orderedRemove(from.at);
            // The next one shows, or the last.
            if (p.active > from.at or p.active >= p.tabs.items.len) p.active -|= 1;
        }

        /// Gives an empty pane's room to the one beside it.
        fn prune(self: *Self, gpa: std.mem.Allocator, pane: *Node) void {
            if (pane.is.pane.tabs.items.len > 0) return;
            const parent = pane.parent orelse return;
            const other = parent.is.split.kids[1 - pane.index()];
            other.parent = parent.parent;
            if (parent.parent) |up| up.is.split.kids[parent.index()] = other else self.root = other;
            if (self.current == pane) {
                var n = other;
                while (n.is == .split) n = n.is.split.kids[0];
                self.current = n;
            }
            self.drop = null;
            free(gpa, pane);
            gpa.destroy(parent);
        }

        /// Puts `tab` in `pane`, before its tab `at`, or at a side of it.
        fn put(self: *Self, gpa: std.mem.Allocator, tab: T, pane: *Node, side: Side, at: usize) error{OutOfMemory}!void {
            const from = self.find(tab);
            const own = from != null and from.?.pane == pane;
            if (side == .middle) {
                const p = &pane.is.pane;
                try p.tabs.ensureUnusedCapacity(gpa, 1);
                if (from) |f| self.take(f);
                const to = @min(if (own and from.?.at < at) at - 1 else at, p.tabs.items.len);
                p.tabs.insertAssumeCapacity(to, tab);
                p.active = to;
                self.current = pane;
            } else {
                // Split off from itself alone, it is where it was.
                if (own and pane.is.pane.tabs.items.len == 1) return;
                const fresh = try gpa.create(Node);
                errdefer gpa.destroy(fresh);
                fresh.* = .{ .is = .{ .pane = .{} } };
                try fresh.is.pane.tabs.append(gpa, tab);
                errdefer fresh.is.pane.tabs.deinit(gpa);
                const split = try gpa.create(Node);
                if (from) |f| self.take(f);
                const first = side == .left or side == .top;
                split.* = .{ .parent = pane.parent, .is = .{ .split = .{
                    .stacked = side == .top or side == .bottom,
                    .share = 0.5,
                    .kids = if (first) .{ fresh, pane } else .{ pane, fresh },
                } } };
                if (pane.parent) |up| up.is.split.kids[pane.index()] = split else self.root = split;
                pane.parent = split;
                fresh.parent = split;
                self.current = fresh;
            }
            if (from) |f| if (!own) self.prune(gpa, f.pane);
        }

        /// The pane next to `pane` on a side of it, if there is one.
        fn beside(pane: *Node, side: Side) ?*Node {
            const stacked = side == .top or side == .bottom;
            const on = side == .right or side == .bottom;
            var n = pane;
            while (n.parent) |up| : (n = up) {
                const s = up.is.split;
                if (s.stacked != stacked or (n.index() == 1) == on) continue;
                var k = s.kids[@intFromBool(on)];
                // The nearest of those there, or else the first.
                while (k.is == .split) k = k.is.split.kids[if (k.is.split.stacked == stacked) @intFromBool(!on) else 0];
                return k;
            }
            return null;
        }
    };
}

pub fn Options(comptime T: type) type {
    return struct {
        dock: *Dock(T),
        /// Tabs have a close button, a middle click and Delete close them.
        closes: bool = true,
        /// Told after the user closed a tab.
        on_close: ?element.Handler(state.Change(T)) = null,
        /// Told after the user moved, closed or picked a tab, or sized a pane, as to save it.
        on_change: ?element.Handler(Dock(T)) = null,
        /// The least a pane is wide and tall.
        min: [2]style.Len = .{ .px(120), .px(80) },
        key: Element.Key = .none,
        class: []const *const style.Style = &.{},
        style: ?style.Style = null,
    };
}

/// Displays a dock, which fills its container unless it is given a size. `methods.tab(ctx, tab)` returns the label of a tab, and `methods.view(ctx, cx,
/// tab)` builds the content of a selected tab.
pub fn dock(cx: *RenderCx, comptime T: type, opts: Options(T), ctx: anytype, comptime methods: anytype) *Element {
    if (@typeInfo(@TypeOf(ctx)) != .pointer) @compileError("kit.dock takes a pointer, as the view's `self`, for its tabs");
    const B = Bound(T, @TypeOf(ctx), methods);
    const b = cx.build.arena.create(B) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
    b.* = .{ .d = opts.dock, .opts = opts, .ctx = ctx };
    const box = ui.div(cx, .{
        .key = opts.key,
        .class = state.classes(cx, &.{&kit.look(cx).structure.dock}, opts.class),
        .style = opts.style,
    });
    if (opts.dock.root) |r| box.add(b.node(cx, r)) else if (@hasField(@TypeOf(methods), "empty")) box.add(methods.empty(ctx, cx));
    return box;
}

fn Bound(comptime T: type, comptime Ctx: type, comptime methods: anytype) type {
    return struct {
        d: *Dock(T),
        opts: Options(T),
        ctx: Ctx,

        const B = @This();
        const Node = Dock(T).Node;
        /// What a dragged tab carries.
        const Carried = struct { dock: *const Dock(T), tab: T };
        /// A pane's tabs, for the row to give each what drags it.
        const Dresser = struct {
            b: *B,
            pane: *Node,

            pub fn focusKey(self: Dresser, tab: T) Element.Key {
                return B.focusKey(self.b.d, tab);
            }

            pub fn dress(self: Dresser, cx: *RenderCx, tab: T, box: *ui.Options) ?*Element {
                const l = &kit.look(cx).structure;
                const b = self.b;
                const at = for (self.pane.is.pane.tabs.items, 0..) |t, i| {
                    if (state.same(t, tab)) break i;
                } else return null;
                box.class = state.classes(cx, box.class, &.{&l.dock_tab});
                box.drag = .of(cx, Carried{ .dock = b.d, .tab = tab });
                box.on_drag_over = .on(cx, b, overTab, .{ self.pane, at });
                box.on_key_down = .on(cx, b, keys, .{ self.pane, at, box.on_key_down });
                const drop = b.d.drop orelse return null;
                if (drop.pane != self.pane or drop.side != .middle) return null;
                const to = drop.at orelse return null;
                const last = at + 1 == self.pane.is.pane.tabs.items.len;
                if (to != at and !(last and to == at + 1)) return null;
                return ui.div(cx, .{ .class = &.{if (to == at) &l.dock_before else &l.dock_after} });
            }
        };

        fn focusKey(d: *const Dock(T), tab: T) Element.Key {
            const k = Element.Key.of(.{ "dock-tab", @intFromPtr(d) }).with(tab);
            return @fromBackingInt(@backingInt(k) & ~@as(u64, 1) | 2);
        }

        fn node(b: *B, cx: *RenderCx, n: *Node) *Element {
            const s = switch (n.is) {
                .pane => return b.pane(cx, n),
                .split => |*s| s,
            };
            return kit.splitPane(cx, .{
                .key = .of(@intFromPtr(n)),
                .bind = &s.share,
                .on_change = if (b.opts.on_change != null) .on(cx, b, sized, .{}) else null,
                .share = true,
                .vertical = s.stacked,
                .min = b.opts.min[@intFromBool(s.stacked)],
                .min_end = b.opts.min[@intFromBool(s.stacked)],
                .label = "Panes",
                .style = .{ .flex_grow = 1, .flex_basis = .px(0) },
            }, b.node(cx, s.kids[0]), b.node(cx, s.kids[1]));
        }

        fn pane(b: *B, cx: *RenderCx, n: *Node) *Element {
            const l = &kit.look(cx).structure;
            const p = &n.is.pane;
            const list = p.tabs.items;
            const shown = cx.build.arena.alloc(tabs_mod.Tab(T), list.len) catch {
                cx.build.failed = true;
                return @constCast(ui.none);
            };
            for (shown, list) |*to, t| {
                const x: Tab = methods.tab(b.ctx, t);
                to.* = .{ .value = t, .text = x.text, .icon = x.icon, .closes = x.closes };
            }
            const active: ?T = if (p.active < list.len) list[p.active] else null;
            const row = tabs_mod.build(cx, T, .{
                .key = .of(.{ "tabs", @intFromPtr(n) }),
                .tabs = shown,
                .value = active,
                .on_change = .on(cx, b, picked, .{}),
                .on_close = if (b.opts.closes) .on(cx, b, closed, .{}) else null,
                .class = &.{&l.dock_tabs},
            }, Dresser{ .b = b, .pane = n });
            const drop: ?Dock(T).Drop = if (b.d.drop) |x| (if (x.pane == n) x else null) else null;
            const view = ui.div(cx, .{
                .class = &.{&l.dock_view},
                .a11y = .{ .role = .tab_panel, .label = if (active) |a| methods.tab(b.ctx, a).text else null },
                .on_drag_over = .on(cx, b, overView, .{n}),
            });
            if (active) |a| {
                // What a tab keeps stays with it, whichever pane it is in.
                const was = cx.scope;
                defer cx.scope = was;
                cx.scope = @backingInt(Element.Key.of(@intFromPtr(b.d)).with(a)) | 1;
                view.add(methods.view(b.ctx, cx, a));
            } else if (@hasField(@TypeOf(methods), "empty")) view.add(methods.empty(b.ctx, cx));
            if (drop) |x| if (x.at == null) view.add(ui.div(cx, .{ .key = .of("drop"), .class = &.{&l.dock_drop}, .style = switch (x.side) {
                .middle => .{},
                .left => .{ .inset = .{ .right = .pct(50) } },
                .right => .{ .inset = .{ .left = .pct(50) } },
                .top => .{ .inset = .{ .bottom = .pct(50) } },
                .bottom => .{ .inset = .{ .top = .pct(50) } },
            } }));
            return ui.div(cx, .{
                .key = .of(.{ "pane", @intFromPtr(n) }),
                .class = &.{&l.dock_pane},
                .on_mouse_down_capture = .on(cx, b, used, .{n}),
                .drops = &.{.on(cx, b, dropped, .{n})},
                .on_drag_leave = .on(cx, b, left, .{n}),
            }).children(.{ row, view });
        }

        fn used(b: *B, _: *element.MouseEvent, n: *Node) void {
            if (!b.d.holds(n)) return;
            b.d.current = n;
        }

        fn sized(b: *B) void {
            b.tellChange();
        }

        fn tellChange(b: *B) void {
            if (b.opts.on_change) |h| h.call(b.d);
        }

        fn changed(b: *B, cx: *EventCx) void {
            cx.notify();
            b.tellChange();
        }

        fn picked(b: *B, cx: *EventCx, e: *state.Change(T)) void {
            if (b.d.show(e.value)) b.changed(cx);
        }

        fn closed(b: *B, cx: *EventCx, e: *state.Change(T)) void {
            b.d.close(cx.app, e.value);
            b.changed(cx);
            if (b.opts.on_close) |h| h.call(e);
        }

        fn aim(b: *B, cx: *EventCx, to: ?Dock(T).Drop) void {
            if (std.meta.eql(b.d.drop, to)) return;
            b.d.drop = to;
            cx.notify();
        }

        fn overTab(b: *B, cx: *EventCx, e: *element.dragging.DragEvent, n: *Node, at: usize) void {
            const what = e.as(Carried) orelse return;
            if (what.dock != b.d or !b.d.holds(n)) return;
            b.aim(cx, .{ .pane = n, .at = at + @intFromBool(e.local[0] > e.size[0] / 2) });
        }

        /// Near a side it splits the pane there, else it joins the tabs.
        fn overView(b: *B, cx: *EventCx, e: *element.dragging.DragEvent, n: *Node) void {
            const what = e.as(Carried) orelse return;
            if (what.dock != b.d or !b.d.holds(n)) return;
            const x = e.local[0] / @max(1, e.size[0]);
            const y = e.local[1] / @max(1, e.size[1]);
            const near = [_]f32{ x, 1 - x, y, 1 - y };
            const i = std.mem.findMin(f32, &near);
            const alone = n.is.pane.tabs.items.len == 1 and state.same(n.is.pane.tabs.items[0], what.tab);
            const side: Side = if (near[i] > 0.25 or alone) .middle else ([_]Side{ .left, .right, .top, .bottom })[i];
            b.aim(cx, .{ .pane = n, .side = side });
        }

        fn left(b: *B, cx: *EventCx, n: *Node) void {
            if (b.d.drop) |x| if (x.pane == n) b.aim(cx, null);
        }

        fn dropped(b: *B, cx: *EventCx, d: *const element.dragging.Drop(Carried), n: *Node) void {
            const to = b.d.drop orelse Dock(T).Drop{ .pane = n };
            b.d.drop = null;
            cx.notify();
            if (d.item.dock != b.d or !b.d.holds(n)) return;
            b.d.put(cx.app.gpa, d.item.tab, n, to.side, to.at orelse n.is.pane.tabs.items.len) catch return;
            b.changed(cx);
        }

        fn keys(b: *B, cx: *EventCx, e: *element.KeyEvent, n: *Node, at: usize, first: ?element.Handler(element.KeyEvent)) void {
            if (first) |h| {
                h.call(e);
                if (!e.propagate) return;
            }
            if (!e.mods.alt or e.mods.ctrl or e.mods.super) return;
            const side: Side = switch (e.code) {
                .left => .left,
                .right => .right,
                .up => .top,
                .down => .bottom,
                else => return,
            };
            if (!b.d.holds(n) or at >= n.is.pane.tabs.items.len) return;
            const tab = n.is.pane.tabs.items[at];
            const gpa = cx.app.gpa;
            if (!e.mods.shift) {
                if (side != .left and side != .right) return;
                e.stop();
                if (side == .left and at == 0) return;
                b.d.put(gpa, tab, n, .middle, if (side == .left) at - 1 else at + 2) catch return;
            } else {
                e.stop();
                const only = n.is.pane.tabs.items.len == 1;
                if (Dock(T).beside(n, side)) |to| {
                    b.d.put(gpa, tab, to, .middle, to.is.pane.tabs.items.len) catch return;
                } else if (!only) b.d.put(gpa, tab, n, side, 0) catch return else return;
            }
            b.changed(cx);
            cx.focus(focusKey(b.d, tab));
        }
    };
}
