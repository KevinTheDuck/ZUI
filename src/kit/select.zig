//! A button that displays the selected value and opens a list of options. The options are
//! `kit.Option` values. For an enum, null uses its fields.
//!
//!   kit.select(cx, Theme, .{ .bind = &self.theme, .label = "Theme" })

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

const ui = element.ui;
const Element = element.Element;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;
const Popup = popup_mod.Popup;

pub fn Options(comptime T: type) type {
    return struct {
        /// The options in display order. For an enum, null uses its fields, and for an optional one "None" and its fields.
        options: ?[]const choice.Option(T) = null,
        /// The text displayed when no value is selected.
        placeholder: []const u8 = "Select",
        /// The accessible name. Copied.
        label: ?[]const u8 = null,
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
    const parts = [_]*const style.Style{
        &l.button,
        &l.variant.secondary,
        switch (opts.size) {
            inline else => |z| &@field(l.size, @tagName(z)),
        },
        &l.select,
    };
    const button = ui.button(cx, .{
        .key = opts.key,
        .focus = p.button,
        .class = state.classes(cx, &parts, opts.class),
        .style = opts.style,
        .disabled = opts.disabled,
        .a11y = .{ .role = .combo_box, .label = opts.label, .expanded = p.open },
        .on_click = .on(cx, p, popup_mod.toggle, .{start}),
        .on_key_down = .on(cx, p, popup_mod.buttonKeys, .{ start, if (at != null) start else last }),
    }).children(.{
        if (at) |i| ui.text(cx, .{}, options[i].text) else ui.text(cx, .{ .class = &.{&l.placeholder} }, opts.placeholder),
        ui.icon(cx, .{ .class = &.{&l.placeholder} }, l.down_icon, 16),
    });
    if (!p.open) return button;

    const list = ui.div(cx, .{
        .overlay = .{ .gap = 4, .margin = 8, .past_window = true },
        .class = &.{ &l.menu, &l.select_list },
        .a11y = .{ .role = .list_box, .label = opts.label },
        .on_dismiss = .on(cx, p, popup_mod.dismissed, .{@as(u8, 0)}),
        .on_key_down = .on(cx, p, popup_mod.tabOut, .{}),
        .on_click = .on0(cx, p, stop),
    });
    for (options, 0..) |o, i| {
        const on = at == i;
        list.add(ui.div(cx, .{
            .focus = p.itemKey(0, i),
            .class = &.{&l.menu_item},
            .disabled = o.disabled,
            .a11y = .{ .role = .option, .toggled = if (on) .on else .off },
            .on_click = popup_mod.closing(cx, p, s.setTo(cx, o.value)),
            .on_mouse_enter = .on(cx, p, hovered, .{i}),
        }).children(.{
            ui.div(cx, .{ .class = &.{&l.menu_lead} }).child(if (on) ui.icon(cx, .{}, l.check_icon, 14) else null),
            o.text,
        }));
    }
    return button.child(list);
}

fn stop(_: *Popup, e: *element.MouseEvent) void {
    e.stop();
}

fn hovered(p: *Popup, cx: *EventCx, i: usize) void {
    cx.focus(p.itemKey(0, i));
}
