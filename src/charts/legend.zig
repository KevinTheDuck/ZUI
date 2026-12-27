//! What a chart's colors stand for: a button for each, which hides and shows it.

const std = @import("std");
const style = @import("style");
const element = @import("element");
const App = @import("app").App;
const kit = @import("kit");

const ui = element.ui;
const ColorRef = style.ColorRef;

/// Which are hidden, by number; those past 64 always show.
pub const Hidden = struct {
    bits: u64 = 0,

    pub fn has(h: Hidden, i: usize) bool {
        return i < 64 and h.bits >> @intCast(i) & 1 == 1;
    }

    /// Hides or shows `i` of `n`, but never hides the last one that shows.
    pub fn toggle(h: *Hidden, i: usize, n: usize) void {
        if (i >= 64) return;
        const next = h.bits ^ @as(u64, 1) << @intCast(i);
        for (0..n) |k| {
            if (!(Hidden{ .bits = next }).has(k)) break;
        } else return;
        h.bits = next;
    }
};

/// The color of series or slice `i`: its own, whatever else shows.
pub fn colorOf(l: *const kit.Look.Charts, i: usize, given: ?ColorRef) ColorRef {
    return given orelse if (i < l.series.len) l.series[i] else l.rest;
}

/// One item of a legend; `view.hidden` and `view.toggled(cx, i)` are the chart's.
pub fn item(cx: *App.RenderCx, view: anytype, i: usize, name: []const u8, color: ColorRef, more: ?*element.Element) *element.Element {
    const l = &kit.look(cx).charts;
    const off = view.hidden.has(i);
    return ui.div(cx, .{
        .key = .of(i),
        .class = if (off) &.{ &l.legend_item, &l.legend_off } else &.{&l.legend_item},
        .a11y = .{ .role = .checkbox, .label = name, .toggled = if (off) .off else .on },
        .on_click = .on(cx, view, @TypeOf(view.*).toggled, .{i}),
    }).children(.{ ui.div(cx, .{ .class = &.{&l.swatch}, .style = .{ .background = if (off) .transparent else .color(color), .border = .all(.px(1), color) } }), name, more });
}
