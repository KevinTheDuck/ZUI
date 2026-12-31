//! A button that displays the selected value and opens a list of options. The options are
//! `kit.Option` values. For an enum, null uses its fields.
//!
//!   kit.select(cx, Theme, .{ .label = "Theme", .bind = &self.theme })
//!   kit.select(cx, ?Plan, .{ .label = "Plan", .bind = &self.plan, .form = &self.form, .check = if (self.plan == null) "Pick a plan" else null })

const std = @import("std");
const reactive = @import("reactive");
const style = @import("style");
const element = @import("element");
const App = @import("app").App;
const Look = @import("Look.zig");
const kit = @import("root.zig");
const state = @import("state.zig");
const choice = @import("choice.zig");
const popup_mod = @import("popup.zig");
const form_mod = @import("form.zig");

const ui = element.ui;
const Element = element.Element;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;
const Popup = popup_mod.Popup;

pub fn Options(comptime T: type) type {
    return struct {
        /// The options in display order. For an enum, null uses its fields, and for an optional one "None" and its fields.
        options: ?[]const choice.Option(T) = null,
        /// The label above the control. Used as the accessible name. Copied.
        label: ?[]const u8 = null,
        /// The text displayed when no value is selected. The accessible name if there is no label.
        placeholder: []const u8 = "Select",
        /// The text below the control. Used as the accessible description. Copied.
        description: ?[]const u8 = null,
        /// An error message. Displayed immediately, instead of the description. Copied.
        error_text: ?[]const u8 = null,
        /// An error message, or null if the value is valid. Displayed after the user leaves the
        /// control or attempts to submit the form.
        check: ?[]const u8 = null,
        /// The form that contains the control. It cannot be submitted while `check` is set.
        form: ?*form_mod.Form = null,
        /// Places the control at the end of a row, after the label and description.
        row: bool = false,
        value: ?T = null,
        bind: ?*T = null,
        signal: ?*reactive.Signal(T) = null,
        on_change: ?element.Handler(state.Change(T)) = null,
        size: Look.Size = .md,
        disabled: bool = false,
        key: Element.Key = .none,
        focus: Element.Key = .none,
        class: []const *const style.Style = &.{},
        style: ?style.Style = null,
    };
}

pub fn select(cx: *RenderCx, comptime T: type, opts: Options(T)) *Element {
    const l = kit.look(cx);
    const p = cx.state(Popup, opts.key);
    const watch = cx.state(form_mod.Watch, opts.key);
    p.button = if (opts.focus != .none) opts.focus else p.buttonKey();
    const s = state.State(T).of(opts);
    const options = choice.optionsOf(T, opts.options);
    const picked = s.get(cx);
    var at: ?usize = null;
    var first: ?usize = null;
    var last: usize = 0;
    for (options, 0..) |o, i| {
        if (picked) |v| if (at == null and state.same(v, o.value)) {
            at = i;
        };
        if (o.disabled) continue;
        if (first == null) first = i;
        last = i;
    }
    // Opening puts focus on the picked option, as a native select does, if it can take it.
    const start = (if (at) |i| (if (options[i].disabled) null else i) else null) orelse first orelse 0;
    const field: form_mod.FieldOptions = .{
        .label = opts.label orelse "",
        .description = opts.description,
        .error_text = opts.error_text,
        .check = opts.check,
        .form = opts.form,
        .row = opts.row,
        .key = opts.key,
        .class = opts.class,
        .style = opts.style,
    };
    const bare = opts.label == null and opts.description == null and opts.error_text == null and opts.check == null and opts.form == null;
    const problem = form_mod.problemOf(field, watch);
    const name = opts.label orelse opts.placeholder;
    const none: style.Style = .{};
    const parts = [_]*const style.Style{
        &l.button,
        &l.variant.secondary,
        switch (opts.size) {
            inline else => |z| &@field(l.size, @tagName(z)),
        },
        &l.select,
        if (problem != null) &l.field_invalid else &none,
    };
    const button = ui.button(cx, .{
        .key = if (bare) opts.key else .none,
        .focus = p.button,
        .class = state.classes(cx, &parts, if (bare) opts.class else &.{}),
        .style = if (bare) opts.style else null,
        .disabled = opts.disabled,
        .a11y = .{ .role = .combo_box, .label = name, .description = problem orelse opts.description, .invalid = problem != null, .expanded = p.open },
        .on_click = .on(cx, p, popup_mod.toggle, .{start}),
        .on_key_down = .on(cx, p, popup_mod.buttonKeys, .{ start, if (at != null) start else last }),
    }).children(.{
        if (at) |i| ui.text(cx, .{}, options[i].text) else ui.text(cx, .{ .class = &.{&l.placeholder} }, opts.placeholder),
        ui.icon(cx, .{ .class = &.{&l.placeholder} }, l.down_icon, .px(16)),
    });
    if (p.open) button.add(listOf(cx, T, l, p, s, options, at, name));
    return if (bare) button else form_mod.around(cx, field, watch, button, null);
}

fn listOf(cx: *RenderCx, comptime T: type, l: *const Look, p: *Popup, s: state.State(T), options: []const choice.Option(T), at: ?usize, name: []const u8) *Element {
    const list = ui.div(cx, .{
        .overlay = .{ .gap = .px(4), .margin = .px(8), .past_window = true },
        .class = &.{ &l.menu, &l.select_list },
        .a11y = .{ .role = .list_box, .label = name },
        .on_dismiss = .on(cx, p, popup_mod.dismissed, .{@as(u8, 0)}),
        .on_key_down = .on(cx, p, popup_mod.tabOut, .{}),
        .on_click = .on0(cx, p, stop),
    });
    for (options, 0..) |o, i| {
        const on = at == i;
        list.add(ui.div(cx, .{
            .focus = p.itemKey(0, i),
            .class = if (o.description == null) &.{&l.menu_item} else &.{ &l.menu_item, &l.option_described },
            .disabled = o.disabled,
            .a11y = .{ .role = .option, .label = o.text, .description = o.description, .toggled = if (on) .on else .off },
            .on_click = popup_mod.closing(cx, p, s.setTo(cx, o.value)),
            .on_mouse_enter = .on(cx, p, hovered, .{i}),
        }).children(.{
            ui.div(cx, .{ .class = if (o.description == null) &.{&l.menu_lead} else &.{ &l.menu_lead, &choice.on_first_line } }).child(if (on) ui.icon(cx, .{}, l.check_icon, .px(14)) else null),
            choice.words(cx, o),
        }));
    }
    return list;
}

fn stop(_: *Popup, e: *element.MouseEvent) void {
    e.stop();
}

fn hovered(p: *Popup, cx: *EventCx, i: usize) void {
    cx.focus(p.itemKey(0, i));
}
