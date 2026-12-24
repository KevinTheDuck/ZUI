//! Tabs: a row of tabs that picks one of a few values, and the panel for the picked one.
//! Arrows move along the row, picking as they go; Tab stops once, at the picked tab. With
//! `on_close`, tabs close by their button, a middle click or Delete, as an editor's do.
//!
//!   kit.tabs(cx, Section, .{ .bind = &self.section, .label = "Settings" }, switch (self.section) {
//!       .general => self.general(cx),
//!       .advanced => self.advanced(cx),
//!   })

const std = @import("std");
const reactive = @import("reactive");
const style = @import("style");
const scene = @import("scene");
const element = @import("element");
const App = @import("app").App;
const kit = @import("root.zig");
const state = @import("state.zig");
const choice = @import("choice.zig");

const ui = element.ui;
const Element = element.Element;
const Handler = element.Handler;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;

pub fn Tab(comptime T: type) type {
    return struct {
        value: T,
        text: []const u8,
        icon: ?*const scene.Icon = null,
        disabled: bool = false,
        /// It closes, when the tabs do.
        closes: bool = true,
    };
}

pub fn Options(comptime T: type) type {
    return struct {
        /// The tabs, in order; for an enum, its fields when null. Empty shows none, as when
        /// the last one closed.
        tabs: ?[]const Tab(T) = null,
        /// The row's accessible name. Copied.
        label: ?[]const u8 = null,
        value: ?T = null,
        bind: ?*T = null,
        signal: ?*reactive.Signal(T) = null,
        on_change: ?Handler(state.Change(T)) = null,
        /// Called to close a tab: the app takes it out, and picks another if it was picked.
        /// Tabs show a close button when it is set.
        on_close: ?Handler(state.Change(T)) = null,
        key: Element.Key = .none,
        class: []const *const style.Style = &.{},
        style: ?style.Style = null,
    };
}

/// What a row keeps between renders: whether focus goes back to the picked tab, after Delete
/// closed the focused one.
const Row = struct {
    refocus: bool = false,

    fn tabKey(self: *const Row, value: anytype) Element.Key {
        // By the value's content: a string's text, not where it lies.
        const k = Element.Key.of(@intFromPtr(self)).with(value);
        return @fromBackingInt(@backingInt(k) & ~@as(u64, 1) | 2);
    }
};

fn Closer(comptime T: type) type {
    return struct {
        on_close: Handler(state.Change(T)),
        value: T,
        row: *Row,

        fn close(self: *const @This()) void {
            var e: state.Change(T) = .{ .value = self.value };
            self.on_close.call(&e);
        }

        fn clicked(self: *const @This(), e: *element.MouseEvent) void {
            e.stop();
            self.close();
        }

        fn pressed(self: *const @This(), e: *element.MouseEvent) void {
            if (e.button != .middle) return;
            e.stop();
            self.close();
        }

        fn keys(self: *const @This(), e: *element.KeyEvent) void {
            if (e.code != .delete or @as(u8, @bitCast(e.mods)) != 0) return;
            e.stop();
            self.row.refocus = true;
            self.close();
        }

        /// A press on the button leaves focus where it is, not on the tab it closes.
        fn keepFocus(_: *const @This(), e: *element.MouseEvent) void {
            e.stop();
        }
    };
}

/// The row of tabs alone, for an app that shows the panel itself.
pub fn tabList(cx: *RenderCx, comptime T: type, opts: Options(T)) *Element {
    return build(cx, T, opts, {});
}

/// With `more.dress(cx, value, *ui.Options) ?*Element`, which gives a tab's box more, and what
/// goes over it, and `more.focusKey(value)`: a dock's tabs are dragged from row to row. `void`
/// for none.
pub fn build(cx: *RenderCx, comptime T: type, opts: Options(T), more: anytype) *Element {
    const l = kit.look(cx);
    const s = state.State(T).of(opts);
    const picked = s.get(cx);
    const mem = cx.state(Row, opts.key);
    if (mem.refocus) if (cx.app.active_window) |w| {
        mem.refocus = false;
        if (picked) |v| w.input.focus(focusKey(mem, more, v));
    };
    const row = ui.div(cx, .{
        .key = opts.key,
        .class = state.classes(cx, &.{&l.tab_list}, opts.class),
        .style = opts.style,
        .a11y = .{ .role = .tab_list, .label = opts.label },
    });
    for (tabsOf(T, opts.tabs)) |t| {
        const on = if (picked) |p| state.same(p, t.value) else false;
        const closer: ?*const Closer(T) = if (opts.on_close) |h| blk: {
            if (!t.closes) break :blk null;
            const c = cx.build.arena.create(Closer(T)) catch {
                cx.build.failed = true;
                return row;
            };
            c.* = .{ .on_close = h, .value = t.value, .row = mem };
            break :blk c;
        } else null;
        var box: ui.Options = .{
            .focus = focusKey(mem, more, t.value),
            .class = &.{&l.tab},
            .selected = on,
            .group = true,
            .disabled = t.disabled,
            .a11y = .{ .role = .tab, .label = t.text, .toggled = if (on) .on else .off },
            .on_click = if (on) null else s.setTo(cx, t.value),
            .on_mouse_down_capture = if (closer) |c| .on(cx, c, Closer(T).pressed, .{}) else null,
            .on_key_down = if (closer) |c| .on(cx, c, Closer(T).keys, .{}) else null,
        };
        const over: ?*Element = if (@TypeOf(more) != void) more.dress(cx, t.value, &box) else null;
        row.add(ui.div(cx, box).children(.{
            if (t.icon) |icon| ui.icon(cx, .{}, icon, 16) else null,
            t.text,
            if (closer) |c| ui.div(cx, .{
                .class = if (on) &.{ &l.tab_close, &l.tab_close_shown } else &.{&l.tab_close},
                .disabled = t.disabled,
                // Not a Tab stop: Delete closes the focused tab.
                .a11y = .{ .role = .button, .label = "Close", .focusable = false },
                .on_click = .on(cx, c, Closer(T).clicked, .{}),
                .on_mouse_down_capture = .on(cx, c, Closer(T).keepFocus, .{}),
            }).child(ui.icon(cx, .{}, l.close_icon, 14)) else null,
            over,
        }));
    }
    return row;
}

fn focusKey(row: *const Row, more: anytype, value: anytype) Element.Key {
    return if (@TypeOf(more) != void) more.focusKey(value) else row.tabKey(value);
}

/// The row of tabs over `content`, the picked tab's panel: one item or a tuple of them.
pub fn tabs(cx: *RenderCx, comptime T: type, opts: Options(T), content: anytype) *Element {
    const l = kit.look(cx);
    var row_opts = opts;
    // Its own key, within the caller's: its state then stays put as others come and go.
    row_opts.key = if (opts.key != .none) opts.key.with("tab-row") else .none;
    row_opts.class = &.{};
    row_opts.style = null;
    const picked = state.State(T).of(opts).get(cx);
    var name: ?[]const u8 = null;
    if (picked) |p| for (tabsOf(T, opts.tabs)) |t| if (state.same(p, t.value)) {
        name = t.text;
    };
    const panel = ui.div(cx, .{ .class = &.{&l.tab_panel}, .a11y = .{ .role = .tab_panel, .label = name } });
    _ = panel.children(content);
    return ui.div(cx, .{
        .key = opts.key,
        .class = state.classes(cx, &.{&l.tabs}, opts.class),
        .style = opts.style,
    }).children(.{ tabList(cx, T, row_opts), panel });
}

/// `given`, or for an enum with none given, its fields.
fn tabsOf(comptime T: type, given: ?[]const Tab(T)) []const Tab(T) {
    if (given) |g| return g;
    if (@typeInfo(T) != .@"enum") return &.{};
    return comptime blk: {
        const named = choice.optionsOf(T, null);
        var out: [named.len]Tab(T) = undefined;
        for (named, 0..) |o, i| out[i] = .{ .value = o.value, .text = o.text };
        const all = out;
        break :blk &all;
    };
}
