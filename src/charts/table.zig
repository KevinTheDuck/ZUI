//! A chart's numbers as a table, for who reads them better so: beside the chart, or in its
//! place behind a switch.
//!
//!   if (self.as_table) charts.table(cx, .{ .chart = visits }) else charts.line(cx, visits)

const std = @import("std");
const style = @import("style");
const element = @import("element");
const App = @import("app").App;
const kit = @import("kit");
const xy = @import("xy.zig");

const ui = element.ui;
const Element = element.Element;
const RenderCx = App.RenderCx;

pub const Options = struct {
    /// The options the chart is made with.
    chart: xy.Options,
    /// The title over the names of the places.
    first: []const u8 = "",
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

const height: style.Style = .{ .height = .px(240) };

const Numbers = struct {
    chart: xy.Options,

    fn cell(self: *const Numbers, cx: *RenderCx, c: kit.Cell) *Element {
        var w: std.Io.Writer.Allocating = .init(cx.build.arena);
        if (c.column == 0) xy.writePlace(&self.chart, &w.writer, c.row) catch {} else {
            const v = self.chart.series[c.column - 1].values;
            xy.writeValue(&self.chart, &w.writer, if (c.row < v.len) v[c.row] else std.math.nan(f64)) catch {};
        }
        return ui.text(cx, .{}, w.written());
    }
};

pub fn table(cx: *RenderCx, opts: Options) *Element {
    return build(cx, opts) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
}

fn build(cx: *RenderCx, opts: Options) error{OutOfMemory}!*Element {
    const arena = cx.build.arena;
    const numbers = try arena.create(Numbers);
    numbers.* = .{ .chart = try xy.keep(arena, opts.chart) };
    const columns = try arena.alloc(kit.Column, opts.chart.series.len + 1);
    columns[0] = .{ .title = opts.first, .width = 120, .grow = 1 };
    for (columns[1..], numbers.chart.series) |*c, s| c.* = .{ .title = s.name, .width = 110, .@"align" = .end };
    return kit.table(cx, .{
        .columns = columns,
        .count = xy.placesIn(&numbers.chart),
        .label = opts.chart.label,
        .key = opts.key,
        .class = xy.classes(cx, &height, opts.class),
        .style = opts.style,
    }, numbers, .{ .cell = Numbers.cell });
}
