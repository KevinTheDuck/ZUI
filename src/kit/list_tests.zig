//! Lists in groups, several rows across, and scrolling sideways, in a window.

const std = @import("std");
const element = @import("element");
const style = @import("style");
const app_mod = @import("app");
const kit = @import("root.zig");
const App = app_mod.App;
const Headless = app_mod.Headless;
const ui = element.ui;
const testing = std.testing;

const Shelf = struct {
    count: usize = 0,
    groups: ?[]const usize = null,
    columns: kit.ListColumns = .{ .exactly = 1 },
    direction: kit.ListDirection = .down,
    gap: f32 = 0,
    size: ?f32 = 20,
    header: f32 = 30,
    box: [2]f32 = .{ 200, 100 },
    list: kit.List = .{},
    picked: ?kit.ListEvent = null,

    pub fn deinit(self: *Shelf, app: *App) void {
        self.list.deinit(app);
    }
    /// Rows without a set size are 15 to 39 tall.
    fn tall(i: usize) f32 {
        return 15 + @as(f32, @floatFromInt(i * 7 % 25));
    }
    fn row(self: *Shelf, cx: *App.RenderCx, r: kit.Row) *element.Element {
        const n = if (r.header) self.header else if (self.size != null) 10 else tall(r.index);
        return ui.div(cx, .{ .key = if (r.header) .of(.{ "head", r.group }) else .of(.{ "row", r.index }), .style = if (self.direction == .down) .{ .height = .px(n) } else .{ .width = .px(n), .flex_grow = 1 } });
    }
    fn chose(self: *Shelf, e: *kit.ListEvent) void {
        self.picked = e.*;
    }
    pub fn render(self: *Shelf, cx: *App.RenderCx) *element.Element {
        const down = self.direction == .down;
        const along: ?style.Len = if (self.size) |n| .px(n) else null;
        return ui.div(cx, .{}).child(kit.list(cx, .{
            .count = self.count,
            .groups = self.groups,
            .columns = self.columns,
            .direction = self.direction,
            .gap = .px(self.gap),
            .row_height = if (down) along else null,
            .row_width = if (down) null else along,
            .list = &self.list,
            .on_select = .on0(cx, self, chose),
            .style = .{ .width = .px(self.box[0]), .height = .px(self.box[1]) },
        }, self, row));
    }
};

const Bench = struct {
    app: *App,
    view: App.View(Shelf),
    h: Headless,

    fn init(what: Shelf) !Bench {
        const app = try App.create(testing.allocator, .{});
        errdefer app.destroy();
        const view = try app.view(Shelf, what);
        var b: Bench = .{ .app = app, .view = view, .h = .init(app, view, .{ 600, 400 }) };
        errdefer b.h.deinit();
        try b.h.settle();
        return b;
    }
    fn deinit(b: *Bench) void {
        b.h.deinit();
        b.app.destroy();
    }
    fn shelf(b: *Bench) *Shelf {
        return b.view.get(b.app).?;
    }
    fn update(b: *Bench) !void {
        b.view.notify(b.app);
        try b.h.settle();
    }
    fn box(b: *Bench, key: anytype) ?@TypeOf(b.h.window.frame.hits.items[0].bounds) {
        for (b.h.window.frame.hits.items) |x| if (x.el.key == element.Element.Key.of(key)) return x.el.bounds;
        return null;
    }
    fn offset(b: *Bench) f32 {
        const s = &b.shelf().list.scroll;
        return s.offset[@intFromBool(b.shelf().direction == .down)];
    }
};

test "a group's header stays at the top while its rows scroll by, and the next one pushes it out" {
    const groups: [1000]usize = @splat(100);
    var b: Bench = try .init(.{ .groups = &groups });
    defer b.deinit();
    const s = b.shelf();
    try testing.expectEqual(@as(f32, 0), b.box(.{ "head", @as(usize, 0) }).?.y);
    try testing.expectEqual(@as(f32, 30), b.box(.{ "row", @as(usize, 0) }).?.y);
    // Headers are taken to be as tall as the one seen.
    try b.update();
    try testing.expectEqual(@as(f32, 1000 * 2030 - 100), s.list.scroll.max[1]);

    // Row 50 of group 500, under its header, which is far above it.
    s.list.scrollTo(50_050, .start);
    try b.update();
    try testing.expectEqual(@as(f32, 30), b.box(.{ "row", @as(usize, 50_050) }).?.y);
    try testing.expectEqual(@as(f32, 0), b.box(.{ "head", @as(usize, 500) }).?.y);
    try testing.expect(b.h.window.frame.hits.items.len < 80);

    // The last row of a group: the next group's header is below it.
    s.list.scrollTo(50_099, .start);
    try b.update();
    s.list.scroll.shift(1, 40);
    try b.update();
    try testing.expectEqual(@as(f32, -20), b.box(.{ "head", @as(usize, 500) }).?.y);
    try testing.expectEqual(@as(f32, 10), b.box(.{ "head", @as(usize, 501) }).?.y);

    // Clicks and keys pick rows, not headers, and one going up shows from under the header.
    try b.h.click(50, 50);
    try testing.expectEqual(kit.ListEvent{ .index = 50_100, .group = 501, .nth = 0 }, s.picked.?);
    try b.h.press("up");
    try testing.expectEqual(kit.ListEvent{ .index = 50_099, .group = 500, .nth = 99 }, s.picked.?);
    try testing.expect(b.box(.{ "row", @as(usize, 50_099) }).?.y >= 30);
}

test "rows stay in place as groups open, close and grow above them" {
    var groups = [_]usize{ 40, 40, 40 };
    var b: Bench = try .init(.{ .groups = &groups, .size = null });
    defer b.deinit();
    const s = b.shelf();
    s.list.scrollTo(90, .start);
    try b.update();
    const y = b.box(.{ "row", @as(usize, 90) }).?.y;
    try testing.expectApproxEqAbs(30, y, 0.5);
    s.list.active = 95;

    // Heights come around every 25 rows, so each row keeps its own.
    groups[0] = 65;
    try s.list.splice(40, 0, 25);
    try b.update();
    try testing.expectApproxEqAbs(y, b.box(.{ "row", @as(usize, 115) }).?.y, 0.5);
    try testing.expectEqual(@as(?usize, 120), s.list.active);
    groups[0] = 15;
    try s.list.splice(0, 50, 0);
    try b.update();
    try testing.expectApproxEqAbs(y, b.box(.{ "row", @as(usize, 65) }).?.y, 0.5);
    try testing.expectEqual(@as(?usize, 70), s.list.active);
}

test "a grid fits as many columns as there is room for, and keeps its place as that changes" {
    var b: Bench = try .init(.{ .count = 10_000, .columns = .{ .at_least = .px(60) }, .gap = 10 });
    defer b.deinit();
    const s = b.shelf();
    // Three of 60 and two gaps in 200: each 60 wide.
    try testing.expectEqual(@as(u32, 3), s.list.lines.across);
    const at = b.box(.{ "row", @as(usize, 4) }).?;
    try testing.expectEqual([4]f32{ 70, 30, 60, 10 }, [4]f32{ at.x, at.y, at.w, at.h });
    try testing.expectEqual(@as(f32, 3334 * 30 - 10 - 100), s.list.scroll.max[1]);

    s.list.scrollTo(6000, .start);
    try b.update();
    try testing.expectEqual(@as(f32, 0), b.box(.{ "row", @as(usize, 6000) }).?.y);
    s.box[0] = 340;
    try b.update();
    try testing.expectEqual(@as(u32, 5), s.list.lines.across);
    try testing.expectEqual(@as(f32, 0), b.box(.{ "row", @as(usize, 6000) }).?.y);

    // Arrows go across and by lines; the end is short of a full line, and as wide.
    try b.h.click(10, 5);
    try b.h.press("right down down left up");
    try testing.expectEqual(@as(?usize, 6005), s.list.active);
    try b.h.press("end");
    try testing.expectEqual(@as(?usize, 9999), s.list.active);
    s.count = 9998;
    try b.update();
    try b.h.press("end up down");
    try testing.expectEqual(@as(?usize, 9997), s.list.active);
    const last = b.box(.{ "row", @as(usize, 9997) }).?;
    try testing.expectEqual([2]f32{ 140, 60 }, [2]f32{ last.x, last.w });
    try testing.expectEqual(@as(f32, 80), last.y);
}

test "a list across scrolls sideways, by left and right" {
    var b: Bench = try .init(.{ .count = 5000, .direction = .across, .size = 50, .gap = 2 });
    defer b.deinit();
    const s = b.shelf();
    try testing.expectEqual(@as(f32, 5000 * 52 - 2 - 200), s.list.scroll.max[0]);
    try testing.expectEqual(@as(f32, 0), s.list.scroll.max[1]);
    try testing.expectEqual(@as(f32, 52), b.box(.{ "row", @as(usize, 1) }).?.x);
    try b.h.click(60, 20);
    try b.h.press("right right right down");
    try testing.expectEqual(@as(?usize, 4), s.list.active);
    try testing.expectEqual(@as(f32, 5 * 52 - 2 - 200), b.offset());
    try b.h.press("end");
    try testing.expectEqual(s.list.scroll.max[0], b.offset());
    try testing.expectEqual(@as(f32, 150), b.box(.{ "row", @as(usize, 4999) }).?.x);
}

test "wherever a list is scrolled and however it changes, its rows are where all of them laid out would be" {
    var prng: std.Random.DefaultPrng = .init(20261224);
    const r = prng.random();
    for (0..60) |_| {
        var lens: [6]usize = undefined;
        for (&lens) |*n| n.* = r.uintLessThan(usize, 40);
        const across: u32 = r.intRangeAtMost(u32, 1, 4);
        const gap: f32 = @floatFromInt(r.uintLessThan(u8, 3) * 4);
        var b: Bench = try .init(.{
            .groups = lens[0..r.intRangeAtMost(usize, 1, 6)],
            .columns = .{ .exactly = across },
            .direction = if (r.boolean()) .down else .across,
            .gap = gap,
            .size = if (r.boolean()) 20 else null,
            .box = .{ 150, 150 },
        });
        defer b.deinit();
        const s = b.shelf();
        for (0..6) |_| {
            var total: usize = 0;
            for (s.groups.?) |n| total += n;
            if (total == 0) continue;
            switch (r.uintLessThan(u8, 3)) {
                0 => {
                    const g = r.uintLessThan(usize, s.groups.?.len);
                    lens[g] = r.uintLessThan(usize, 40);
                },
                1 => s.list.scrollTo(r.uintLessThan(usize, total), @fromBackingInt(r.uintLessThan(u2, 3))),
                else => s.list.scroll.offset = @splat(r.float(f32) * 2000),
            }
            // Until heights have come in, sizes elsewhere are guesses: look at what is in view.
            try b.update();
            try b.update();
            const down = s.direction == .down;
            const lines = &s.list.lines;
            var prev: ?struct { line: u32, end: f32 } = null;
            for (s.list.rows.?.first..s.list.rows.?.end) |i| {
                const l = lines.lineAt(@intCast(i));
                if (l.header) {
                    prev = null;
                    continue;
                }
                var end = -std.math.inf(f32);
                const top = b.box(.{ "row", @as(usize, l.first) }).?;
                const y = if (down) top.y else top.x;
                for (l.first..l.first + l.len) |k| {
                    const at = b.box(.{ "row", k }).?;
                    try testing.expectEqual(y, if (down) at.y else at.x);
                    end = @max(end, y + (s.size orelse Shelf.tall(k)));
                }
                if (prev) |p| try testing.expectApproxEqAbs(p.end + gap, y, 0.51);
                prev = .{ .line = @intCast(i), .end = end };
            }
            // Nothing in view is missing.
            const v = &s.list.rows.?;
            try testing.expect(v.covers(b.offset() - v.lead, 150));
        }
    }
}
