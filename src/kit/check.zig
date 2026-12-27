//! A checkbox and a switch. Clicking the text also toggles the control.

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
    /// The text beside the checkbox. Used as the accessible name.
    text: []const u8 = "",
    /// The accessible name if `text` is empty. Copied.
    label: ?[]const u8 = null,
    /// Displays the indeterminate state. Clicking checks the checkbox.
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

/// The options of a switch.
pub const SwitchOptions = struct {
    /// The text beside the switch. Used as the accessible name.
    text: []const u8 = "",
    /// The accessible name if `text` is empty. Copied.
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
    if (opts.mixed) box.add(ui.icon(cx, .{}, l.mixed_icon, .px(12))) else if (on) box.add(ui.icon(cx, .{}, l.check_icon, .px(12)));
    return withText(cx, row.child(box), opts.text);
}

/// Creates a switch, for settings that take effect immediately.
pub fn toggleSwitch(cx: *RenderCx, opts: SwitchOptions) *Element {
    const l = kit.look(cx);
    const on = state.State(bool).of(opts).get(cx) orelse false;
    const row = control(cx, opts, .toggle_switch, on, false);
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
