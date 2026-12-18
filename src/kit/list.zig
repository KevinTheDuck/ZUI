//! A list that builds only the rows in view, for any number of them: a file tree, a log, a
//! chat. Rows are all `row_height` tall, or take their own heights, measured as they come
//! into view; the rows in view stay still when ones above them turn out taller or shorter
//! than guessed, or when the app adds rows above them. It scrolls as a scroll view does, and
//! with `on_select` or `on_activate`, arrows, Page Up and Down, Home and End move an active
//! row and Enter or a double click activates it.
//!
//!   kit.list(cx, .{ .count = self.files.len, .row_height = 28, .list = &self.file_list }, self, Self.fileRow)
//!
//!   fn fileRow(self: *Self, cx: *RenderCx, r: kit.Row) *Element {
//!       return ui.div(cx, .{ .class = &.{&cls.file} }).children(.{self.files[r.index].name});
//!   }
//!
//! Rows render in the list's own view, so a scroll that needs others renders only the list;
//! their handlers act for the view that shows the list, which renders it again in turn.

const std = @import("std");
const style = @import("style");
const element = @import("element");
const App = @import("app").App;
const kit = @import("root.zig");
const state = @import("state.zig");
const KeyCode = @import("core").event.KeyCode;

const ui = element.ui;
const Element = element.Element;
const Handler = element.Handler;
const Virtual = element.Virtual;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;

pub const Scroll = element.Scroll;

/// What a row function gets.
pub const Row = struct {
    index: usize,
    /// The row arrows and Enter act on.
    active: bool = false,
};

/// A row picked or activated.
pub const Event = struct { index: usize };

pub const Align = enum {
    /// As little as brings it fully into view; not at all when it is.
    nearest,
    start,
    center,
    end,
};

/// Where a list is scrolled to, its rows' heights and its active row: kept by the view
/// (`opts.list`, released with `deinit`) to scroll from code, or by the list itself.
pub const List = struct {
    scroll: Scroll = .{},
    rows: ?Virtual = null,
    /// The row arrows and Enter act on; the app may set it, as to the open file's row.
    active: ?usize = null,
    /// What the last render asked for, which keys and clicks act on.
    count: usize = 0,
    on_select: ?Handler(Event) = null,
    on_activate: ?Handler(Event) = null,
    /// The width rows were measured at: other widths wrap text otherwise.
    width: f32 = 0,
    /// A scroll asked for before the rows were laid out.
    pending: ?Pending = null,

    const Pending = struct { index: usize, how: Align };

    pub fn deinit(self: *List, _: *App) void {
        if (self.rows) |*v| v.deinit();
        self.rows = null;
    }

    /// Scrolls row `index` into view: from a handler, then `cx.notify()`.
    pub fn scrollTo(self: *List, index: usize, how: Align) void {
        const v = if (self.rows) |*v| v else null;
        if (v == null or v.?.count == 0 or self.scroll.client[1] <= 0) {
            self.pending = .{ .index = index, .how = how };
            return;
        }
        const rows = v.?;
        const i: u32 = @intCast(@min(index, rows.count - 1));
        const t: f32 = @as(f32, @floatCast(rows.top(i))) + rows.lead;
        const h = rows.height(i);
        const c = self.scroll.client[1];
        const at = self.scroll.target()[1];
        const y = switch (how) {
            .start => t,
            .end => t + h - c,
            .center => t + h / 2 - c / 2,
            .nearest => if (t < at) t else if (t + h > at + c) t + h - c else return,
        };
        // Layout clamps it, once it knows how far the rows reach; and holds the row where it
        // puts it while rows above it, not measured yet, turn out other than taken.
        self.scroll.motion = null;
        self.scroll.glide = null;
        self.scroll.offset[1] = @max(0, y);
        rows.anchor = .{ .index = i, .top = rows.top(i) };
        self.pending = null;
    }

    /// Takes `removed` rows from `at` and puts `added` new ones there, before the render that
    /// shows them: rows in view stay where they are, as a chat's do when older messages load
    /// above them. Rows added or taken at the end need no call.
    pub fn splice(self: *List, at: usize, removed: usize, added: usize) error{OutOfMemory}!void {
        // Before its first render it holds no rows yet: there is nothing to keep in place.
        if (at > self.count or removed > self.count - at) return;
        if (self.rows) |*v| try v.splice(@intCast(at), @intCast(removed), @intCast(added));
        if (self.active) |a| {
            if (a >= at and a - at >= removed) self.active = a - removed + added else if (a >= at) self.active = null;
        }
        self.count = self.count - removed + added;
    }
};

pub const Options = struct {
    count: usize,
    /// Every row is this tall, and none is measured. Without it rows take their own heights.
    row_height: ?f32 = null,
    /// How tall a row is taken to be until it comes into view, for rows of their own heights.
    estimate: f32 = 32,
    list: ?*List = null,
    /// Once scrolled to the end, it stays there as rows come in. It starts there.
    stick_to_end: bool = false,
    bars: kit.ScrollBars = .auto,
    /// The active row changed, by a key or a click.
    on_select: ?Handler(Event) = null,
    /// Enter or a double click on the active row.
    on_activate: ?Handler(Event) = null,
    /// Its accessible name. Copied.
    label: ?[]const u8 = null,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// The list, building row `i` as `row(ctx, cx, .{ .index = i, ... })` for the rows in view.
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
        const v = rowsOf(cx, ls, o) orelse {
            cx.build.failed = true;
            return @constCast(ui.none);
        };
        v.view = @backingInt(cx.view);
        ls.count = o.count;
        ls.on_select = o.on_select;
        ls.on_activate = o.on_activate;
        ls.scroll.stick_end = o.stick_to_end;
        ls.scroll.virtual = v;
        if (ls.active) |a| if (a >= o.count) {
            ls.active = if (o.count > 0) o.count - 1 else null;
        };
        if (ls.pending) |pd| ls.scrollTo(pd.index, pd.how);
        const client = if (ls.scroll.client[1] > 0) ls.scroll.client[1] else cx.windowSize()[1];
        const range = v.rangeFor(ls.scroll.offset[1] - v.lead, client);
        v.first = range[0];
        v.end = range[1];
        const picks = o.on_select != null or o.on_activate != null;
        const root = ui.div(cx, .{
            .key = p.key,
            .focus = if (picks) p.key else .none,
            .scroll = &ls.scroll,
            .class = state.classes(cx, &.{
                &l.scroll_view,
                &l.scroll_vertical,
                switch (o.bars) {
                    .auto => &l.scroll_bars_auto,
                    .always => &l.scroll_bars_always,
                    .none => &l.scroll_bars_none,
                },
                &l.list,
            }, o.class),
            .style = o.style,
            .a11y = .{ .role = if (picks) .list_box else .list, .label = o.label },
            .on_key_down = if (picks) .on(cx, ls, keys, .{}) else null,
        });
        _ = root.child(spacer(cx, v.top(v.first)));
        const scope_was = cx.scope;
        const calls_was = cx.scope_calls;
        defer {
            cx.scope = scope_was;
            cx.scope_calls = calls_was;
        }
        for (v.first..v.end) |i| {
            const active = ls.active == i;
            cx.scope = std.hash.Wyhash.hash(@intFromPtr(ls), std.mem.asBytes(&i)) | 1;
            cx.scope_calls = 0;
            const content = p.row(p.ctx, cx, .{ .index = i, .active = active });
            const wrap = ui.div(cx, .{
                .key = .of(i),
                .selected = active,
                .class = if (picks) &.{ &l.list_row, &l.list_row_picks } else &.{&l.list_row},
                .a11y = if (picks) .{ .role = .option, .focusable = false, .toggled = if (active) .on else .off } else .{ .role = .list_item },
                .on_click = if (picks) .on(cx, ls, clicked, .{i}) else null,
            });
            _ = wrap.child(content);
            _ = root.child(wrap);
        }
        _ = root.child(spacer(cx, v.total() - v.top(v.end)));
        return root;
    }
};

/// The list's rows, set up for this render.
fn rowsOf(cx: *RenderCx, ls: *List, o: *const Options) ?*Virtual {
    const uniform = o.row_height != null;
    const est = o.row_height orelse o.estimate;
    if (ls.rows) |*v| if (v.uniform != uniform or (uniform and v.estimate != est)) {
        v.deinit();
        ls.rows = null;
    };
    if (ls.rows == null) ls.rows = .{ .gpa = cx.app.gpa, .uniform = uniform, .estimate = est };
    const v = &ls.rows.?;
    if (!uniform and v.estimate != est) {
        v.estimate = est;
        v.forget() catch return null;
    }
    // Rows wrap otherwise at another width: measure them again as they show.
    const w = ls.scroll.client[0];
    if (!uniform and w > 0 and @abs(w - ls.width) > 0.5) {
        if (ls.width > 0) v.forget() catch return null;
        ls.width = w;
    }
    v.setCount(@intCast(o.count)) catch return null;
    return v;
}

fn spacer(cx: *RenderCx, h: f64) *Element {
    return ui.div(cx, .{ .style = .{ .height = .px(@floatCast(@max(0, h))), .flex_shrink = 0 } });
}

fn pick(ls: *List, cx: *EventCx, i: usize) void {
    if (ls.active == i) return;
    ls.active = i;
    ls.scrollTo(i, .nearest);
    cx.notify();
    if (ls.on_select) |h| {
        var e: Event = .{ .index = i };
        h.call(&e);
    }
}

fn activate(ls: *List, i: usize) void {
    if (ls.on_activate) |h| {
        var e: Event = .{ .index = i };
        h.call(&e);
    }
}

fn clicked(ls: *List, cx: *EventCx, e: *element.MouseEvent, i: usize) void {
    pick(ls, cx, i);
    if (e.clicks == 2) activate(ls, i);
}

fn keys(ls: *List, cx: *EventCx, e: *element.KeyEvent) void {
    if (ls.count == 0 or @as(u8, @bitCast(e.mods)) != 0) return;
    const last = ls.count - 1;
    const page: usize = blk: {
        const v = if (ls.rows) |*v| v else break :blk 10;
        const h = v.height(@intCast(@min(ls.active orelse 0, last)));
        break :blk @max(1, @as(usize, @intFromFloat(@floor(ls.scroll.client[1] / @max(1, h)))) -| 1);
    };
    const at = ls.active;
    const to: usize = switch (e.code) {
        .down => if (at) |a| @min(a + 1, last) else 0,
        .up => if (at) |a| a -| 1 else last,
        .page_down => if (at) |a| @min(a + page, last) else 0,
        .page_up => if (at) |a| a -| page else 0,
        .home => 0,
        .end => last,
        .enter => {
            e.stop();
            if (at) |a| activate(ls, a);
            return;
        },
        else => return,
    };
    e.stop();
    pick(ls, cx, to);
    // Already there, it still scrolls into view, as after the app scrolled away.
    ls.scrollTo(to, .nearest);
    cx.notify();
}
