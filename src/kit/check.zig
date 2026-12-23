//! A checkbox and a switch: a box or track before its text, the whole row clickable.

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

pub const Options = struct {
    /// Shown after the box, and its accessible name.
    text: []const u8 = "",
    /// The accessible name, when there is no `text`. Copied.
    label: ?[]const u8 = null,
    /// Neither checked nor not, as a "select all" over some items is; clicking checks it.
    mixed: bool = false,
    value: ?bool = null,
    bind: ?*bool = null,
    signal: ?*reactive.Signal(bool) = null,
    on_change: ?element.Handler(state.Change(bool)) = null,
    disabled: bool = false,
    key: Element.Key = .none,
    focus: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// A switch's options: a checkbox's, but it is always on or off.
pub const SwitchOptions = struct {
    /// Shown after the track, and its accessible name.
    text: []const u8 = "",
    /// The accessible name, when there is no `text`. Copied.
    label: ?[]const u8 = null,
    value: ?bool = null,
    bind: ?*bool = null,
    signal: ?*reactive.Signal(bool) = null,
    on_change: ?element.Handler(state.Change(bool)) = null,
    disabled: bool = false,
    key: Element.Key = .none,
    focus: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

pub fn checkbox(cx: *RenderCx, opts: Options) *Element {
    const l = kit.look(cx);
    const on = state.State(bool).of(opts).get(cx) orelse false;
    const row = control(cx, opts, .checkbox, on, opts.mixed);
    const box = ui.div(cx, .{ .class = &.{&l.check_box}, .selected = on or opts.mixed });
    if (opts.mixed) box.add(ui.icon(cx, .{}, l.mixed_icon, 12)) else if (on) box.add(ui.icon(cx, .{}, l.check_icon, 12));
    return withText(cx, row.child(box), opts.text);
}

/// A switch: for a setting that takes effect at once, where a checkbox is for a choice that
/// is submitted.
pub fn toggleSwitch(cx: *RenderCx, opts: SwitchOptions) *Element {
    const l = kit.look(cx);
    const on = state.State(bool).of(opts).get(cx) orelse false;
    const row = control(cx, opts, .@"switch", on, false);
    const track = ui.div(cx, .{ .class = &.{&l.switch_track}, .selected = on })
        .child(ui.div(cx, .{ .class = &.{&l.switch_thumb}, .selected = on }));
    return withText(cx, row.child(track), opts.text);
}

fn control(cx: *RenderCx, opts: anytype, role: element.A11y.Role, on: bool, mixed: bool) *Element {
    const l = kit.look(cx);
    return ui.div(cx, .{
        .key = opts.key,
        .focus = opts.focus,
        .class = state.classes(cx, &.{&l.check}, opts.class),
        .style = opts.style,
        .disabled = opts.disabled,
        .a11y = .{ .role = role, .label = opts.label, .toggled = if (mixed) .mixed else if (on) .on else .off },
        .on_click = state.State(bool).of(opts).setTo(cx, mixed or !on),
    });
}

fn withText(cx: *RenderCx, row: *Element, text: []const u8) *Element {
    if (text.len > 0) row.add(ui.text(cx, .{}, text));
    return row;
}
