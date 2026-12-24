//! A color picker: an area of saturation and brightness, a hue slider, an alpha slider if asked
//! for, and the color as hex to read or type. `colorWell` is any content that opens one beside
//! it, a swatch of the color unless given. The value is the kit's convention.
//!
//!   kit.colorPicker(cx, .{ .bind = &self.fill, .alpha = true })
//!   kit.colorWell(cx, .{ .bind = &self.fill, .label = "Fill" }, null)

const std = @import("std");
const reactive = @import("reactive");
const scene = @import("scene");
const style = @import("style");
const text = @import("text");
const element = @import("element");
const Color = @import("core").Color;
const App = @import("app").App;
const kit = @import("root.zig");
const state = @import("state.zig");
const popup_mod = @import("popup.zig");

const ui = element.ui;
const Element = element.Element;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;
const Hsv = Color.Hsv;

pub const Options = struct {
    value: ?Color = null,
    bind: ?*Color = null,
    signal: ?*reactive.Signal(Color) = null,
    /// Called as it changes, dragging included.
    on_change: ?element.Handler(state.Change(Color)) = null,
    /// Whether it may be see-through: adds a slider for it.
    alpha: bool = false,
    /// Its accessible name; the well's too. Copied.
    label: ?[]const u8 = null,
    disabled: bool = false,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// What a picker keeps: the hue and saturation a grey or black has lost, and the hex as typed.
const Picker = struct {
    at: Hsv = .{},
    alpha: f32 = 1,
    /// What `at` was last read from or written as.
    color: ?Color = null,
    hex: text.Field = .{},
    typing: bool = false,

    pub fn deinit(self: *Picker, app: *App) void {
        self.hex.deinit(app.gpa);
    }

    /// Takes `c` when it is not what the picker shows already.
    fn follow(self: *Picker, gpa: std.mem.Allocator, c: Color) void {
        if (self.color) |old| if (old.eql8(c)) return;
        const to = c.hsv();
        // A grey says nothing of the hue, nor black of the saturation: the last ones stay.
        self.at = .{ .h = if (to.s > 0) to.h else self.at.h, .s = if (to.v > 0) to.s else self.at.s, .v = to.v };
        self.alpha = c.a;
        self.color = c;
        if (!self.typing) self.write(gpa);
    }

    fn write(self: *Picker, gpa: std.mem.Allocator) void {
        var buf: [9]u8 = undefined;
        self.hex.set(gpa, (self.color orelse return).hexText(&buf)) catch {};
    }
};

/// What its handlers need, in the frame's arena.
const Bound = struct {
    picker: *Picker,
    state: state.State(Color),
    alpha: bool,
    ring: Element.Key,

    fn set(self: *const Bound, cx: *EventCx, to: Hsv) void {
        const p = self.picker;
        p.at = .{ .h = to.h, .s = std.math.clamp(to.s, 0, 1), .v = std.math.clamp(to.v, 0, 1) };
        self.changed(cx);
    }

    fn changed(self: *const Bound, cx: *EventCx) void {
        const p = self.picker;
        const c = p.at.color(p.alpha);
        p.color = c;
        p.write(cx.app.gpa);
        self.state.write(cx, c);
        cx.notify();
    }

    fn toPointer(self: *const Bound, cx: *EventCx, e: *const element.MouseEvent) void {
        if (e.size[0] <= 0 or e.size[1] <= 0) return;
        self.set(cx, .{ .h = self.picker.at.h, .s = e.local[0] / e.size[0], .v = 1 - e.local[1] / e.size[1] });
    }

    fn pressed(self: *const Bound, cx: *EventCx, e: *element.MouseEvent) void {
        if (e.button != .left) return;
        e.keepSelection();
        cx.focus(self.ring);
        self.toPointer(cx, e);
    }

    fn moved(self: *const Bound, cx: *EventCx, e: *element.MouseEvent) void {
        if (e.held == .left) self.toPointer(cx, e);
    }

    /// Arrows move the color by a hundredth, by a tenth with Shift.
    fn keys(self: *const Bound, cx: *EventCx, e: *element.KeyEvent) void {
        if (e.mods.ctrl or e.mods.alt or e.mods.super) return;
        const by: f32 = if (e.mods.shift) 0.1 else 0.01;
        var to = self.picker.at;
        switch (e.code) {
            .left => to.s -= by,
            .right => to.s += by,
            .up => to.v += by,
            .down => to.v -= by,
            else => return,
        }
        self.set(cx, to);
        e.stop();
    }

    fn typed(self: *const Bound, cx: *EventCx, e: *element.ChangeEvent) void {
        const s = std.mem.trim(u8, e.text, " ");
        var buf: [10]u8 = undefined;
        // `#` is there to read; one may type without it.
        const with = if (s.len > 0 and s[0] != '#') std.fmt.bufPrint(&buf, "#{s}", .{s}) catch return else s;
        var c = Color.parseHex(with) catch return;
        if (!self.alpha) c.a = 1;
        self.picker.follow(cx.app.gpa, c);
        self.state.write(cx, c);
        cx.notify();
    }

    fn focused(self: *const Bound) void {
        self.picker.typing = true;
    }

    /// What was typed gives way to the color it made, or left as it was.
    fn blurred(self: *const Bound, cx: *EventCx) void {
        self.picker.typing = false;
        self.picker.write(cx.app.gpa);
        cx.notify();
    }
};

pub fn colorPicker(cx: *RenderCx, opts: Options) *Element {
    const l = kit.look(cx);
    const p = cx.state(Picker, opts.key);
    const s = state.State(Color).of(opts);
    p.follow(cx.app.gpa, s.get(cx) orelse .black);
    const b = cx.build.arena.create(Bound) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
    b.* = .{ .picker = p, .state = s, .alpha = opts.alpha, .ring = keyOf(p) };
    const pure = (Hsv{ .h = p.at.h, .s = 1, .v = 1 }).color(1);
    const opaque_color = p.at.color(1);
    const see_through: Color = opaque_color.withAlpha(0);
    return ui.div(cx, .{
        .key = opts.key,
        .class = state.classes(cx, &.{&l.color_picker}, opts.class),
        .style = opts.style,
        .disabled = opts.disabled,
        .a11y = .{ .role = .group, .label = opts.label },
    }).children(.{
        ui.div(cx, .{
            .class = &.{&l.color_area},
            .style = .{ .background = .{ .layers = &.{
                .{ .linear = .{ .deg = 0, .stops = &.{ .{ .color = .of(.black) }, .{ .color = .of(Color.black.withAlpha(0)) } } } },
                .{ .linear = .{ .deg = 90, .stops = &.{ .{ .color = .of(.white) }, .{ .color = .of(Color.white.withAlpha(0)) } } } },
                .color(.of(pure)),
            } } },
            .disabled = opts.disabled,
            .on_mouse_down = .on(cx, b, Bound.pressed, .{}),
            .on_mouse_move = .on(cx, b, Bound.moved, .{}),
        }).child(ui.div(cx, .{
            .focus = b.ring,
            .class = &.{&l.color_ring},
            .style = .{
                .inset = .{ .left = .pct(p.at.s * 100), .top = .pct((1 - p.at.v) * 100) },
                .background = .of(opaque_color),
            },
            .disabled = opts.disabled,
            .a11y = .{ .role = .slider, .label = "Saturation and brightness", .range = .{ .value = @round(p.at.s * 100), .min = 0, .max = 100 } },
            .on_key_down = .on(cx, b, Bound.keys, .{}),
        })),
        kit.slider(cx, .{
            .key = .of("hue"),
            .label = "Hue",
            // 360 is 0 again, which the thumb would jump back to.
            .max = 359.99,
            .bind = &p.at.h,
            .on_change = .on0(cx, b, Bound.changed),
            .track = hues,
            .style = .{ .width = .pct(100) },
            .disabled = opts.disabled,
        }),
        if (opts.alpha) kit.slider(cx, .{
            .key = .of("alpha"),
            .label = "Opacity",
            .max = 1,
            .bind = &p.alpha,
            .on_change = .on0(cx, b, Bound.changed),
            .track = .{ .layers = &.{ .{ .linear = .{ .deg = 90, .stops = &.{ .{ .color = .of(see_through) }, .{ .color = .of(opaque_color) } } } }, .{ .svg = &checks } } },
            .style = .{ .width = .pct(100) },
            .disabled = opts.disabled,
        }) else null,
        ui.div(cx, .{ .class = &.{&l.color_row} }).children(.{
            swatch(cx, p.at.color(p.alpha)),
            kit.textField(cx, .{
                .key = .of("hex"),
                .size = .sm,
                .disabled = opts.disabled,
                .placeholder = "#rrggbb",
                .style = .{ .flex_grow = 1, .flex_shrink = 1, .flex_basis = .zero, .min_width = .zero },
                .on_change = .on(cx, b, Bound.typed, .{}),
                .on_focus = .on0(cx, b, Bound.focused),
                .on_blur = .on0(cx, b, Bound.blurred),
            }, &p.hex),
        }),
    });
}

/// The color, over squares where they show through it.
fn swatch(cx: *RenderCx, c: Color) *Element {
    const class: []const *const style.Style = &.{&kit.look(cx).color_swatch};
    if (c.a >= 1) return ui.div(cx, .{ .class = class, .style = .{ .background = .of(c) } });
    return ui.div(cx, .{ .class = class, .style = .{ .background = .{ .layers = &.{
        .{ .linear = .{ .stops = &.{ .{ .color = .of(c) }, .{ .color = .of(c) } } } },
        .{ .svg = &checks },
    } } } });
}

/// `content` as a button that opens a picker under it, or a swatch of the color when it is
/// null. `opts.class` and `opts.style` are the button's, which is a `group` for hovers in it.
pub fn colorWell(cx: *RenderCx, opts: Options, content: anytype) *Element {
    const l = kit.look(cx);
    const p = cx.state(popup_mod.Popup, opts.key);
    p.button = p.buttonKey();
    const inside = if (@TypeOf(content) == @TypeOf(null)) swatch(cx, state.State(Color).of(opts).get(cx) orelse .black) else content;
    const well = ui.div(cx, .{ .key = opts.key, .style = .{ .position = .relative, .display = .flex } }).child(ui.button(cx, .{
        .focus = p.button,
        .class = opts.class,
        .style = opts.style,
        .disabled = opts.disabled,
        .group = true,
        .a11y = .{ .role = .button, .label = opts.label, .expanded = p.open },
        .on_click = .on(cx, p, toggle, .{}),
    }).children(inside));
    if (!p.open) return well;
    var inner = opts;
    inner.key = .of("picker");
    inner.class = &.{};
    inner.style = null;
    return well.child(ui.div(cx, .{
        .key = .of("popup"),
        .overlay = .{ .gap = 8, .margin = 8, .@"align" = .center, .past_window = true },
        .class = &.{&l.color_popup},
        .a11y = .{ .role = .dialog, .label = opts.label },
        .on_dismiss = .on(cx, p, popup_mod.dismissed, .{@as(u8, 0)}),
    }).child(colorPicker(cx, inner)));
}

fn toggle(p: *popup_mod.Popup, cx: *EventCx) void {
    if (p.open) return p.close(cx, true);
    p.open = true;
    cx.notify();
}

fn keyOf(p: *const Picker) Element.Key {
    return @fromBackingInt(std.hash.Wyhash.hash(0x6b69742d636c72, std.mem.asBytes(&@intFromPtr(p))) & ~@as(u64, 1) | 2);
}

const hues: style.Background = .linear(.{ .deg = 90, .stops = &.{
    .{ .color = .hex("#ff0000") }, .{ .color = .hex("#ffff00") }, .{ .color = .hex("#00ff00") }, .{ .color = .hex("#00ffff") },
    .{ .color = .hex("#0000ff") }, .{ .color = .hex("#ff00ff") }, .{ .color = .hex("#ff0000") },
} });

/// Grey and white squares, 5 px each.
const checks: scene.Svg = .{ .size = .{ 10, 10 }, .view = .{ 0, 0, 10, 10 }, .parts = &.{
    .{ .d = "M0 0h10v10h-10z", .fill = .hex("#ffffff") },
    .{ .d = "M0 0h5v5h-5zM5 5h5v5h-5z", .fill = .hex("#c8c8c8") },
} };
