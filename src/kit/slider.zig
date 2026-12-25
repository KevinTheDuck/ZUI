//! Selects a value from `min` to `max` by dragging or with the keyboard. Arrow keys change the
//! value by one step, Page Up and Page Down by a tenth of the range, and Home and End set the
//! limits.
//!
//!   kit.slider(cx, .{ .bind = &self.volume, .label = "Volume" })
//!   kit.slider(cx, .{ .signal = &self.zoom, .min = 50, .max = 200, .step = 10, .label = "Zoom", .value_text = ui.fmt(cx, "{d:.0}%", .{self.zoom.get(cx)}) })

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

pub const Options = struct {
    value: ?f32 = null,
    bind: ?*f32 = null,
    signal: ?*reactive.Signal(f32) = null,
    /// Called when the value changes, including while dragging.
    on_change: ?element.Handler(state.Change(f32)) = null,
    min: f32 = 0,
    max: f32 = 100,
    /// The interval between values, starting at `min`. When null, any value can be selected and
    /// arrow keys change it by a hundredth of the range.
    step: ?f32 = null,
    /// A custom background for the track, such as a gradient. Replaces the track and fill of the
    /// look. Copied.
    track: ?style.Background = null,
    /// The accessible name. Copied.
    label: ?[]const u8 = null,
    /// The value as screen readers say it, such as "100%". By default its number or percentage.
    /// Copied.
    value_text: ?[]const u8 = null,
    disabled: bool = false,
    /// The focus key of the thumb. Generated if not set.
    focus: Element.Key = .none,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

const thumb_size = 16;

/// What its handlers need, in the frame's arena.
const Slider = struct {
    state: state.State(f32),
    min: f32,
    max: f32,
    step: ?f32,
    /// The value as last set, so keys pressed before the next render add up.
    now: f32,
    thumb: Element.Key,

    fn fit(self: *const Slider, v: f32) f32 {
        const x = std.math.clamp(v, self.min, self.max);
        const s = self.step orelse return x;
        if (s <= 0) return x;
        // A step that does not divide the range still reaches `max`.
        return @min(self.min + @round((x - self.min) / s) * s, self.max);
    }

    fn set(self: *Slider, cx: *EventCx, v: f32) void {
        const x = self.fit(v);
        if (x == self.now) return;
        self.now = x;
        self.state.write(cx, x);
    }

    /// The value under the pointer: the thumb's center follows it.
    fn at(self: *const Slider, e: *const element.MouseEvent) f32 {
        const span = e.size[0] - thumb_size;
        if (span <= 0) return self.min;
        const f = std.math.clamp((e.local[0] - thumb_size / 2) / span, 0, 1);
        return self.min + f * (self.max - self.min);
    }

    fn pressed(self: *Slider, cx: *EventCx, e: *element.MouseEvent) void {
        if (e.button != .left) return;
        e.keepSelection();
        cx.focus(self.thumb);
        self.set(cx, self.at(e));
    }

    fn moved(self: *Slider, cx: *EventCx, e: *element.MouseEvent) void {
        if (e.held != .left) return;
        self.set(cx, self.at(e));
    }

    fn keys(self: *Slider, cx: *EventCx, e: *element.KeyEvent) void {
        if (@as(u8, @bitCast(e.mods)) != 0) return;
        const range = self.max - self.min;
        // A step of nothing, or less, is no step: as `fit` takes it.
        const given: ?f32 = if (self.step) |s| (if (s > 0) s else null) else null;
        const step = given orelse range / 100;
        const big = @max(step, if (given) |s| @round(range / 10 / s) * s else range / 10);
        switch (e.code) {
            .right, .up => self.set(cx, self.now + step),
            .left, .down => self.set(cx, self.now - step),
            .page_up => self.set(cx, self.now + big),
            .page_down => self.set(cx, self.now - big),
            .home => self.set(cx, self.min),
            .end => self.set(cx, self.max),
            else => return,
        }
        e.stop();
    }
};

/// A focus key for a thumb that was given none, kept with `cx.state`.
const Keys = struct {
    _: u8 = 0,

    fn thumb(self: *const Keys) Element.Key {
        return @fromBackingInt(std.hash.Wyhash.hash(0x6b69742d736c64, std.mem.asBytes(&@intFromPtr(self))) & ~@as(u64, 1) | 2);
    }
};

pub fn slider(cx: *RenderCx, opts: Options) *Element {
    const l = kit.look(cx);
    const s = cx.build.arena.create(Slider) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
    const st = state.State(f32).of(opts);
    s.* = .{
        .state = st,
        .min = opts.min,
        .max = @max(opts.max, opts.min),
        .step = opts.step,
        .now = 0,
        .thumb = if (opts.focus != .none) opts.focus else cx.state(Keys, opts.key).thumb(),
    };
    s.now = s.fit(st.get(cx) orelse opts.min);
    const range = s.max - s.min;
    const f = if (range > 0) (s.now - s.min) / range else 0;
    // The thumb stays inside the track: its left edge goes from 0 to 100% less its width.
    const left: style.Len = .{ .calc = .{ .pct = f * 100, .px = -thumb_size * f } };
    const fill: style.Len = .{ .calc = .{ .pct = f * 100, .px = thumb_size / 2 - thumb_size * f } };
    return ui.div(cx, .{
        .key = opts.key,
        .class = kit.state.classes(cx, &.{&l.slider}, opts.class),
        .style = opts.style,
        .disabled = opts.disabled,
        .on_mouse_down = .on(cx, s, Slider.pressed, .{}),
        .on_mouse_move = .on(cx, s, Slider.moved, .{}),
    }).children(.{
        ui.div(cx, .{ .class = &.{&l.slider_track}, .style = if (opts.track) |t| .{ .background = t } else null }).child(
            if (opts.track == null) ui.div(cx, .{ .class = &.{&l.slider_fill}, .style = .{ .width = fill } }) else null,
        ),
        ui.div(cx, .{
            .focus = s.thumb,
            .class = &.{&l.slider_thumb},
            .style = .{ .inset = .{ .left = left } },
            .disabled = opts.disabled,
            .a11y = .{ .role = .slider, .label = opts.label, .value_text = opts.value_text, .range = .{ .value = s.now, .min = s.min, .max = s.max, .step = opts.step } },
            .on_key_down = .on(cx, s, Slider.keys, .{}),
        }),
    });
}
