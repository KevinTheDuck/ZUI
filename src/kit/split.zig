//! Two panes with a divider that can be dragged or moved with the arrow keys. Home and End move it
//! to its limits. The value is the size of the first pane in pixels. If `share` is true, it is a
//! fraction of the available space from 0 to 1, and both panes resize with the window.
//!
//!   kit.splitPane(cx, .{ .bind = &self.sidebar, .min = 160, .max = 480, .label = "Sidebar" }, sidebar, editor)

const std = @import("std");
const KeyCode = @import("core").event.KeyCode;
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

pub const Options = struct {
    /// The size of the first pane in pixels. If `value`, `bind` and `signal` are null, the component stores
    /// the size itself, starting with `initial`.
    value: ?f32 = null,
    bind: ?*f32 = null,
    signal: ?*reactive.Signal(f32) = null,
    /// Called when the size changes, including while dragging.
    on_change: ?element.Handler(state.Change(f32)) = null,
    /// The initial size. Defaults to 240, or to 0.5 if `share` is true.
    initial: ?f32 = null,
    /// Interprets the size as a fraction of the available space instead of in pixels.
    share: bool = false,
    /// The minimum size of the first pane.
    min: style.Len = .px(80),
    /// The maximum size of the first pane.
    max: ?style.Len = null,
    /// The minimum size of the second pane.
    min_end: style.Len = .px(80),
    /// Stacks the panes vertically.
    vertical: bool = false,
    /// The distance the arrow keys move the divider.
    step: style.Len = .px(16),
    /// The accessible name of the divider, which should name the first pane. Copied.
    label: ?[]const u8 = null,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// What it keeps between renders: its own size when the app keeps none, and a drag.
const Split = struct {
    size: ?f32 = null,
    /// How long the pane is along its axis, as last laid out: keys keep within it as drags do.
    extent: ?[2]f32 = null,
    dragging: bool = false,
    /// Where in the divider the drag took it.
    grab: f32 = 0,

    fn key(self: *const Split) Element.Key {
        return @fromBackingInt(std.hash.Wyhash.hash(0x6b69742d73706c, std.mem.asBytes(&@intFromPtr(self))) & ~@as(u64, 1) | 2);
    }
};

/// What its handlers need, in the frame's arena.
const Handlers = struct {
    split: *Split,
    state: state.State(f32),
    now: f32,
    min: f32,
    max: f32,
    min_end: f32,
    step: f32,
    axis: u1,
    share: bool,

    fn set(self: *Handlers, cx: *EventCx, v: f32, extent: ?f32) void {
        var hi = self.max;
        const known = extent orelse if (self.split.extent) |e| e[self.axis] else null;
        if (known) |e| hi = @min(hi, e - self.min_end - 1);
        // An infinite most and no size yet: stay where it is.
        if (!std.math.isFinite(v) and !std.math.isFinite(hi)) return;
        const px = @round(std.math.clamp(v, self.min, @max(self.min, hi)));
        if (px == self.now) return;
        const x = if (self.share) px / @max(1, (known orelse return) - 1) else px;
        self.now = px;
        if (self.state.bind == null and self.state.signal == null and self.state.value == null) {
            self.split.size = x;
            cx.notify();
        }
        self.state.write(cx, x);
    }

    fn grabbed(self: *Handlers, cx: *EventCx, e: *element.MouseEvent) void {
        if (e.button != .left) return;
        e.stop();
        e.keepSelection();
        self.split.dragging = true;
        // The handle reaches 4 px before the divider.
        self.split.grab = e.local[self.axis] - 4;
        cx.focus(self.split.key());
    }

    fn pressed(self: *Handlers, _: *element.MouseEvent) void {
        self.split.dragging = false;
    }

    fn moved(self: *Handlers, cx: *EventCx, e: *element.MouseEvent) void {
        if (!self.split.dragging) return;
        if (e.held != .left) {
            self.split.dragging = false;
            return;
        }
        self.set(cx, e.local[self.axis] - self.split.grab, e.size[self.axis]);
    }

    fn keys(self: *Handlers, cx: *EventCx, e: *element.KeyEvent) void {
        if (@as(u8, @bitCast(e.mods)) != 0) return;
        const back: KeyCode = if (self.axis == 0) .left else .up;
        const on: KeyCode = if (self.axis == 0) .right else .down;
        if (e.code == back) self.set(cx, self.now - self.step, null) else if (e.code == on) self.set(cx, self.now + self.step, null) else if (e.code == .home) self.set(cx, self.min, null) else if (e.code == .end) self.set(cx, self.max, null) else return;
        e.stop();
    }
};

pub fn splitPane(cx: *RenderCx, opts: Options, first: anytype, second: anytype) *Element {
    const l = kit.look(cx);
    const p = cx.state(Split, opts.key);
    const st = state.State(f32).of(opts);
    const h = cx.build.arena.create(Handlers) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
    const initial: f32 = opts.initial orelse if (opts.share) 0.5 else 240;
    const min = cx.pixels(opts.min);
    const max = if (opts.max) |m| cx.pixels(m) else std.math.inf(f32);
    const min_end = cx.pixels(opts.min_end);
    const step = cx.pixels(opts.step);
    const given = st.get(cx) orelse p.size orelse initial;
    const axis: u1 = @intFromBool(opts.vertical);
    const room = if (p.extent) |e| @max(0, e[axis] - 1) else 0;
    const share = std.math.clamp(given, 0, 1);
    const size = if (opts.share) @round(share * room) else std.math.clamp(given, min, @max(min, max));
    h.* = .{ .split = p, .state = st, .now = size, .min = min, .max = max, .min_end = min_end, .step = step, .axis = axis, .share = opts.share };

    // The first pane gives way to the second's least size before going under its own.
    var first_style: style.Style = if (opts.share) .{ .flex_grow = share, .flex_basis = .px(0) } else .{ .flex_basis = .px(size), .flex_shrink = 1 };
    var second_style: style.Style = .{ .flex_grow = if (opts.share) 1 - share else 1, .flex_basis = .px(0) };
    if (opts.vertical) {
        first_style.min_height = .px(min);
        second_style.min_height = .px(min_end);
    } else {
        first_style.min_width = .px(min);
        second_style.min_width = .px(min_end);
    }
    const one = ui.div(cx, .{ .class = &.{&l.split_pane}, .style = first_style });
    const two = ui.div(cx, .{ .class = &.{&l.split_pane}, .style = second_style });
    _ = one.children(first);
    _ = two.children(second);

    const divider = ui.div(cx, .{
        .focus = p.key(),
        .class = if (opts.vertical) &.{ &l.split_divider, &l.split_divider_vertical } else &.{&l.split_divider},
        .a11y = .{ .role = .separator, .label = opts.label, .range = .{ .value = size, .min = min, .max = if (std.math.isInf(max)) size else max, .step = step } },
        .on_key_down = .on(cx, h, Handlers.keys, .{}),
    }).child(ui.div(cx, .{
        .class = if (opts.vertical) &.{ &l.split_handle, &l.split_handle_vertical } else &.{&l.split_handle},
        .on_mouse_down = .on(cx, h, Handlers.grabbed, .{}),
    }));
    return ui.div(cx, .{
        .key = opts.key,
        .class = state.classes(cx, if (opts.vertical) &.{ &l.split, &l.split_vertical } else &.{&l.split}, opts.class),
        .style = opts.style,
        .on_mouse_down = .on(cx, h, Handlers.pressed, .{}),
        .on_mouse_move = .on(cx, h, Handlers.moved, .{}),
        .on_resize = .on(cx, p, resized, .{}),
    }).children(.{ one, divider, two });
}

fn resized(self: *Split, e: *element.ResizeEvent) void {
    self.extent = e.size;
}
