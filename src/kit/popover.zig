//! A button that opens a panel with any content beside it. Content behind the panel remains usable.
//! The panel closes with Escape, a press outside it or a second press on the button. Focus moves into
//! the panel when it opens. If it is still there when the panel closes, it returns to where it was.
//!
//!   kit.popover(cx, .{ .button = .{ .text = "Filter" }, .label = "Filter" }, .{
//!       kit.checkbox(cx, .{ .text = "Unread", .bind = &self.unread }),
//!       kit.checkbox(cx, .{ .text = "Flagged", .bind = &self.flagged }),
//!   })

const std = @import("std");
const reactive = @import("reactive");
const style = @import("style");
const element = @import("element");
const App = @import("app").App;
const kit = @import("root.zig");
const state = @import("state.zig");

const ui = element.ui;
const Element = element.Element;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;
const State = state.State(bool);

pub const Options = struct {
    /// The button that opens the panel. Its `on_click` is ignored.
    button: kit.ButtonOptions = .{},
    /// The accessible name of the panel. Defaults to that of the button.
    label: []const u8 = "",
    /// Whether the panel is open. If `value`, `bind` and `signal` are null, the component stores the
    /// state itself, starting closed.
    value: ?bool = null,
    bind: ?*bool = null,
    signal: ?*reactive.Signal(bool) = null,
    on_change: ?element.Handler(state.Change(bool)) = null,
    side: element.Overlay.Side = .bottom,
    alignment: element.Overlay.Align = .start,
    /// The element to focus when the panel opens. Defaults to the panel.
    initial_focus: Element.Key = .none,
    /// Styles of the panel.
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// Kept with `cx.state`.
const Panel = struct {
    /// For one whose state the app doesn't keep.
    open: bool = false,
    is_shown: bool = false,
    /// What had focus before it opened.
    restore: Element.Key = .none,
    has_focus: bool = false,

    fn key(self: *const Panel) Element.Key {
        return @fromBackingInt(std.hash.Wyhash.hash(0x6b69742d706f76, std.mem.asBytes(&@intFromPtr(self))) & ~@as(u64, 1) | 2);
    }

    /// Moves focus in as it first renders open, and back as it first renders closed.
    fn follow(self: *Panel, cx: *RenderCx, open: bool, to: Element.Key) void {
        if (open == self.is_shown) return;
        const w = cx.app.active_window orelse return;
        self.is_shown = open;
        if (open) {
            self.restore = w.input.focused;
            self.has_focus = true;
            w.input.focus(to);
        } else if (self.has_focus) w.input.refocus(self.restore);
    }

    fn focusIn(self: *Panel) void {
        self.has_focus = true;
    }

    fn focusOut(self: *Panel) void {
        self.has_focus = false;
    }

    pub fn deinit(self: *Panel, app: *App) void {
        if (!self.is_shown or !self.has_focus) return;
        if (app.active_window) |w| w.input.refocus(self.restore);
    }
};

const Close = struct {
    state: State,

    fn dismissed(self: *const Close, cx: *EventCx) void {
        self.state.write(cx, false);
        cx.notify();
    }
};

fn stop(_: *Panel, e: *element.MouseEvent) void {
    e.stop();
}

pub fn popover(cx: *RenderCx, opts: Options, content: anytype) *Element {
    const p = cx.state(Panel, opts.button.key);
    var s: State = .of(opts);
    if (s.value == null and s.bind == null and s.signal == null) s.bind = &p.open;
    const open = s.get(cx) orelse false;
    p.follow(cx, open, if (opts.initial_focus != .none) opts.initial_focus else p.key());

    var b = opts.button;
    b.expanded = open;
    b.on_click = s.setTo(cx, !open);
    const box = ui.div(cx, .{ .key = opts.button.key, .style = .{ .position = .relative, .display = .inline_flex, .flex_shrink = 0 } }).child(kit.button(cx, b));
    if (!open) return box;

    const close = cx.build.arena.create(Close) catch {
        cx.build.failed = true;
        return box;
    };
    close.* = .{ .state = s };
    const room = cx.build.arena.create(style.Style) catch {
        cx.build.failed = true;
        return box;
    };
    room.* = .{ .max_height = .px(@max(120, cx.windowSize()[1] - 16)) };
    const name = if (opts.label.len > 0) opts.label else opts.button.label orelse opts.button.text;
    return box.child(ui.div(cx, .{
        .key = .of("panel"),
        .focus = p.key(),
        .overlay = .{ .side = opts.side, .alignment = opts.alignment, .gap = .px(4), .margin = .px(8), .past_window = true },
        .class = state.classes(cx, &.{ room, &kit.look(cx).popover }, opts.class),
        .style = opts.style,
        .a11y = .{ .role = .dialog, .label = name },
        .on_dismiss = .on0(cx, @as(*const Close, close), Close.dismissed),
        .on_focus_in = .on0(cx, p, Panel.focusIn),
        .on_focus_out = .on0(cx, p, Panel.focusOut),
        // They stay in it, not reaching what the button is in.
        .on_mouse_down = .on0(cx, p, stop),
        .on_click = .on0(cx, p, stop),
        .on_context_menu = .on0(cx, p, stop),
    }).children(content));
}
