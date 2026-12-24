//! Lines, areas and bars: values of one or more series over the same places.

const std = @import("std");
const scene = @import("scene");
const style = @import("style");
const element = @import("element");
const App = @import("app").App;
const kit = @import("kit");
const scale = @import("scale.zig");
const legend = @import("legend.zig");

const ui = element.ui;
const Canvas = element.Canvas;
const Element = element.Element;
const ColorRef = style.ColorRef;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;
const Writer = std.Io.Writer;

pub const Series = struct {
    name: []const u8,
    /// One for each place along the chart; `nan` where there is none.
    values: []const f64,
    /// The look's next unless given.
    color: ?ColorRef = null,
};

/// What is along the chart, a place for each value.
pub const X = union(enum) {
    /// 1, 2, 3.
    index,
    names: []const []const u8,
    /// Numbers from low to high, as far apart as they are, for lines and areas: written by
    /// `write_x`, as for times.
    numbers: []const f64,
};

/// A value to compare with, as a limit or a target, as a dashed line with its name.
pub const Mark = struct { value: f64, name: []const u8 };

/// The values of a place were clicked, or picked with Enter.
pub const Pick = struct { index: usize };

pub const Options = struct {
    series: []const Series,
    x: X = .index,
    /// The least and most on the axis of values; round numbers around them when null.
    min: ?f64 = null,
    max: ?f64 = null,
    /// Series sit on one another, for areas and bars.
    stacked: bool = false,
    /// Bars go from the left, their names beside them: for long names.
    across: bool = false,
    /// Bars have their value written at their end, where it fits.
    values: bool = false,
    marks: []const Mark = &.{},
    /// How a value is written, as with a unit.
    write: ?*const fn (w: *Writer, v: f64) Writer.Error!void = null,
    write_x: ?*const fn (w: *Writer, v: f64) Writer.Error!void = null,
    /// The numbers and lines around it; without, a small chart in a line of text or a tile.
    axes: bool = true,
    /// With two series or more, when null.
    legend: ?bool = null,
    on_pick: ?element.Handler(Pick) = null,
    /// What it shows, its accessible name.
    label: []const u8,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

const Kind = enum { line, area, bar };

pub fn line(cx: *RenderCx, opts: Options) *Element {
    return show(cx, .line, opts);
}

pub fn area(cx: *RenderCx, opts: Options) *Element {
    return show(cx, .area, opts);
}

pub fn bar(cx: *RenderCx, opts: Options) *Element {
    return show(cx, .bar, opts);
}

/// `opts` in memory that lasts until the view that shows the chart renders again.
pub fn keep(arena: std.mem.Allocator, opts: Options) error{OutOfMemory}!Options {
    var o = opts;
    const series = try arena.dupe(Series, opts.series);
    for (series) |*s| {
        s.name = try arena.dupe(u8, s.name);
        s.values = try arena.dupe(f64, s.values);
    }
    o.series = series;
    o.x = switch (opts.x) {
        .index => .index,
        .numbers => |n| .{ .numbers = try arena.dupe(f64, n) },
        .names => |n| blk: {
            const names = try arena.dupe([]const u8, n);
            for (names) |*s| s.* = try arena.dupe(u8, s.*);
            break :blk .{ .names = names };
        },
    };
    const marks = try arena.dupe(Mark, opts.marks);
    for (marks) |*m| m.name = try arena.dupe(u8, m.name);
    o.marks = marks;
    o.label = try arena.dupe(u8, opts.label);
    o.class = try arena.dupe(*const style.Style, opts.class);
    if (opts.style) |s| o.style = try style.deep_copy.copy(arena, s);
    return o;
}

const Id = struct { used: bool = false };

/// A key of the chart's own among those of its view.
pub fn keyOf(cx: *RenderCx, given: Element.Key) Element.Key {
    return if (given != .none) given else .of(@intFromPtr(cx.state(Id, .none)));
}

fn show(cx: *RenderCx, kind: Kind, opts: Options) *Element {
    const kept = keep(cx.build.arena, opts) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
    return cx.mount(keyOf(cx, opts.key), Chart, .{ .props = .{ .renders = cx.renders(), .kind = kind, .opts = kept } });
}

/// How many places `o` has.
pub fn placesIn(o: *const Options) usize {
    var n: usize = switch (o.x) {
        .index => 0,
        .names => |x| x.len,
        .numbers => |x| x.len,
    };
    for (o.series) |s| n = @max(n, s.values.len);
    if (o.x == .numbers) n = @min(n, o.x.numbers.len);
    return n;
}

/// Writes the name of place `i`.
pub fn writePlace(o: *const Options, w: *Writer, i: usize) Writer.Error!void {
    switch (o.x) {
        .index => try w.print("{d}", .{i + 1}),
        .names => |x| if (i < x.len) try w.writeAll(x[i]),
        .numbers => |x| if (i < x.len) (if (o.write_x) |f| try f(w, x[i]) else try scale.writeShort(w, x[i])),
    }
}

pub fn writeValue(o: *const Options, w: *Writer, v: f64) Writer.Error!void {
    return if (o.write != null and std.math.isFinite(v)) o.write.?(w, v) else scale.writeShort(w, v);
}

/// Its own view, so that following the pointer renders the chart alone.
const Chart = struct {
    props: Props,
    /// The place whose values show.
    at: ?usize = null,
    hidden: legend.Hidden = .{},
    /// Where the last drawing put the plot, for the pointer.
    plot: Box = .{},

    const Props = struct { renders: u64, kind: Kind, opts: Options };
    const Box = struct { x: f32 = 0, y: f32 = 0, w: f32 = 0, h: f32 = 0 };

    pub fn render(self: *Chart, cx: *RenderCx) *Element {
        const o = &self.props.opts;
        const l = &kit.look(cx).charts;
        const n = placesIn(o);
        if (self.at) |a| if (a >= n) {
            self.at = null;
        };
        const root = ui.div(cx, .{
            .class = classes(cx, &l.chart, o.class),
            .style = o.style,
            .a11y = .{ .role = .group, .label = o.label },
        });
        if (o.legend orelse (o.series.len > 1)) {
            const row = ui.div(cx, .{ .class = &.{&l.legend} });
            for (o.series, 0..) |s, i| row.add(legend.item(cx, self, i, s.name, legend.colorOf(l, i, s.color), null));
            root.add(row);
        }
        root.add(ui.canvas(cx, .{
            .key = .of("plot"),
            .focus = if (o.axes) .of(@intFromPtr(self)) else .none,
            .class = &.{&l.plot},
            .a11y = .{ .role = .image, .label = o.label, .description = self.said(cx), .live = .polite },
            .on_mouse_move = .on(cx, self, moved, .{}),
            .on_mouse_leave = .on(cx, self, left, .{}),
            .on_click = if (o.on_pick != null) .on(cx, self, clicked, .{}) else null,
            .on_key_down = .on(cx, self, keys, .{}),
            .on_blur = .on(cx, self, left, .{}),
        }, .on(cx, self, draw, .{l})));
        return root;
    }

    /// The values that show, for a screen reader.
    fn said(self: *const Chart, cx: *RenderCx) ?[]const u8 {
        const o = &self.props.opts;
        const i = self.at orelse return null;
        var w: Writer.Allocating = .init(cx.build.arena);
        self.say(o, &w.writer, i) catch return null;
        return w.written();
    }

    fn say(self: *const Chart, o: *const Options, w: *Writer, i: usize) Writer.Error!void {
        try writePlace(o, w, i);
        for (o.series, 0..) |s, k| if (!self.hidden.has(k)) {
            try w.print(", {s} ", .{s.name});
            try writeValue(o, w, valueAt(s, i));
        };
    }

    // Following the pointer and the keys

    fn go(self: *Chart, cx: *EventCx, to: ?usize) void {
        if (self.at == to) return;
        self.at = to;
        cx.notify();
    }

    fn moved(self: *Chart, cx: *EventCx, e: *element.MouseEvent) void {
        const n = placesIn(&self.props.opts);
        const p = self.plot;
        if (n == 0 or p.w <= 0 or p.h <= 0) return;
        const x = e.local[0] - p.x;
        const y = e.local[1] - p.y;
        if (x < -8 or y < -8 or x > p.w + 8 or y > p.h + 8) return self.go(cx, null);
        self.go(cx, self.nearest(if (self.turned()) y / p.h else x / p.w, n));
    }

    fn nearest(self: *const Chart, share: f32, n: usize) usize {
        if (self.props.kind == .bar) return @intFromFloat(std.math.clamp(@floor(share * @as(f32, @floatFromInt(n))), 0, @as(f32, @floatFromInt(n - 1))));
        var lo: usize = 0;
        var hi = n - 1;
        while (hi - lo > 1) {
            const mid = (lo + hi) / 2;
            if (self.placeShare(mid, n) <= share) lo = mid else hi = mid;
        }
        return if (share - self.placeShare(lo, n) <= self.placeShare(hi, n) - share) lo else hi;
    }

    fn left(self: *Chart, cx: *EventCx) void {
        self.go(cx, null);
    }

    fn clicked(self: *Chart, _: *element.MouseEvent) void {
        if (self.at) |i| self.pick(i);
    }

    fn pick(self: *Chart, i: usize) void {
        var e: Pick = .{ .index = i };
        if (self.props.opts.on_pick) |h| h.call(&e);
    }

    fn keys(self: *Chart, cx: *EventCx, e: *element.KeyEvent) void {
        const n = placesIn(&self.props.opts);
        if (n == 0 or @as(u8, @bitCast(e.mods)) != 0) return;
        self.go(cx, switch (e.code) {
            .left, .up => if (self.at) |a| a -| 1 else n - 1,
            .right, .down => if (self.at) |a| @min(a + 1, n - 1) else 0,
            .home => 0,
            .end => n - 1,
            .escape => if (self.at != null) null else return,
            .enter => return if (self.at) |a| self.pick(a),
            else => return,
        });
        e.stop();
    }

    pub fn toggled(self: *Chart, cx: *EventCx, i: usize) void {
        self.hidden.toggle(i, self.props.opts.series.len);
        cx.notify();
    }

    // Where things are

    fn turned(self: *const Chart) bool {
        return self.props.kind == .bar and self.props.opts.across;
    }

    fn valueAt(s: Series, i: usize) f64 {
        return if (i < s.values.len) s.values[i] else std.math.nan(f64);
    }

    /// From what to what series `k` goes at place `i`: from 0, or from those it sits on.
    fn span(self: *const Chart, k: usize, i: usize) [2]f64 {
        const o = &self.props.opts;
        const v = valueAt(o.series[k], i);
        if (!o.stacked or self.props.kind == .line) return .{ 0, v };
        // An area goes on over what is missing; a bar has nothing there.
        const own = if (std.math.isFinite(v)) v else if (self.props.kind == .area) 0 else return .{ 0, std.math.nan(f64) };
        var under: f64 = 0;
        for (o.series[0..k], 0..) |s, j| if (!self.hidden.has(j)) {
            const u = valueAt(s, i);
            if (std.math.isFinite(u) and (self.props.kind == .area or (u < 0) == (own < 0))) under += u;
        };
        return .{ under, under + own };
    }

    /// How far along the plot place `i` is, 0 to 1: the middle of its room for bars.
    fn placeShare(self: *const Chart, i: usize, n: usize) f32 {
        const at: f32 = @floatFromInt(i);
        const all: f32 = @floatFromInt(n);
        if (self.props.kind == .bar) return (at + 0.5) / all;
        if (n == 1) return 0.5;
        switch (self.props.opts.x) {
            .numbers => |x| {
                const first = x[0];
                const range = x[n - 1] - first;
                if (range > 0) return @floatCast((x[i] - first) / range);
            },
            else => {},
        }
        return at / (all - 1);
    }

    fn ticks(self: *const Chart, room: f32) scale.Ticks {
        const o = &self.props.opts;
        var lo = std.math.inf(f64);
        var hi = -std.math.inf(f64);
        for (0..o.series.len) |k| if (!self.hidden.has(k)) for (0..o.series[k].values.len) |i| {
            const s = self.span(k, i);
            if (!std.math.isFinite(s[1])) continue;
            lo = @min(lo, s[1]);
            hi = @max(hi, s[1]);
        };
        for (o.marks) |m| {
            lo = @min(lo, m.value);
            hi = @max(hi, m.value);
        }
        // What is filled from 0 must show it, or its size would not be its value's.
        if (self.props.kind != .line) {
            lo = @min(lo, 0);
            hi = @max(hi, 0);
        }
        lo = o.min orelse lo;
        hi = o.max orelse hi;
        var t: scale.Ticks = .around(lo, hi, std.math.clamp(room, 1, 10));
        if (o.min) |m| if (m < t.hi) {
            t.lo = m;
        };
        if (o.max) |m| if (m > t.lo) {
            t.hi = m;
        };
        return t;
    }

    // Drawing

    const Pen = struct {
        self: *const Chart,
        o: *const Options,
        c: *Canvas,
        l: *const kit.Look.Charts,
        p: Box,
        t: scale.Ticks,
        n: usize,

        fn y(d: Pen, v: f64) f32 {
            const s = std.math.clamp(d.t.share(v), -10, 11);
            return if (d.self.turned()) d.p.x + s * d.p.w else d.p.y + (1 - s) * d.p.h;
        }

        fn x(d: Pen, i: usize) f32 {
            const s = d.self.placeShare(i, d.n);
            return if (d.self.turned()) d.p.y + s * d.p.h else d.p.x + s * d.p.w;
        }

        /// How near the series come to height `at`, from `from` to `to` across.
        fn clear(d: Pen, from: f32, to: f32, at: f32) f32 {
            var least = std.math.inf(f32);
            const n: f32 = @floatFromInt(d.n - 1);
            const first: usize = @intFromFloat(std.math.clamp(@floor((from - d.p.x) / d.p.w * n), 0, n));
            const last: usize = @intFromFloat(std.math.clamp(@ceil((to - d.p.x) / d.p.w * n), 0, n));
            for (0..d.o.series.len) |k| if (!d.self.hidden.has(k)) {
                var i = first;
                while (i <= last) : (i += @max(1, (last - first) / 64)) {
                    const v = d.self.span(k, i)[1];
                    if (!std.math.isFinite(v)) continue;
                    const top = d.y(v);
                    // A bar or an area is under its value too.
                    const over = if (d.self.props.kind == .line) @abs(top - at) else top - at;
                    least = @min(least, @max(0, over));
                }
            };
            return least;
        }

        fn written(d: Pen, what: union(enum) { tick: f64, value: f64, place: usize }) []const u8 {
            var w: Writer.Allocating = .init(d.c.arena);
            (switch (what) {
                .tick => |v| if (d.o.write) |f| f(&w.writer, v) else scale.writeTick(&w.writer, d.t, v),
                .value => |v| writeValue(d.o, &w.writer, v),
                .place => |i| writePlace(d.o, &w.writer, i),
            }) catch {};
            return w.written();
        }

        fn color(d: Pen, k: usize) ColorRef {
            return legend.colorOf(d.l, k, d.o.series[k].color);
        }
    };

    fn draw(self: *Chart, c: *Canvas, l: *const kit.Look.Charts) void {
        const o = &self.props.opts;
        const n = placesIn(o);
        const small: Canvas.Text = .{ .color = l.muted, .size = 11 };
        const line_h = c.measure("0", small)[1];
        const across = self.turned();
        var d: Pen = .{ .self = self, .o = o, .c = c, .l = l, .n = n, .t = self.ticks(if (across) c.width / 90 else c.height / 44), .p = .{ .w = c.width, .h = c.height } };
        if (o.axes) {
            var side: f32 = 0;
            if (across) {
                for (0..n) |i| side = @max(side, c.measure(d.written(.{ .place = i }), small)[0]);
                side = @min(side, c.width * 0.4);
            } else for (0..d.t.count()) |i| {
                side = @max(side, c.measure(d.written(.{ .tick = d.t.at(i) }), small)[0]);
            }
            const top = line_h / 2;
            d.p = .{ .x = side + 8, .y = top, .w = c.width - side - 8 - 6, .h = c.height - top - line_h - 6 };
        } else if (self.props.kind != .bar) {
            // Room for half a line's width.
            d.p = .{ .x = 2, .y = 2, .w = c.width - 4, .h = c.height - 4 };
        }
        self.plot = d.p;
        if (d.p.w <= 4 or d.p.h <= 4) return;
        if (o.axes) axes(d, small);
        if (n == 0) return;
        if (self.at) |i| if (self.props.kind == .bar) {
            const band = (if (across) d.p.h else d.p.w) / @as(f32, @floatFromInt(n));
            const from = d.x(i) - band / 2;
            c.rect(if (across) .{ .x = d.p.x, .y = from, .w = d.p.w, .h = band } else .{ .x = from, .y = d.p.y, .w = band, .h = d.p.h }, .{ .color = l.grid, .radius = 4 });
        };
        switch (self.props.kind) {
            .bar => bars(d),
            .area => {
                for (o.series, 0..) |_, k| if (!self.hidden.has(k)) wash(d, k);
                for (o.series, 0..) |_, k| if (!self.hidden.has(k)) trace(d, k);
            },
            .line => for (o.series, 0..) |_, k| if (!self.hidden.has(k)) trace(d, k),
        }
        for (o.marks) |m| mark(d, m, small);
        if (self.at) |i| readout(d, i);
    }

    fn axes(d: Pen, small: Canvas.Text) void {
        const c = d.c;
        const p = d.p;
        const across = d.self.turned();
        for (0..d.t.count()) |i| {
            const v = d.t.at(i);
            const at = d.y(v);
            var words = small;
            if (across) {
                c.line(.{ at, p.y }, .{ at, p.y + p.h }, .{ .color = d.l.grid });
                const s = d.written(.{ .tick = v });
                words.x = .center;
                c.text(s, .{ within(c, at, c.measure(s, words)[0]), p.y + p.h + 6 }, words);
            } else {
                c.line(.{ p.x, at }, .{ p.x + p.w, at }, .{ .color = d.l.grid });
                words.x = .end;
                words.y = .center;
                c.text(d.written(.{ .tick = v }), .{ p.x - 8, at }, words);
            }
        }
        if (d.n == 0) return;
        if (across) {
            const every = @max(1, @as(usize, @intFromFloat(@ceil(14 * @as(f32, @floatFromInt(d.n)) / p.h))));
            var words = small;
            words.y = .center;
            words.x = .end;
            var i: usize = 0;
            while (i < d.n) : (i += every) {
                const s = fitted(c, d.written(.{ .place = i }), p.x - 8, words);
                c.text(s, .{ p.x - 8, d.x(i) }, words);
            }
            return;
        }
        // Numbers have round places of their own; names go under as many as there is room for.
        if (d.o.x == .numbers and d.o.write_x == null and d.n > 1) {
            const x = d.o.x.numbers;
            const t: scale.Ticks = .around(x[0], x[d.n - 1], p.w / 90);
            for (0..t.count()) |i| {
                const v = t.at(i);
                if (v < x[0] or v > x[d.n - 1]) continue;
                var w: Writer.Allocating = .init(c.arena);
                scale.write(&w.writer, v, t.decimals()) catch {};
                var words = small;
                words.x = .center;
                c.text(w.written(), .{ p.x + p.w * @as(f32, @floatCast((v - x[0]) / (x[d.n - 1] - x[0]))), p.y + p.h + 6 }, words);
            }
            return;
        }
        var widest: f32 = 0;
        // Of thousands of places a few tell how wide names are.
        const look = @max(1, d.n / 64);
        var i: usize = 0;
        while (i < d.n) : (i += look) widest = @max(widest, c.measure(d.written(.{ .place = i }), small)[0]);
        const room = p.w / @as(f32, @floatFromInt(if (d.self.props.kind == .bar) d.n else @max(1, d.n - 1)));
        const every = @max(1, @as(usize, @intFromFloat(@ceil((widest + 12) / @max(0.001, room)))));
        i = 0;
        while (i < d.n) : (i += every) {
            var words = small;
            const s = d.written(.{ .place = i });
            words.x = .center;
            c.text(s, .{ within(c, d.x(i), c.measure(s, small)[0]), p.y + p.h + 6 }, words);
        }
    }

    /// The middle for text `w` wide at `at`, so that all of it is in the chart.
    fn within(c: *const Canvas, at: f32, w: f32) f32 {
        return std.math.clamp(at, w / 2, @max(w / 2, c.width - w / 2));
    }

    /// `s`, with its end left out if it is wider than `w`.
    fn fitted(c: *Canvas, s: []const u8, w: f32, opts: Canvas.Text) []const u8 {
        if (c.measure(s, opts)[0] <= w) return s;
        var end = s.len;
        while (end > 0) {
            end -= 1;
            while (end > 0 and s[end] & 0xc0 == 0x80) end -= 1;
            const cut = c.fmt("{s}…", .{s[0..end]});
            if (c.measure(cut, opts)[0] <= w) return cut;
        }
        return "";
    }

    /// The line of series `k` in runs without a gap, as points. More places than pixels are
    /// drawn as the least and most of each pixel, which looks the same.
    fn runs(d: Pen, k: usize, edge: u1) []const []const [2]f32 {
        const a = d.c.arena;
        var all: std.ArrayList([]const [2]f32) = .empty;
        var run: std.ArrayList([2]f32) = .empty;
        const per = @max(1, d.n / @max(1, @as(usize, @intFromFloat(d.p.w * d.c.scale))) / 2);
        var i: usize = 0;
        while (i < d.n) {
            const end = @min(i + per, d.n);
            var least: ?[2]f32 = null;
            var most: ?[2]f32 = null;
            var gap = false;
            while (i < end) : (i += 1) {
                const s = d.self.span(k, i);
                if (!std.math.isFinite(s[1])) {
                    gap = true;
                    continue;
                }
                const q = [2]f32{ d.x(i), d.y(s[edge]) };
                if (least == null or q[1] < least.?[1]) least = q;
                if (most == null or q[1] > most.?[1]) most = q;
            }
            if (least) |q| {
                const r = most.?;
                const first, const second = if (q[0] <= r[0]) .{ q, r } else .{ r, q };
                run.append(a, first) catch return all.items;
                if (first[0] != second[0]) run.append(a, second) catch return all.items;
            }
            if (gap or i == d.n) {
                if (run.items.len > 0) all.append(a, run.items) catch return all.items;
                run = .empty;
            }
        }
        return all.items;
    }

    fn trace(d: Pen, k: usize) void {
        for (runs(d, k, 1)) |r| {
            // Alone between gaps, it is a dot.
            if (r.len == 1) {
                d.c.circle(r[0], 3, .{ .color = d.color(k) });
                continue;
            }
            var p = d.c.path();
            for (r) |q| p.lineTo(q[0], q[1]);
            d.c.stroke(&p, .{ .color = d.color(k), .width = 2, .join = .round, .cap = .round });
        }
    }

    fn wash(d: Pen, k: usize) void {
        const under = runs(d, k, 0);
        for (runs(d, k, 1), 0..) |r, i| {
            if (r.len < 2 or i >= under.len) continue;
            var p = d.c.path();
            for (r) |q| p.lineTo(q[0], q[1]);
            var j = under[i].len;
            while (j > 0) {
                j -= 1;
                p.lineTo(under[i][j][0], under[i][j][1]);
            }
            p.close();
            var ink = d.c.color(d.color(k));
            ink.a *= if (d.o.stacked) 0.28 else 0.12;
            d.c.fill(&p, .{ .color = .of(ink) });
        }
    }

    fn bars(d: Pen) void {
        const c = d.c;
        const o = d.o;
        const across = d.self.turned();
        var beside: f32 = 0;
        for (0..o.series.len) |k| if (!d.self.hidden.has(k)) {
            beside += 1;
        };
        if (o.stacked) beside = 1;
        const band = (if (across) d.p.h else d.p.w) / @as(f32, @floatFromInt(d.n));
        const gap: f32 = if (band / @max(1, beside) > 6) 2 else if (band > 3) 0.5 else 0;
        const wide = std.math.clamp((band * 0.72 - gap * (beside - 1)) / @max(1, beside), 0.5, 24);
        const words: Canvas.Text = .{ .size = 11, .color = d.l.text, .x = if (across) .start else .center, .y = if (across) .center else .bottom };
        for (0..d.n) |i| {
            var nth: f32 = 0;
            for (0..o.series.len) |k| {
                if (d.self.hidden.has(k)) continue;
                defer nth += 1;
                const s = d.self.span(k, i);
                if (!std.math.isFinite(s[1]) or s[0] == s[1]) continue;
                const side = d.x(i) - (wide * beside + gap * (beside - 1)) / 2 + if (o.stacked) 0 else nth * (wide + gap);
                const a = d.y(s[0]);
                const b = d.y(s[1]);
                // Its far end is round when nothing sits on it.
                const last = !o.stacked or for (k + 1..o.series.len) |j| {
                    const v = valueAt(o.series[j], i);
                    if (!d.self.hidden.has(j) and std.math.isFinite(v) and v != 0 and (v < 0) == (s[1] < s[0])) break false;
                } else true;
                // What sits on another leaves a gap of the surface under it.
                const off: f32 = if (o.stacked and s[0] != 0 and @abs(b - a) > 3) (if (b > a) 2 else -2) else 0;
                const lo = @min(a + off, b);
                const len = @max(@abs(b - a - off), 0.5);
                const r: f32 = if (last) @min(4, wide / 2, len) else 0;
                const up = b < a;
                const box: scene.Bounds = if (across) .{ .x = lo, .y = side, .w = len, .h = wide } else .{ .x = side, .y = lo, .w = wide, .h = len };
                c.rect(box, .{ .color = d.color(k), .corners = if (across)
                    (if (up) .{ .top_left = r, .bottom_left = r } else .{ .top_right = r, .bottom_right = r })
                else if (up) .{ .top_left = r, .top_right = r } else .{ .bottom_left = r, .bottom_right = r } });
                if (!o.values or o.stacked or up == across) continue;
                const text = d.written(.{ .value = s[1] });
                const size = c.measure(text, words);
                if (if (across) wide < size[1] - 4 or b + 6 + size[0] > c.width else band / beside < size[0] + 2) continue;
                c.text(text, if (across) .{ b + 6, side + wide / 2 } else .{ side + wide / 2, b - 3 }, words);
            }
        }
    }

    fn mark(d: Pen, m: Mark, small: Canvas.Text) void {
        const at = d.y(m.value);
        const p = d.p;
        const pen: Canvas.Stroke = .{ .color = d.l.muted, .width = 1.5, .dash = &.{ 6, 4 } };
        const s = d.c.fmt("{s} {s}", .{ m.name, d.written(.{ .value = m.value }) });
        var words = small;
        if (d.self.turned()) {
            d.c.line(.{ at, p.y }, .{ at, p.y + p.h }, pen);
            words.x = if (at > p.x + p.w / 2) .end else .start;
            d.c.text(s, .{ if (words.x == .end) at - 6 else at + 6, p.y }, words);
        } else {
            d.c.line(.{ p.x, at }, .{ p.x + p.w, at }, pen);
            words.y = if (at < p.y + 18) .top else .bottom;
            const y = if (words.y == .top) at + 3 else at - 3;
            // At the end the series leave more room for it.
            const wide = d.c.measure(s, words)[0];
            const mid = if (words.y == .top) y + 7 else y - 7;
            words.x = if (d.clear(p.x + p.w - wide, p.x + p.w, mid) >= d.clear(p.x, p.x + wide, mid)) .end else .start;
            d.c.text(s, .{ if (words.x == .end) p.x + p.w else p.x + 2, y }, words);
        }
    }

    /// The values at place `i`: a line and dots there, and a box with them by it.
    fn readout(d: Pen, i: usize) void {
        const c = d.c;
        const p = d.p;
        const o = d.o;
        const at = d.x(i);
        const across = d.self.turned();
        if (d.self.props.kind != .bar) {
            c.line(.{ at, p.y }, .{ at, p.y + p.h }, .{ .color = d.l.muted });
            for (0..o.series.len) |k| if (!d.self.hidden.has(k)) {
                const v = d.self.span(k, i)[1];
                if (!std.math.isFinite(v)) continue;
                c.circle(.{ at, d.y(v) }, 6, .{ .color = d.l.surface });
                c.circle(.{ at, d.y(v) }, 4, .{ .color = d.color(k) });
            };
        }
        const plain: Canvas.Text = .{ .size = 12, .color = d.l.muted, .y = .center };
        const strong: Canvas.Text = .{ .size = 12, .color = d.l.text, .weight = 600, .x = .end, .y = .center };
        const title = d.written(.{ .place = i });
        const row: f32 = 18;
        var name_w: f32 = 0;
        var value_w: f32 = 0;
        var rows: f32 = 1;
        for (o.series, 0..) |s, k| if (!d.self.hidden.has(k)) {
            name_w = @max(name_w, c.measure(s.name, plain)[0]);
            value_w = @max(value_w, c.measure(d.written(.{ .value = valueAt(s, i) }), strong)[0]);
            rows += 1;
        };
        const w = @max(c.measure(title, plain)[0], 14 + name_w + 16 + value_w) + 20;
        const h = rows * row + 12;
        const on = if (across) [2]f32{ p.x + p.w / 2, at } else [2]f32{ at, p.y + 8 };
        var x = on[0] + 12;
        if (x + w > c.width) x = on[0] - 12 - w;
        x = std.math.clamp(x, 0, @max(0, c.width - w));
        var y = if (across) on[1] + 12 else on[1];
        if (y + h > c.height) y = if (across) on[1] - 12 - h else c.height - h;
        y = @max(0, y);
        c.rect(.{ .x = x, .y = y, .w = w, .h = h }, .{ .color = d.l.tip, .radius = 6, .border = 1, .border_color = d.l.tip_border });
        c.text(title, .{ x + 10, y + 6 + row / 2 }, plain);
        var ry = y + 6 + row * 1.5;
        for (o.series, 0..) |s, k| if (!d.self.hidden.has(k)) {
            c.rect(.{ .x = x + 10, .y = ry - 1, .w = 8, .h = 2 }, .{ .color = d.color(k), .radius = 1 });
            c.text(s.name, .{ x + 24, ry }, plain);
            c.text(d.written(.{ .value = valueAt(s, i) }), .{ x + w - 10, ry }, strong);
            ry += row;
        };
    }
};

pub fn classes(cx: *RenderCx, own: *const style.Style, given: []const *const style.Style) []const *const style.Style {
    const all = cx.build.arena.alloc(*const style.Style, given.len + 1) catch {
        cx.build.failed = true;
        return &.{};
    };
    all[0] = own;
    @memcpy(all[1..], given);
    return all;
}
