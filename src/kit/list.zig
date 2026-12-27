//! A virtualized list that builds only the visible rows. Rows have a fixed `row_height`, or are
//! measured as they come into view. The scroll position is preserved when rows above the visible
//! ones are measured or inserted. If `on_select` or `on_activate` is set, arrow keys, Page Up, Page
//! Down, Home and End move the active row, and Enter or a double click activates it.
//!
//!   kit.list(cx, .{ .count = self.files.len, .row_height = .px(28), .list = &self.file_list }, self, Self.fileRow)
//!
//!   fn fileRow(self: *Self, cx: *RenderCx, r: kit.Row) *Element {
//!       return ui.div(cx, .{ .class = &.{&cls.file} }).children(.{self.files[r.index].name});
//!   }
//!
//! `.columns` arranges the items in a grid. `.groups` adds sticky headers. `.direction` creates a
//! horizontal list.
//!
//! Rows are rendered by the list's own view, so scrolling does not render the view that contains
//! the list. Handlers bound in a row notify the containing view.

const std = @import("std");
const style = @import("style");
const element = @import("element");
const App = @import("app").App;
const kit = @import("root.zig");
const Lines = @import("Lines.zig");
const Selection = @import("Selection.zig");
const state = @import("state.zig");
const KeyCode = @import("core").event.KeyCode;

const ui = element.ui;
const Element = element.Element;
const Handler = element.Handler;
const Virtual = element.Virtual;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;

pub const Scroll = element.Scroll;

/// The argument of the row function.
pub const Row = struct {
    /// The index among all rows, excluding headers.
    index: usize,
    /// The index of the group, if `groups` is set.
    group: usize = 0,
    nth: usize = 0,
    /// Whether to build the header of `group` instead of a row.
    header: bool = false,
    /// Whether to build the list header instead of a row. See `ListOptions.head`.
    head: bool = false,
    /// Whether the row is active.
    active: bool = false,
    /// Whether the row is selected.
    selected: bool = false,
};

/// Returns the id of a row by its index: `.id = .of(self, Self.fileId)`.
pub const RowId = struct {
    ctx: *const anyopaque,
    f: *const fn (*const anyopaque, usize) u64,

    pub fn of(ptr: anytype, comptime f: fn (@TypeOf(ptr), usize) u64) RowId {
        return .{ .ctx = @ptrCast(ptr), .f = struct {
            fn call(ctx: *const anyopaque, i: usize) u64 {
                return f(@ptrCast(@alignCast(@constCast(ctx))), i);
            }
        }.call };
    }
};

/// Returns additional accessibility properties of a row by its index, such as its level in a tree.
pub const RowA11y = struct {
    ctx: *const anyopaque,
    f: *const fn (*const anyopaque, usize) element.A11y,

    pub fn of(ptr: anytype, comptime f: fn (@TypeOf(ptr), usize) element.A11y) RowA11y {
        return .{ .ctx = @ptrCast(ptr), .f = struct {
            fn call(ctx: *const anyopaque, i: usize) element.A11y {
                return f(@ptrCast(@alignCast(@constCast(ctx))), i);
            }
        }.call };
    }
};

/// What a list is to assistive technology.
pub const Kind = enum { list, table, tree };

/// Sent when a row is selected or activated.
pub const Event = struct { index: usize, group: usize = 0, nth: usize = 0 };

pub const Align = enum {
    /// The smallest distance that makes the row fully visible.
    nearest,
    start,
    center,
    end,
};

pub const Direction = enum { down, across };

pub const Columns = union(enum) {
    exactly: u32,
    /// As many columns as fit with this minimum width.
    at_least: style.Len,
};

/// The state of a list: its scroll position, row heights and active row. Store it in the view to
/// control the list from code, and release it with `deinit`.
pub const List = struct {
    scroll: Scroll = .{},
    /// The row heights and the range of visible rows.
    rows: ?Virtual = null,
    lines: Lines = .{},
    /// The index of the active row. Can be set by the app.
    active: ?usize = null,
    /// The number of rows in the last render.
    count: usize = 0,
    on_select: ?Handler(Event) = null,
    on_activate: ?Handler(Event) = null,
    selection: ?*Selection = null,
    id: ?RowId = null,
    /// A scroll request made before layout.
    pending: ?Pending = null,
    /// The row whose position is preserved after `splice`.
    hold: ?Top = null,
    /// The last measured header height, used as an estimate for others.
    header: f32 = 0,
    gap: f32 = 0,

    const Pending = struct { index: usize, how: Align };
    /// What is at the start of the box: a row's line, or the header over it.
    const Top = struct { row: u32, header: bool };

    /// Returns the id of row `i`. Defaults to its index.
    pub fn idOf(self: *const List, i: usize) u64 {
        return if (self.id) |id| id.f(id.ctx, i) else i;
    }

    pub fn deinit(self: *List, app: *App) void {
        if (self.rows) |*v| v.deinit();
        self.rows = null;
        self.lines.deinit(app.gpa);
        self.lines = .{};
    }

    /// Scrolls row `index` into view. Call `cx.notify()` afterwards.
    pub fn scrollTo(self: *List, index: usize, how: Align) void {
        const v = if (self.rows) |*v| v else null;
        if (v == null or v.?.count == 0 or self.lines.rows() == 0 or self.scroll.client[v.?.axis] <= 0) {
            self.pending = .{ .index = index, .how = how };
            return;
        }
        const heights = v.?;
        seeHeaders(self, heights);
        const a = heights.axis;
        const row: u32 = @intCast(@min(index, self.lines.rows() - 1));
        const i = self.lines.lineOf(row);
        const h = heights.height(i) - if (i + 1 < heights.count) self.gap else 0;
        const t: f32 = @as(f32, @floatCast(heights.top(i))) + heights.lead;
        // The header covers what is at the start.
        const over = (heights.head orelse 0) + if (self.lines.headers) heights.height(self.lines.startOf(self.lines.groupOf(row))) else 0;
        const c = self.scroll.client[a];
        const at = self.scroll.target()[a];
        const y = switch (how) {
            .start => t - over,
            .end => t + h - c,
            .center => t + h / 2 - c / 2,
            .nearest => if (t - over < at) t - over else if (t + h > at + c) t + h - c else return,
        };
        // Layout clamps it, once it knows how far the rows reach; and holds the row where it
        // puts it while rows above it, not measured yet, turn out other than taken.
        self.scroll.motion = null;
        self.scroll.glide = null;
        self.scroll.offset[a] = @max(0, y);
        heights.anchor = .{ .index = i, .top = heights.top(i) };
        self.pending = null;
    }

    /// Reports that `removed` rows at index `at` were replaced with `added` rows. Call it before
    /// the next render to preserve the position of the visible rows. Not required for changes at
    /// the end of the list.
    pub fn splice(self: *List, at: usize, removed: usize, added: usize) error{OutOfMemory}!void {
        // Before its first render it holds no rows yet: there is nothing to keep in place.
        if (at > self.count or removed > self.count - at) return;
        if (self.lines.plain()) {
            if (self.rows) |*v| try v.splice(@intCast(at), @intCast(removed), @intCast(added));
        } else if (self.hold orelse self.topNow()) |t| {
            // Groups and lines are another matter: the next render puts it back.
            const row = if (t.row < at) t.row else if (t.row - at >= removed) t.row - removed + added else at;
            self.hold = .{ .row = @intCast(row), .header = t.header };
        }
        if (self.active) |a| {
            if (a >= at and a - at >= removed) self.active = a - removed + added else if (a >= at) self.active = null;
        }
        self.count = self.count - removed + added;
    }

    fn topNow(self: *const List) ?Top {
        const v = if (self.rows) |*v| v else return null;
        if (v.count == 0 or v.count != self.lines.count()) return null;
        const line = self.lines.lineAt(topLine(self, v));
        return .{ .row = line.first, .header = line.header };
    }
};

pub const Options = struct {
    /// The number of rows. Ignored if `groups` is set.
    count: usize = 0,
    /// The number of rows in each group. The row function builds a sticky header for each group
    /// when `row.header` is true.
    groups: ?[]const usize = null,
    /// The number of items per row, which share the available width.
    columns: Columns = .{ .exactly = 1 },
    /// The space between rows and between columns.
    gap: style.Len = .zero,
    direction: Direction = .down,
    /// The height of every row. When null, rows are measured.
    row_height: ?style.Len = null,
    /// The width of every row in a horizontal list.
    row_width: ?style.Len = null,
    /// The estimated height of rows that have not been measured, or their width in a horizontal
    /// list.
    estimate: style.Len = .px(32),
    list: ?*List = null,
    /// Keeps the list scrolled to the end when rows are added, unless the user scrolls away. The
    /// initial position is the end.
    stick_to_end: bool = false,
    bars: kit.ScrollBars = .auto,
    /// Called when the active row changes.
    on_select: ?Handler(Event) = null,
    /// Called when the active row is activated with Enter or a double click.
    on_activate: ?Handler(Event) = null,
    /// Enables the selection of multiple rows and stores the selected ids.
    selection: ?*Selection = null,
    /// Provides the ids used by `selection`. Defaults to row indices.
    id: ?RowId = null,
    row_a11y: ?RowA11y = null,
    /// Adds a sticky header above all rows. The row function builds it when `row.head` is true.
    head: bool = false,
    /// The minimum width of the rows. The list scrolls horizontally if it is narrower. In a
    /// horizontal list, the minimum height.
    room: ?style.Len = null,
    /// Called with key events before the list handles them. `e.stop()` prevents the list from
    /// handling the event.
    on_key_down: ?Handler(element.KeyEvent) = null,
    kind: Kind = .list,
    /// The accessible name. Copied.
    label: ?[]const u8 = null,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,

    fn picks(o: *const Options) bool {
        return o.on_select != null or o.on_activate != null or o.selection != null;
    }
};

/// Creates a list. `row(ctx, cx, r)` builds each visible row, where `r` is a `kit.Row`.
pub fn list(cx: *RenderCx, opts: Options, ctx: anytype, comptime row: fn (@TypeOf(ctx), *RenderCx, Row) *Element) *Element {
    const Ctx = @TypeOf(ctx);
    const S = struct {
        fn build(p: *anyopaque, c: *RenderCx, r: Row) *Element {
            return row(@ptrCast(@alignCast(p)), c, r);
        }
    };
    if (@typeInfo(Ctx) != .pointer) @compileError("kit.list takes a pointer, as the view's `self`, for its rows");
    const ls = opts.list orelse cx.state(List, opts.key);
    const key = if (opts.key != .none) opts.key else Element.Key.of(@intFromPtr(ls));
    // The list renders after this render returns, and alone as it scrolls: what the options
    // point at is copied into this render's memory, which lasts until the next.
    var kept = opts;
    const arena = cx.build.arena;
    kept.label = if (opts.label) |l| arena.dupe(u8, l) catch null else null;
    kept.groups = if (opts.groups) |g| arena.dupe(usize, g) catch &.{} else null;
    kept.class = arena.dupe(*const style.Style, opts.class) catch &.{};
    kept.style = if (opts.style) |st| style.deep_copy.copy(arena, st) catch null else null;
    return cx.mountHosted(key, ListView, .{
        .props = .{
            // First, so a render of the view that shows it tells at once.
            .renders = cx.renders(),
            .ctx = @ptrCast(@constCast(ctx)),
            .row = S.build,
            .list = ls,
            .key = key,
            .opts = kept,
        },
    });
}

const ListView = struct {
    props: Props,

    const Props = struct {
        renders: u64,
        ctx: *anyopaque,
        row: *const fn (*anyopaque, *RenderCx, Row) *Element,
        list: *List,
        key: Element.Key,
        opts: Options,
    };

    pub fn render(self: *ListView, cx: *RenderCx) *Element {
        const p = &self.props;
        const o = &p.opts;
        const ls = p.list;
        const l = kit.look(cx);
        const sizes: Sizes = .of(cx, o);
        const v = rowsOf(cx, ls, o, sizes) orelse {
            cx.build.failed = true;
            return @constCast(ui.none);
        };
        const n: usize = ls.lines.rows();
        v.view = @backingInt(cx.view);
        ls.count = n;
        ls.on_select = o.on_select;
        ls.on_activate = o.on_activate;
        ls.selection = o.selection;
        ls.id = o.id;
        if (!o.head) v.head = null else if (v.head == null) v.head = 0;
        ls.scroll.stick_end = o.stick_to_end;
        ls.scroll.virtual = v;
        if (ls.active) |a| if (a >= n) {
            ls.active = if (n > 0) n - 1 else null;
        };
        if (ls.pending) |pd| ls.scrollTo(pd.index, pd.how);
        const down = o.direction == .down;
        const client = if (ls.scroll.client[v.axis] > 0) ls.scroll.client[v.axis] else cx.windowSize()[v.axis];
        const range = v.rangeFor(ls.scroll.offset[v.axis] - v.lead, client);
        v.first = range[0];
        v.end = range[1];
        const b: Builder = .{ .cx = cx, .p = p, .v = v, .l = l, .sizes = sizes, .picks = o.picks() };
        const root = ui.div(cx, .{
            .key = p.key,
            .focus = if (b.picks) p.key else .none,
            .scroll = &ls.scroll,
            .class = state.classes(cx, &.{
                &l.scroll_view,
                if (down) &l.scroll_vertical else &l.scroll_horizontal,
                switch (o.bars) {
                    .auto => &l.scroll_bars_auto,
                    .always => &l.scroll_bars_always,
                    .none => &l.scroll_bars_none,
                },
                if (o.room != null) (if (down) &scrolls_across else &scrolls_down) else &l.list,
            }, o.class),
            .style = o.style,
            .a11y = .{
                .role = switch (o.kind) {
                    .list => if (b.picks) .list_box else .list,
                    .table => if (b.picks) .grid else .table,
                    .tree => .tree,
                },
                .label = o.label,
            },
            .on_key_down = if (b.picks) .on(cx, ls, keyed, .{o.on_key_down}) else o.on_key_down,
        });
        const scope_was = cx.scope;
        defer cx.scope = scope_was;
        if (o.head) {
            cx.scope = b.scope("head");
            root.add(ui.div(cx, .{ .key = .of("head"), .style = b.wide(.{}), .class = &.{&l.list_head} }).child(p.row(p.ctx, cx, .{ .index = 0, .head = true })));
        }
        v.sections.clearRetainingCapacity();
        if (!ls.lines.headers or v.first == v.end) {
            root.add(b.spacer(0, v.first));
            for (v.first..v.end) |i| root.add(b.line(@intCast(i)));
            root.add(b.spacer(v.end, v.count));
            return root;
        }
        const groups = [2]u32{ ls.lines.lineAt(v.first).group, ls.lines.lineAt(v.end - 1).group + 1 };
        v.sections.ensureTotalCapacity(cx.app.gpa, groups[1] - groups[0]) catch {
            cx.build.failed = true;
            return root;
        };
        root.add(b.spacer(0, ls.lines.startOf(groups[0])));
        for (groups[0]..groups[1]) |g| root.add(b.section(@intCast(g)));
        root.add(b.spacer(ls.lines.startOf(groups[1]), v.count));
        return root;
    }
};

/// The options' lengths in pixels.
const Sizes = struct {
    gap: f32,
    /// Along the list.
    row: ?f32,
    estimate: f32,
    room: ?f32,

    fn of(cx: *RenderCx, o: *const Options) Sizes {
        const row = if (o.direction == .down) o.row_height else o.row_width;
        return .{
            .gap = @max(0, cx.pixels(o.gap)),
            .row = if (row) |r| cx.pixels(r) else null,
            .estimate = cx.pixels(o.estimate),
            .room = if (o.room) |r| cx.pixels(r) else null,
        };
    }
};

const Builder = struct {
    cx: *RenderCx,
    p: *const ListView.Props,
    v: *Virtual,
    l: *const kit.Look,
    sizes: Sizes,
    picks: bool,

    /// `st`, as wide as the rows are asked to be.
    fn wide(b: Builder, st: style.Style) style.Style {
        const w = b.sizes.room orelse return st;
        var out = st;
        if (b.v.axis == 1) out.min_width = .px(w) else out.min_height = .px(w);
        return out;
    }

    /// In place of lines `from` to `to`. The gap after the last line is no part of the list.
    fn spacer(b: Builder, from: u32, to: u32) *Element {
        const gap = if (to == b.v.count and to > from) b.sizes.gap else 0;
        const n: f32 = @floatCast(@max(0, b.v.top(to) - b.v.top(from) - gap));
        return ui.div(b.cx, .{ .style = if (b.v.axis == 1) .{ .height = .px(n), .flex_shrink = 0 } else .{ .width = .px(n), .flex_shrink = 0 } });
    }

    /// Group `g`: its header, and those of its lines that are built.
    fn section(b: Builder, g: u32) *Element {
        const lines = &b.p.list.lines;
        const header = lines.startOf(g);
        const end = lines.startOf(g + 1);
        const first = std.math.clamp(b.v.first, header + 1, end);
        const last = std.math.clamp(b.v.end, first, end);
        b.v.sections.appendAssumeCapacity(.{ .header = header, .first = first, .end = last });
        const box = ui.div(b.cx, .{
            .key = .of(.{ "group", g }),
            .style = b.wide(.{ .display = .flex, .flex_direction = if (b.v.axis == 1) .column else .row, .flex_shrink = 0 }),
            .a11y = .{ .role = .group },
        });
        box.add(b.line(header));
        box.add(b.spacer(header + 1, first));
        for (first..last) |i| box.add(b.line(@intCast(i)));
        box.add(b.spacer(last, end));
        return box;
    }

    fn line(b: Builder, i: u32) *Element {
        const cx = b.cx;
        const lines = &b.p.list.lines;
        const at = lines.lineAt(i);
        const down = b.v.axis == 1;
        const size = if (at.header) null else b.sizes.row;
        const gap = b.sizes.gap;
        var st: style.Style = if (size) |h| (if (down) .{ .height = .px(h) } else .{ .width = .px(h) }) else .{};
        st = b.wide(st);
        if (gap > 0 and i + 1 < b.v.count) st.margin = if (down) .{ .bottom = .px(gap) } else .{ .right = .px(gap) };
        if (at.header) {
            cx.scope = b.scope(.{ "header", at.group });
            return ui.div(cx, .{ .key = .of(.{ "header", at.group }), .style = st, .class = &.{&b.l.list_header} })
                .child(b.p.row(b.p.ctx, cx, .{ .index = at.first, .group = at.group, .header = true }));
        }
        if (lines.across == 1) return b.row(at.first, at.group, st);
        if (gap > 0) st.gap = .px(gap);
        if (!down) st.flex_direction = .column;
        const box = ui.div(cx, .{ .key = .of(.{ "line", i }), .style = st, .class = &.{&b.l.list_line} });
        const cell: style.Style = .{ .flex_grow = 1, .flex_basis = .px(0), .min_width = .px(0), .min_height = .px(0) };
        for (at.first..at.first + at.len) |r| box.add(b.row(@intCast(r), at.group, cell));
        // The last line's rows are as wide as the others'.
        for (at.len..lines.across) |_| box.add(ui.div(cx, .{ .style = cell }));
        return box;
    }

    fn row(b: Builder, i: u32, group: u32, st: style.Style) *Element {
        const cx = b.cx;
        const ls = b.p.list;
        const active = ls.active == i;
        const several = b.p.opts.selection != null;
        const on = if (b.p.opts.selection) |s| s.has(ls.idOf(i)) else active;
        cx.scope = b.scope(@as(usize, i));
        const content = b.p.row(b.p.ctx, cx, .{ .index = i, .group = group, .nth = i - ls.lines.firstOf(group), .active = active, .selected = on });
        var a11y: element.A11y = if (b.p.opts.row_a11y) |f| f.f(f.ctx, i) else .{};
        a11y.role = switch (b.p.opts.kind) {
            .list => if (b.picks) .option else .list_item,
            .table => .row,
            .tree => .tree_item,
        };
        a11y.focusable = false;
        a11y.active = active and b.picks;
        a11y.position = i + 1;
        a11y.count = @intCast(b.p.opts.count);
        a11y.toggled = if (!b.picks) null else if (on) .on else .off;
        return ui.div(cx, .{
            .key = .of(@as(usize, i)),
            .selected = on,
            .style = st,
            .class = if (!b.picks) &.{&b.l.list_row} else if (several and active) &.{ &b.l.list_row, &b.l.list_row_picks, &b.l.list_row_active } else &.{ &b.l.list_row, &b.l.list_row_picks },
            .a11y = a11y,
            .on_mouse_down = if (several) .on(cx, ls, pressed, .{@as(usize, i)}) else null,
            .on_click = if (b.picks) .on(cx, ls, clicked, .{@as(usize, i)}) else null,
        }).child(content);
    }

    /// Keeps the state of what is in one row apart from another's.
    fn scope(b: Builder, name: anytype) u64 {
        return std.hash.Wyhash.hash(@intFromPtr(b.p.list), std.mem.asBytes(&@backingInt(Element.Key.of(name)))) | 1;
    }
};

const scrolls_across: style.Style = .{ .name = "kit-list", .overflow_x = .auto };
const scrolls_down: style.Style = .{ .name = "kit-list", .overflow_y = .auto };

fn topLine(ls: *const List, v: *const Virtual) u32 {
    return v.indexAt(@max(0, ls.scroll.offset[v.axis] - v.lead));
}

/// The list's lines and their heights, set up for this render.
fn rowsOf(cx: *RenderCx, ls: *List, o: *const Options, sizes: Sizes) ?*Virtual {
    const gpa = cx.app.gpa;
    const size = sizes.row;
    const uniform = size != null and o.groups == null;
    const gap = sizes.gap;
    // Rows guessed to have no height would all show at once.
    const est = (size orelse if (sizes.estimate >= 1) sizes.estimate else 1) + gap;
    const axis: u1 = if (o.direction == .down) 1 else 0;
    if (ls.rows) |*v| if (v.uniform != uniform or v.axis != axis or (uniform and v.estimate != est)) {
        v.deinit();
        ls.rows = null;
    };
    const fresh = ls.rows == null;
    if (fresh) ls.rows = .{ .gpa = gpa, .uniform = uniform, .estimate = est, .axis = axis };
    const v = &ls.rows.?;
    if (!uniform and v.estimate != est) {
        v.estimate = est;
        v.forget();
    }
    v.fit = switch (o.columns) {
        .exactly => null,
        .at_least => |w| .{ .least = cx.pixels(w), .gap = gap },
    };
    const across = if (v.fit) |*f| blk: {
        f.built = f.in(if (v.room > 0) v.room else cx.windowSize()[1 - axis]);
        break :blk f.built;
    } else @max(1, o.columns.exactly);

    // Rows wrap otherwise at another width: measure them again as they show.
    const resized = !uniform and v.width > 0 and v.rewraps();
    if (v.room > 0) v.width = v.room;

    const was_plain = ls.lines.plain();
    const top = ls.hold orelse ls.topNow();
    const was = v.top(topLine(ls, v));
    ls.hold = null;
    ls.gap = gap;
    const moved = ls.lines.set(gpa, o.count, o.groups, across) catch return null;
    v.setCount(ls.lines.count()) catch return null;
    if (ls.lines.plain() and was_plain) {
        if (resized) v.forget();
        return v;
    }
    if (!moved and !resized and !fresh) {
        seeHeaders(ls, v);
        return v;
    }
    if (!uniform) {
        // Known sizes need no measuring; the rest is guessed, headers after the last one seen.
        @memset(v.measured.items, if (size) |h| h + gap else null);
        if (ls.lines.headers) for (0..ls.lines.groups()) |g| {
            v.measured.items[ls.lines.startOf(@intCast(g))] = if (ls.header > 0) ls.header else null;
        };
        v.rebuild();
    }
    // The row that was at the top stays there, wherever its line went.
    if (top) |t| if (ls.lines.rows() > 0) {
        const row = @min(t.row, ls.lines.rows() - 1);
        const line = if (t.header and ls.lines.headers) ls.lines.startOf(ls.lines.groupOf(row)) else ls.lines.lineOf(row);
        v.anchor = .{ .index = line, .top = v.top(line) };
        if (ls.scroll.offset[axis] > 0) ls.scroll.shift(axis, @floatCast(v.top(line) - was));
    };
    return v;
}

/// Takes headers not seen yet to be as tall as one that was.
fn seeHeaders(ls: *List, v: *Virtual) void {
    if (!ls.lines.headers or v.sections.items.len == 0) return;
    const h = v.height(v.sections.items[0].header);
    if (@abs(h - ls.header) < 0.01) return;
    ls.header = h;
    for (0..ls.lines.groups()) |g| {
        const line = ls.lines.startOf(@intCast(g));
        if (v.measured.items[line] == null) _ = v.measure(line, h);
    }
}

fn eventOf(ls: *const List, i: usize) Event {
    const g = ls.lines.groupOf(@intCast(i));
    return .{ .index = i, .group = g, .nth = i - ls.lines.firstOf(g) };
}

fn pick(ls: *List, cx: *EventCx, i: usize) void {
    if (ls.active == i) return;
    ls.active = i;
    ls.scrollTo(i, .nearest);
    cx.notify();
    if (ls.on_select) |h| {
        var e = eventOf(ls, i);
        h.call(&e);
    }
}

fn activate(ls: *List, i: usize) void {
    if (ls.on_activate) |h| {
        var e = eventOf(ls, i);
        h.call(&e);
    }
}

/// Picks what is not picked yet as it is pressed, so that dragging it, or its menu, is about
/// it; what is waits for the click, so that all that is picked can be dragged.
fn pressed(ls: *List, cx: *EventCx, e: *element.MouseEvent, i: usize) void {
    const s = ls.selection orelse return;
    if (i >= ls.count or e.mods.shift or e.mods.primary() or s.has(ls.idOf(i))) return;
    s.only(cx.app, ls.idOf(i)) catch return;
    pick(ls, cx, i);
    cx.notify();
}

fn clicked(ls: *List, cx: *EventCx, e: *element.MouseEvent, i: usize) void {
    if (i >= ls.count) return;
    if (ls.selection) |s| {
        if (e.mods.shift) extend(ls, s, cx, i, e.mods.primary()) else if (e.mods.primary())
            s.toggle(cx.app, ls.idOf(i)) catch return
        else
            s.only(cx.app, ls.idOf(i)) catch return;
        cx.notify();
    }
    pick(ls, cx, i);
    if (e.clicks == 2) activate(ls, i);
}

/// Picks from the anchor's row to `i`, and nothing else unless `keep`.
fn extend(ls: *const List, s: *Selection, cx: *EventCx, i: usize, keep: bool) void {
    const anchor = s.anchor orelse if (ls.active) |a| ls.idOf(@min(a, ls.count - 1)) else ls.idOf(i);
    const from = for (0..ls.count) |k| {
        if (ls.idOf(k) == anchor) break k;
    } else i;
    if (!keep) s.ids.clearRetainingCapacity();
    s.anchor = ls.idOf(from);
    for (@min(from, i)..@max(from, i) + 1) |k| s.add(cx.app, ls.idOf(k)) catch return;
}

fn keyed(ls: *List, cx: *EventCx, e: *element.KeyEvent, first: ?Handler(element.KeyEvent)) void {
    if (first) |h| {
        h.call(e);
        if (!e.propagate) return;
    }
    if (ls.selection) |s| {
        if (ls.count == 0) return;
        if (e.mods.primary() and e.code == KeyCode.char('a')) {
            e.stop();
            for (0..ls.count) |i| s.add(cx.app, ls.idOf(i)) catch return;
            return cx.notify();
        }
        if (e.code == KeyCode.char(' ') and !e.mods.shift and !e.mods.alt) if (ls.active) |a| {
            e.stop();
            s.toggle(cx.app, ls.idOf(@min(a, ls.count - 1))) catch return;
            return cx.notify();
        };
    }
    keys(ls, cx, e);
}

fn keys(ls: *List, cx: *EventCx, e: *element.KeyEvent) void {
    if (ls.count == 0) return;
    if (e.mods.alt or (ls.selection == null and @as(u8, @bitCast(e.mods)) != 0)) return;
    // With several picked, Shift goes on from the last one and the primary modifier moves
    // without picking.
    const how: enum { only, extend, move } = if (e.mods.shift) .extend else if (e.mods.primary()) .move else .only;
    const v = if (ls.rows) |*v| v else return;
    const last = ls.count - 1;
    const a: ?u32 = if (ls.active) |at| @intCast(@min(at, last)) else null;
    // Along the way it scrolls by lines, across them by rows.
    const Step = enum { prev_line, next_line, prev, next };
    const down = v.axis == 1;
    const step: ?Step = switch (e.code) {
        .up => if (down) .prev_line else .prev,
        .down => if (down) .next_line else .next,
        .left => if (down) .prev else .prev_line,
        .right => if (down) .next else .next_line,
        else => null,
    };
    if (ls.lines.across == 1) if (step) |st| if (st == .prev or st == .next) return;
    const to: usize = if (step) |st| switch (st) {
        .prev_line => if (a) |at| ls.lines.beside(at, -1) else last,
        .next_line => if (a) |at| ls.lines.beside(at, 1) else 0,
        .prev => if (a) |at| at -| 1 else last,
        .next => if (a) |at| @min(at + 1, last) else 0,
    } else switch (e.code) {
        .page_down, .page_up => blk: {
            const at = a orelse break :blk 0;
            const h = @max(1, v.height(ls.lines.lineOf(at)));
            const page: i64 = @max(1, @as(i64, @intFromFloat(@min(1e6, @floor((ls.scroll.client[v.axis] - (v.head orelse 0)) / h)))) - 1);
            break :blk ls.lines.beside(at, if (e.code == .page_down) page else -page);
        },
        .home => 0,
        .end => last,
        .enter => {
            if (how != .only) return;
            e.stop();
            if (a) |at| activate(ls, at);
            return;
        },
        else => return,
    };
    e.stop();
    if (ls.selection) |s| {
        switch (how) {
            .only => s.only(cx.app, ls.idOf(to)) catch return,
            .extend => extend(ls, s, cx, to, false),
            .move => {},
        }
        cx.notify();
    }
    pick(ls, cx, to);
    // Already there, it still scrolls into view, as after the app scrolled away.
    ls.scrollTo(to, .nearest);
    cx.notify();
}
