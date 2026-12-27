//! Pie and donut charts.

const std = @import("std");
const style = @import("style");
const element = @import("element");
const App = @import("app").App;
const kit = @import("kit");
const scale = @import("scale.zig");
const legend = @import("legend.zig");
const xy = @import("xy.zig");

const ui = element.ui;
const Canvas = element.Canvas;
const Element = element.Element;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;
const Writer = std.Io.Writer;

pub const Slice = struct {
    name: []const u8,
    /// The size of the slice relative to the others. Slices with values of 0 or less are not
    /// displayed.
    value: f64,
    color: ?style.ColorRef = null,
};

pub const Options = struct {
    /// Six slices or fewer are recommended. Combine smaller values into one slice.
    slices: []const Slice,
    /// The radius of the hole relative to the chart, from 0 to 0.9. The total or the hovered slice
    /// is displayed inside it.
    hole: f32 = 0.6,
    write: ?*const fn (w: *Writer, v: f64) Writer.Error!void = null,
    /// Displays a legend with the name and share of each slice. Slices can be hidden by clicking
    /// their entry.
    legend: bool = true,
    on_pick: ?element.Handler(xy.Pick) = null,
    /// The accessible name.
    label: []const u8,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

pub fn pie(cx: *RenderCx, opts: Options) *Element {
    const kept = keep(cx.build.arena, opts) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
    return cx.mount(xy.keyOf(cx, opts.key), Pie, .{ .props = .{ .renders = cx.renders(), .opts = kept } });
}

fn keep(arena: std.mem.Allocator, opts: Options) error{OutOfMemory}!Options {
    var o = opts;
    const slices = try arena.dupe(Slice, opts.slices);
    for (slices) |*s| s.name = try arena.dupe(u8, s.name);
    o.slices = slices;
    o.label = try arena.dupe(u8, opts.label);
    o.class = try arena.dupe(*const style.Style, opts.class);
    if (opts.style) |s| o.style = try style.deep_copy.copy(arena, s);
    return o;
}

const Pie = struct {
    props: Props,
    at: ?usize = null,
    hidden: legend.Hidden = .{},

    const Props = struct { renders: u64, opts: Options };
    const row: style.Style = .{ .flex_direction = .row, .align_items = .center, .gap = .px(24), .height = .px(180) };
    const round: style.Style = .{ .flex_grow = 0, .flex_shrink = 0, .flex_basis = .auto, .height = .pct(100), .aspect_ratio = 1 };
    const names: style.Style = .{ .display = .flex, .flex_direction = .column, .gap = .px(2), .min_width = .px(0) };
    const share: style.Style = .{ .margin = .{ .left = .auto }, .padding = .{ .left = .px(16) }, .font_weight = 600 };

    pub fn render(self: *Pie, cx: *RenderCx) *Element {
        const o = &self.props.opts;
        const l = &kit.look(cx).charts;
        if (self.at) |a| if (a >= o.slices.len) {
            self.at = null;
        };
        const all = self.whole();
        const box = ui.div(cx, .{
            .class = xy.classes(cx, &l.chart, xy.classes(cx, &row, o.class)),
            .style = o.style,
            .a11y = .{ .role = .group, .label = o.label },
        });
        box.add(ui.canvas(cx, .{
            .key = .of("plot"),
            .focus = .of(@intFromPtr(self)),
            .class = &.{ &l.plot, &round },
            .a11y = .{ .role = .image, .label = o.label, .description = if (self.at) |i| ui.fmt(cx, "{s} {s}, {d:.0}%", .{ o.slices[i].name, self.written(cx.build.arena, o.slices[i].value), self.percent(i, all) }) else null, .live = .polite },
            .on_mouse_move = .on(cx, self, moved, .{}),
            .on_mouse_leave = .on(cx, self, left, .{}),
            .on_click = if (o.on_pick != null) .on(cx, self, clicked, .{}) else null,
            .on_key_down = .on(cx, self, keys, .{}),
            .on_blur = .on(cx, self, left, .{}),
        }, .on(cx, self, draw, .{l})));
        if (o.legend) {
            const list = ui.div(cx, .{ .class = &.{&names} });
            for (o.slices, 0..) |s, i| list.add(legend.item(cx, self, i, s.name, legend.colorOf(l, i, s.color), ui.text(cx, .{ .class = &.{&share} }, if (self.hidden.has(i)) "" else ui.fmt(cx, "{d:.0}%", .{self.percent(i, all)}))));
            box.add(list);
        }
        return box;
    }

    fn written(self: *const Pie, arena: std.mem.Allocator, v: f64) []const u8 {
        var w: Writer.Allocating = .init(arena);
        (if (self.props.opts.write) |f| f(&w.writer, v) else scale.writeShort(&w.writer, v)) catch {};
        return w.written();
    }

    fn size(self: *const Pie, i: usize) f64 {
        const v = self.props.opts.slices[i].value;
        return if (self.hidden.has(i) or !std.math.isFinite(v)) 0 else @max(0, v);
    }

    fn whole(self: *const Pie) f64 {
        var sum: f64 = 0;
        for (0..self.props.opts.slices.len) |i| sum += self.size(i);
        return sum;
    }

    fn percent(self: *const Pie, i: usize, all: f64) f64 {
        return if (all > 0) self.size(i) / all * 100 else 0;
    }

    fn draw(self: *Pie, c: *Canvas, l: *const kit.Look.Charts) void {
        const o = &self.props.opts;
        const all = self.whole();
        const mid = [2]f32{ c.width / 2, c.height / 2 };
        // What the pointer is on reaches out by 3.
        const outer = @min(c.width, c.height) / 2 - 4;
        if (outer <= 4) return;
        const inner = outer * std.math.clamp(o.hole, 0, 0.9);
        if (all <= 0) return c.circle(mid, outer, .{ .border = 1, .border_color = l.grid });
        var from: f32 = -std.math.pi / 2.0;
        for (o.slices, 0..) |s, i| {
            const turn: f32 = @floatCast(self.size(i) / all * std.math.tau);
            if (turn <= 0) continue;
            defer from += turn;
            const r = outer + if (self.at == i) @as(f32, 3) else 0;
            var p = c.path();
            // Two pixels of the surface between it and the next, as wide inside as outside.
            const alone = turn > std.math.tau - 1e-3;
            const gap_out: f32 = if (alone) 0 else @min(1 / r, turn / 2);
            const gap_in: f32 = if (alone or inner <= 0) 0 else @min(1 / inner, turn / 2);
            p.arc(mid[0], mid[1], r, from + gap_out, from + turn - gap_out);
            if (inner > 0) p.arc(mid[0], mid[1], inner, from + turn - gap_in, from + gap_in) else if (!alone) p.lineTo(mid[0], mid[1]);
            p.close();
            c.fill(&p, .{ .color = legend.colorOf(l, i, s.color) });
            c.region(i, .{ .path = &p });
        }
        if (inner < 26) return;
        const shown = if (self.at) |i| self.size(i) else all;
        const room = inner * 1.7;
        var big: Canvas.Text = .{ .size = std.math.clamp(inner * 0.42, 12, 30), .weight = 600, .color = l.text, .x = .center, .y = .center };
        const value = self.written(c.arena, shown);
        const wide = c.measure(value, big)[0];
        if (wide > room) big.size = big.size.? * room / wide;
        c.text(value, .{ mid[0], mid[1] - 6 }, big);
        const under: Canvas.Text = .{ .size = 11, .color = l.muted, .x = .center };
        const name = if (self.at) |i| o.slices[i].name else "in all";
        if (c.measure(name, under)[0] <= room) c.text(name, .{ mid[0], mid[1] + big.size.? / 2 }, under);
    }

    fn go(self: *Pie, cx: *EventCx, to: ?usize) void {
        if (self.at == to) return;
        self.at = to;
        cx.notify();
    }

    fn moved(self: *Pie, cx: *EventCx, e: *element.MouseEvent) void {
        self.go(cx, e.region);
    }

    fn left(self: *Pie, cx: *EventCx) void {
        self.go(cx, null);
    }

    fn clicked(self: *Pie, _: *element.MouseEvent) void {
        if (self.at) |i| self.pick(i);
    }

    fn pick(self: *Pie, i: usize) void {
        var e: xy.Pick = .{ .index = i };
        if (self.props.opts.on_pick) |h| h.call(&e);
    }

    fn keys(self: *Pie, cx: *EventCx, e: *element.KeyEvent) void {
        const n = self.props.opts.slices.len;
        if (n == 0 or self.whole() <= 0 or @as(u8, @bitCast(e.mods)) != 0) return;
        const by: usize = switch (e.code) {
            .right, .down => 1,
            .left, .up => n - 1,
            .escape => {
                if (self.at == null) return;
                e.stop();
                return self.go(cx, null);
            },
            .enter => return if (self.at) |a| self.pick(a),
            else => return,
        };
        var i = if (self.at) |a| (a + by) % n else if (by == 1) 0 else n - 1;
        // One that is hidden, or nothing, is passed over.
        while (self.size(i) <= 0) i = (i + by) % n;
        self.go(cx, i);
        e.stop();
    }

    pub fn toggled(self: *Pie, cx: *EventCx, i: usize) void {
        self.hidden.toggle(i, self.props.opts.slices.len);
        self.at = null;
        cx.notify();
    }
};
