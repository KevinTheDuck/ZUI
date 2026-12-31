//! A radio group and a segmented control, which select one of several values. Arrow keys move the
//! selection, and the group is a single tab stop.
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
        /// A second line in a radio group and in the list of a select or combo box. Used as the accessible description.
        description: ?[]const u8 = null,
        disabled: bool = false,
    };
}

pub fn Options(comptime T: type) type {
    return struct {
        /// The options in display order. For an enum, null uses its fields, with names converted to
        /// text: `last_week` is displayed as "Last week". For an optional enum, "None" comes first.
        options: ?[]const Option(T) = null,
        /// The accessible name of the group. Copied.
        label: ?[]const u8 = null,
        value: ?T = null,
        bind: ?*T = null,
        signal: ?*reactive.Signal(T) = null,
        on_change: ?element.Handler(state.Change(T)) = null,
        /// Arranges the items of a radio group horizontally.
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
            .class = if (o.description == null) &.{&l.check} else &.{ &l.check, &described },
            .disabled = opts.disabled or o.disabled,
            .a11y = .{ .role = .radio, .label = o.text, .description = o.description, .toggled = if (on) .on else .off },
            .on_click = if (on) null else s.setTo(cx, o.value),
        }).children(.{
            ui.div(cx, .{ .class = if (o.description == null) &.{ &l.check_box, &round } else &.{ &l.check_box, &round, &on_first_line }, .selected = on }).child(ui.div(cx, .{ .class = &.{&l.radio_dot}, .selected = on })),
            words(cx, o),
        }));
    }
    return group;
}

const radio_group: style.Style = .{ .display = .flex, .flex_direction = .column, .row_gap = .px(8) };
const radio_row: style.Style = .{ .display = .flex, .flex_wrap = .wrap, .column_gap = .px(16), .row_gap = .px(8) };
const round: style.Style = .{ .radius = .px(8) };

/// Added to the row of an option with a description, and to the mark at its start.
pub const described: style.Style = .{ .align_items = .start };
pub const on_first_line: style.Style = .{ .margin = .{ .top = .px(3) } };

/// The text of an option, above its description if it has one.
pub fn words(cx: *RenderCx, o: anytype) *Element {
    const text = ui.text(cx, .{}, o.text);
    const description = o.description orelse return text;
    return ui.div(cx, .{ .class = &.{&lines} }).children(.{ text, ui.text(cx, .{ .class = &.{&kit.look(cx).option_description} }, description) });
}

const lines: style.Style = .{ .display = .flex, .flex_direction = .column, .min_width = .px(0) };

/// Returns `given`, or if it is null the fields of the enum, after "None" for an optional one.
pub fn optionsOf(comptime T: type, given: ?[]const Option(T)) []const Option(T) {
    if (given) |g| return g;
    const none = @typeInfo(T) == .optional;
    const Named = if (none) @typeInfo(T).optional.child else T;
    if (@typeInfo(Named) != .@"enum") @panic("a control for " ++ @typeName(T) ++ " needs .options: only those of an enum have names of their own");
    return comptime blk: {
        const names = @typeInfo(Named).@"enum".field_names;
        var out: [names.len + @intFromBool(none)]Option(T) = undefined;
        if (none) out[0] = .{ .value = null, .text = "None" };
        for (names, out[@intFromBool(none)..]) |name, *o| o.* = .{ .value = @field(Named, name), .text = title(name) };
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

    const maybe = optionsOf(?Range, null);
    try std.testing.expectEqual(@as(usize, 3), maybe.len);
    try std.testing.expectEqualStrings("None", maybe[0].text);
    try std.testing.expectEqual(null, maybe[0].value);
    try std.testing.expectEqual(Range.day, maybe[1].value);
}
