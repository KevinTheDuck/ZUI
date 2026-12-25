//! A virtualized tree. The app identifies nodes by id and provides the children of each node, and
//! the tree stores which nodes are expanded. Keyboard: Right expands a node or moves to its first
//! child, Left collapses it or moves to its parent, and Enter toggles a branch or activates a leaf.
//!
//!   files: kit.Tree = .{},   // released with `deinit`
//!
//!   kit.tree(cx, .{ .tree = &self.files, .label = "Files", .on_activate = .on(cx, self, openFile, .{}) }, self,
//!       .{ .children = inFolder, .branch = isFolder, .row = fileRow })
//!
//!   fn inFolder(self: *Self, folder: ?u64) []const u64 { ... }           // null for the top
//!   fn isFolder(self: *Self, id: u64) bool { ... }                       // else: it has children
//!   fn fileRow(self: *Self, cx: *RenderCx, n: kit.Node) *Element { ... } // after the arrow
//!
//! `.box` wraps a row in a custom element, for drag and drop: `fn (self, cx, n: kit.Node, row:
//! *Element) *Element { return ui.div(cx, .{ .drops = ... }).child(row); }`.

const std = @import("std");
const style = @import("style");
const element = @import("element");
const App = @import("app").App;
const kit = @import("root.zig");
const list_mod = @import("list.zig");
const Selection = @import("Selection.zig");
const state = @import("state.zig");

const ui = element.ui;
const Element = element.Element;
const Handler = element.Handler;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;

pub const Node = struct {
    id: u64,
    /// The depth, starting at 0.
    depth: u16 = 0,
    /// Whether the node can have children.
    branch: bool = false,
    open: bool = false,
    /// The id of the parent, or null for a root node.
    parent: ?u64 = null,
    active: bool = false,
    selected: bool = false,
};

/// Sent when a node is expanded or collapsed. The app can load its children.
pub const Toggle = struct { id: u64, open: bool };

/// Deeper than this, nodes do not show: what is in itself would never end.
const max_depth = 512;

/// The state of a tree: expanded nodes, scroll position and active node.
pub const Tree = struct {
    list: list_mod.List = .{},
    open: std.AutoHashMapUnmanaged(u64, void) = .empty,
    /// The id of the active node.
    active: ?u64 = null,
    /// The visible nodes in display order, as of the last render.
    rows: std.ArrayList(Node) = .empty,

    pub fn deinit(self: *Tree, app: *App) void {
        self.list.deinit(app);
        self.open.deinit(app.gpa);
        self.rows.deinit(app.gpa);
        self.open = .empty;
        self.rows = .empty;
    }

    pub fn isOpen(self: *const Tree, id: u64) bool {
        return self.open.contains(id);
    }

    /// Expands or collapses a node. Call `cx.notify()` afterwards.
    pub fn setOpen(self: *Tree, gpa: std.mem.Allocator, id: u64, on: bool) error{OutOfMemory}!void {
        if (on) return self.open.put(gpa, id, {});
        _ = self.open.remove(id);
    }

    fn at(self: *const Tree, id: u64) ?usize {
        return for (self.rows.items, 0..) |r, i| {
            if (r.id == id) break i;
        } else null;
    }

    fn idAt(self: *const Tree, i: usize) u64 {
        return if (i < self.rows.items.len) self.rows.items[i].id else 0;
    }
};

pub const Options = struct {
    tree: ?*Tree = null,
    row_height: f32 = 28,
    /// The indentation of each level.
    indent: f32 = 14,
    /// Displays indentation guides.
    lines: bool = true,
    /// Enables the selection of multiple nodes and stores the selected ids.
    selection: ?*Selection = null,
    /// Called when the active node changes.
    on_select: ?Handler(Node) = null,
    /// Called when a leaf is activated with Enter or a double click.
    on_activate: ?Handler(Node) = null,
    on_toggle: ?Handler(Toggle) = null,
    /// Toggles a branch when any part of its row is clicked.
    click_opens: bool = false,
    /// Called with key events before the tree handles them.
    on_key_down: ?Handler(element.KeyEvent) = null,
    /// The accessible name. Copied.
    label: ?[]const u8 = null,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// The app's functions, for nodes of any kind.
const Methods = struct {
    children: *const fn (*anyopaque, ?u64) []const u64,
    branch: ?*const fn (*anyopaque, u64) bool,
    row: *const fn (*anyopaque, *RenderCx, Node) *Element,
    box: ?*const fn (*anyopaque, *RenderCx, Node, *Element) *Element,
};

/// What the rows need, in the memory of the render that showed the tree.
const Bound = struct {
    t: *Tree,
    ctx: *anyopaque,
    methods: Methods,
    opts: Options,

    /// Notes what shows, going down into what is open.
    fn lay(b: *const Bound, gpa: std.mem.Allocator, parent: ?u64, depth: u16) error{OutOfMemory}!void {
        for (b.methods.children(b.ctx, parent)) |id| {
            const branch = if (b.methods.branch) |f| f(b.ctx, id) else b.methods.children(b.ctx, id).len > 0;
            const open = branch and b.t.isOpen(id);
            try b.t.rows.append(gpa, .{ .id = id, .depth = depth, .branch = branch, .open = open, .parent = parent });
            if (open and depth < max_depth) try b.lay(gpa, id, depth + 1);
        }
    }

    fn row(b: *Bound, cx: *RenderCx, r: list_mod.Row) *Element {
        const all = kit.look(cx);
        const l = &all.data;
        const n = b.node(r.index, r.active, r.selected);
        const el = ui.div(cx, .{ .class = &.{&l.node}, .style = .{ .height = .px(b.opts.row_height) } });
        for (0..n.depth) |_| el.add(ui.div(cx, .{
            .class = if (b.opts.lines) &.{&l.indent} else &.{},
            .style = .{ .width = .px(b.opts.indent), .flex_shrink = 0, .margin = .{ .left = if (b.opts.lines) .px(8) else .px(0), .right = if (b.opts.lines) .px(-14) else .px(-6) } },
        }));
        _ = el.children(.{
            ui.div(cx, .{
                .class = if (n.open) &.{ &l.arrow, &l.arrow_open } else &.{&l.arrow},
                .on_mouse_down = if (n.branch) .on(cx, b, keep, .{}) else null,
                .on_click = if (n.branch) .on(cx, b, arrowClicked, .{n.id}) else null,
            }).child(if (n.branch) ui.icon(cx, .{}, all.right_icon, 14) else null),
            b.methods.row(b.ctx, cx, n),
        });
        return if (b.methods.box) |f| f(b.ctx, cx, n, el) else el;
    }

    fn node(b: *const Bound, i: usize, active: bool, selected: bool) Node {
        var n = b.t.rows.items[i];
        n.active = active;
        n.selected = selected;
        return n;
    }

    fn a11y(b: *Bound, i: usize) element.A11y {
        const n = b.t.rows.items[i];
        return .{ .level = @intCast(@min(n.depth + 1, 255)), .expanded = if (n.branch) n.open else null };
    }

    fn idOf(b: *Bound, i: usize) u64 {
        return b.t.idAt(i);
    }

    fn toggle(b: *Bound, cx: *EventCx, n: Node, on: bool) void {
        const t = b.t;
        t.setOpen(cx.app.gpa, n.id, on) catch return;
        // What was active in it no longer shows.
        if (!on) if (t.active) |a| {
            var up = t.at(a);
            while (up) |i| : (up = if (t.rows.items[i].parent) |p| t.at(p) else null) if (t.rows.items[i].id == n.id) {
                t.active = n.id;
                break;
            };
        };
        cx.notify();
        if (b.opts.on_toggle) |h| {
            var e: Toggle = .{ .id = n.id, .open = on };
            h.call(&e);
        }
    }

    fn arrowClicked(b: *Bound, cx: *EventCx, e: *element.MouseEvent, which: u64) void {
        e.stop();
        const i = b.t.at(which) orelse return;
        const n = b.t.rows.items[i];
        b.toggle(cx, n, !b.t.isOpen(which));
    }

    /// Opening a branch by its arrow does not pick it.
    fn keep(_: *Bound, e: *element.MouseEvent) void {
        e.stop();
    }

    fn chosen(b: *Bound, cx: *EventCx, e: *list_mod.Event) void {
        if (e.index >= b.t.rows.items.len) return;
        const n = b.t.rows.items[e.index];
        b.t.active = n.id;
        cx.notify();
        if (b.opts.on_select) |h| {
            var told = n;
            h.call(&told);
        }
    }

    fn activated(b: *Bound, cx: *EventCx, e: *list_mod.Event) void {
        if (e.index >= b.t.rows.items.len) return;
        const n = b.t.rows.items[e.index];
        // Its clicks did so already.
        if (n.branch) return if (!b.opts.click_opens) b.toggle(cx, n, !b.t.isOpen(n.id));
        if (b.opts.on_activate) |h| {
            var told = n;
            h.call(&told);
        }
    }

    fn keys(b: *Bound, cx: *EventCx, e: *element.KeyEvent) void {
        if (b.opts.on_key_down) |h| {
            h.call(e);
            if (!e.propagate) return;
        }
        if (@as(u8, @bitCast(e.mods)) != 0) return;
        const t = b.t;
        const i = t.at(t.active orelse return) orelse return;
        const n = t.rows.items[i];
        switch (e.code) {
            .right => if (n.branch and !n.open) b.toggle(cx, n, true) else if (n.open and i + 1 < t.rows.items.len and t.rows.items[i + 1].parent == n.id) b.go(cx, i + 1),
            .left => if (n.open) b.toggle(cx, n, false) else if (n.parent) |p| b.go(cx, t.at(p) orelse return),
            .enter => if (n.branch) b.toggle(cx, n, !n.open) else return,
            else => return,
        }
        e.stop();
    }

    fn go(b: *Bound, cx: *EventCx, i: usize) void {
        if (b.opts.selection) |s| s.only(cx.app.gpa, b.t.idAt(i)) catch return;
        b.t.list.active = i;
        b.t.list.scrollTo(i, .nearest);
        var e: list_mod.Event = .{ .index = i };
        b.chosen(cx, &e);
    }
};

/// Creates a tree. `methods.children(ctx, id)` returns the ids of the children of a node, with null
/// for the root nodes, and `methods.row(ctx, cx, node)` builds each visible row.
pub fn tree(cx: *RenderCx, opts: Options, ctx: anytype, comptime methods: anytype) *Element {
    const Ctx = @TypeOf(ctx);
    if (@typeInfo(Ctx) != .pointer) @compileError("kit.tree takes a pointer, as the view's `self`, for its nodes");
    const M = @TypeOf(methods);
    const S = struct {
        fn at(p: *anyopaque) Ctx {
            return @ptrCast(@alignCast(p));
        }
        fn children(p: *anyopaque, id: ?u64) []const u64 {
            return methods.children(at(p), id);
        }
        fn branch(p: *anyopaque, id: u64) bool {
            return methods.branch(at(p), id);
        }
        fn row(p: *anyopaque, c: *RenderCx, n: Node) *Element {
            return methods.row(at(p), c, n);
        }
        fn box(p: *anyopaque, c: *RenderCx, n: Node, row_el: *Element) *Element {
            return methods.box(at(p), c, n, row_el);
        }
    };
    return build(cx, opts, @ptrCast(@constCast(ctx)), .{
        .children = S.children,
        .branch = if (@hasField(M, "branch")) S.branch else null,
        .row = S.row,
        .box = if (@hasField(M, "box")) S.box else null,
    }) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
}

fn build(cx: *RenderCx, opts: Options, ctx: *anyopaque, methods: Methods) error{OutOfMemory}!*Element {
    const t = opts.tree orelse cx.state(Tree, opts.key);
    const b = try cx.build.arena.create(Bound);
    b.* = .{ .t = t, .ctx = ctx, .methods = methods, .opts = opts };
    t.rows.clearRetainingCapacity();
    try b.lay(cx.app.gpa, null, 0);
    // By its id: rows over it may have come or gone.
    t.list.active = if (t.active) |a| t.at(a) else null;
    return list_mod.list(cx, .{
        .count = t.rows.items.len,
        .list = &t.list,
        .row_height = opts.row_height,
        .kind = .tree,
        .selection = opts.selection,
        .id = .of(b, Bound.idOf),
        .row_a11y = .of(b, Bound.a11y),
        .on_select = .on(cx, b, Bound.chosen, .{}),
        .on_activate = .on(cx, b, Bound.activated, .{}),
        .on_key_down = .on(cx, b, Bound.keys, .{}),
        .label = opts.label,
        .key = opts.key,
        .class = state.classes(cx, &.{&kit.look(cx).data.tree}, opts.class),
        .style = opts.style,
    }, b, Bound.row);
}
