//! One of a few values: a radio group, or a segmented control. Both are radio groups to the
//! keyboard: Tab stops once, at the picked item, and arrows pick the next.
//!
//!   kit.segmented(cx, Range, .{ .bind = &self.range })              // an enum's fields
//!   kit.radioGroup(cx, u8, .{ .options = &.{ .{ .value = 1, .text = "One" }, ... }, ... })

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

pub fn Option(comptime T: type) type {
    return struct {
        value: T,
        text: []const u8,
        disabled: bool = false,
    };
}

pub fn Options(comptime T: type) type {
    return struct {
        /// The choices, in order; for an enum, its fields when null, each shown as its name
        /// with a capital and spaces (`last_week` as "Last week"). Empty shows none.
        options: ?[]const Option(T) = null,
        /// The group's accessible name. Copied.
        label: ?[]const u8 = null,
        value: ?T = null,
        bind: ?*T = null,
        signal: ?*reactive.Signal(T) = null,
        on_change: ?element.Handler(state.Change(T)) = null,
        /// A radio group's items go across instead of down.
        row: bool = false,
        disabled: bool = false,
        key: Element.Key = .none,
        class: []const *const style.Style = &.{},
        style: ?style.Style = null,
    };
}

pub fn segmented(cx: *RenderCx, comptime T: type, opts: Options(T)) *Element {
    const l = kit.look(cx);
    const s = state.State(T).of(opts);
    const picked = s.get(cx);
    const group = ui.div(cx, .{ .key = opts.key, .class = state.classes(cx, &.{&l.segmented}, opts.class), .style = opts.style, .a11y = .{ .role = .radio_group, .label = opts.label } });
    for (optionsOf(T, opts.options)) |o| {
        const on = if (picked) |p| state.same(p, o.value) else false;
        group.add(ui.div(cx, .{
            .class = &.{&l.segment},
            .selected = on,
            .disabled = opts.disabled or o.disabled,
            .a11y = .{ .role = .radio, .toggled = if (on) .on else .off },
            .on_click = if (on) null else s.setTo(cx, o.value),
        }).child(o.text));
    }
    return group;
}

pub fn radioGroup(cx: *RenderCx, comptime T: type, opts: Options(T)) *Element {
    const l = kit.look(cx);
    const s = state.State(T).of(opts);
    const picked = s.get(cx);
    const group = ui.div(cx, .{
        .key = opts.key,
        .class = state.classes(cx, &.{if (opts.row) &radio_row else &radio_group}, opts.class),
        .style = opts.style,
        .a11y = .{ .role = .radio_group, .label = opts.label },
    });
    for (optionsOf(T, opts.options)) |o| {
        const on = if (picked) |p| state.same(p, o.value) else false;
        group.add(ui.div(cx, .{
            .class = &.{&l.check},
            .disabled = opts.disabled or o.disabled,
            .a11y = .{ .role = .radio, .toggled = if (on) .on else .off },
            .on_click = if (on) null else s.setTo(cx, o.value),
        }).children(.{
            ui.div(cx, .{ .class = &.{ &l.check_box, &round }, .selected = on }).child(ui.div(cx, .{ .class = &.{&l.radio_dot}, .selected = on })),
            o.text,
        }));
    }
    return group;
}

const radio_group: style.Style = .{ .display = .flex, .flex_direction = .column, .row_gap = .px(8) };
const radio_row: style.Style = .{ .display = .flex, .flex_wrap = .wrap, .column_gap = .px(16), .row_gap = .px(8) };
const round: style.Style = .{ .radius = .all(.px(8)) };

/// `given`, or for an enum with none given, its fields.
pub fn optionsOf(comptime T: type, given: ?[]const Option(T)) []const Option(T) {
    if (given) |g| return g;
    if (@typeInfo(T) != .@"enum") return &.{};
    return comptime blk: {
        const names = @typeInfo(T).@"enum".field_names;
        var out: [names.len]Option(T) = undefined;
        for (names, 0..) |name, i| out[i] = .{ .value = @field(T, name), .text = title(name) };
        const all = out;
        break :blk &all;
    };
}

fn title(comptime name: []const u8) []const u8 {
    comptime {
        var buf: [name.len]u8 = undefined;
        for (name, 0..) |c, i| buf[i] = if (c == '_') ' ' else c;
        if (buf.len > 0) buf[0] = std.ascii.toUpper(buf[0]);
        const out = buf;
        return &out;
    }
}

test "an enum's fields name its options" {
    const Range = enum { day, last_week };
    const o = optionsOf(Range, null);
    try std.testing.expectEqual(@as(usize, 2), o.len);
    try std.testing.expectEqualStrings("Last week", o[1].text);
    try std.testing.expectEqual(Range.last_week, o[1].value);
    try std.testing.expectEqual(@as(usize, 0), optionsOf(Range, &.{}).len);
}
