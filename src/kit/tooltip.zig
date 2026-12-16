//! A tooltip: a short label over what it wraps, shown when the pointer rests on it or the
//! keyboard brings focus to it, and hidden on leaving, a press or Escape. Once one has shown,
//! the next shows at once for a moment, as the pointer runs along a toolbar.
//!
//!   kit.tooltip(cx, .{ .text = "Delete", .shortcut = "Del" }, kit.button(cx, .{ .icon = &icons.trash, .label = "Delete" }))

const std = @import("std");
const core = @import("core");
const style = @import("style");
const element = @import("element");
const App = @import("app").App;
const kit = @import("root.zig");

const ui = element.ui;
const Element = element.Element;
const Overlay = element.Overlay;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;

pub const Options = struct {
    /// Copied.
    text: []const u8,
    /// Shown after the text, as "Ctrl+S".
    shortcut: []const u8 = "",
    side: Overlay.Side = .top,
    @"align": Overlay.Align = .center,
    /// How long the pointer rests before it shows.
    delay_ms: i64 = 600,
    key: Element.Key = .none,
};

/// After one hides, how long the next shows without waiting.
const warm_ms = 400;

const Clock = struct { hidden_at: i64 = std.math.minInt(i32) };

const Tip = struct {
    shown: bool = false,
    hovered: bool = false,
    focused: bool = false,
    timer: ?App.TimerId = null,
    app: ?*App = null,
    view: core.Id = .none,
    delay_ms: i64 = 0,

    fn notify(self: *Tip) void {
        const app = self.app orelse return;
        const cx: EventCx = .{ .app = app, .graph = &app.graph, .window = app.active_window, .view = self.view };
        cx.notify();
    }

    fn reveal(self: *Tip) void {
        self.timer = null;
        if (self.shown or !(self.hovered or self.focused)) return;
        self.shown = true;
        self.notify();
    }

    fn want(self: *Tip, cx: *EventCx) void {
        if (self.shown or self.timer != null) return;
        const clock = cx.app.global(Clock) catch return;
        if (cx.app.now_ms - clock.hidden_at < warm_ms) return self.reveal();
        self.timer = cx.app.after(self.delay_ms, self, reveal) catch null;
    }

    fn hide(self: *Tip, cx: *EventCx) void {
        if (self.timer) |t| cx.app.cancel(t);
        self.timer = null;
        if (!self.shown) return;
        self.shown = false;
        if (cx.app.global(Clock)) |clock| clock.hidden_at = cx.app.now_ms else |_| {}
        cx.notify();
    }

    fn entered(self: *Tip, cx: *EventCx) void {
        self.hovered = true;
        self.want(cx);
    }

    fn left(self: *Tip, cx: *EventCx) void {
        self.hovered = false;
        if (!self.focused) self.hide(cx);
    }

    /// Focus by the keyboard shows it at once; by the pointer, not at all.
    fn focusIn(self: *Tip, cx: *EventCx, e: *element.FocusEvent) void {
        if (!e.visible) return;
        self.focused = true;
        if (self.timer) |t| cx.app.cancel(t);
        self.timer = null;
        self.reveal();
    }

    fn focusOut(self: *Tip, cx: *EventCx) void {
        self.focused = false;
        self.hide(cx);
    }

    fn pressed(self: *Tip, cx: *EventCx) void {
        self.hovered = false;
        self.focused = false;
        self.hide(cx);
    }

    fn keys(self: *Tip, cx: *EventCx, e: *element.KeyEvent) void {
        if (e.code != .escape or !self.shown) return;
        self.focused = false;
        self.hovered = false;
        self.hide(cx);
        e.stop();
    }
};

/// Wraps `anchor` in a box that shows the tooltip, laid out as `inline-flex`.
pub fn tooltip(cx: *RenderCx, opts: Options, anchor: *Element) *Element {
    const l = kit.look(cx);
    const t = cx.state(Tip, opts.key);
    t.app = cx.app;
    t.view = cx.view;
    t.delay_ms = opts.delay_ms;
    const box = ui.div(cx, .{
        .key = opts.key,
        .style = .{ .display = .inline_flex, .flex_shrink = 0 },
        .on_mouse_enter = .on0(cx, t, Tip.entered),
        .on_mouse_leave = .on0(cx, t, Tip.left),
        .on_mouse_down = .on0(cx, t, Tip.pressed),
        .on_focus_in = .on(cx, t, Tip.focusIn, .{}),
        .on_focus_out = .on0(cx, t, Tip.focusOut),
        .on_key_down = .on(cx, t, Tip.keys, .{}),
    }).child(anchor);
    if (t.shown) box.add(ui.div(cx, .{
        .overlay = .{ .side = opts.side, .@"align" = opts.@"align", .gap = 6, .margin = 8 },
        .class = &.{&l.tooltip},
        .a11y = .{ .role = .tooltip },
    }).children(.{
        opts.text,
        if (opts.shortcut.len > 0) ui.div(cx, .{ .class = &.{&l.tooltip_end} }).child(opts.shortcut) else null,
    }));
    return box;
}
