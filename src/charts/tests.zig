//! Charts in a window: what the pointer and the keys show, and what a legend hides.

const std = @import("std");
const app_mod = @import("app");
const element = @import("element");
const charts = @import("root.zig");

const App = app_mod.App;
const Headless = app_mod.Headless;
const ui = element.ui;
const testing = std.testing;
const nan = std.math.nan(f64);

const Page = struct {
    kind: enum { line, area, bar, across, pie, table } = .line,
    a: []const f64 = &.{ 1, 5, nan, 4 },
    b: []const f64 = &.{ -2, 3, 6, 1 },
    names: []const []const u8 = &.{ "Mon", "Tue", "Wed", "Thu" },
    stacked: bool = false,
    picked: ?usize = null,

    fn pick(self: *Page, e: *charts.Pick) void {
        self.picked = e.index;
    }
    pub fn render(self: *Page, cx: *App.RenderCx) *element.Element {
        var o: charts.Options = .{
            .label = "Visits",
            .x = .{ .names = self.names },
            .series = &.{ .{ .name = "Here", .values = self.a }, .{ .name = "There", .values = self.b } },
            .stacked = self.stacked,
            .values = true,
            .marks = &.{.{ .name = "Limit", .value = 5.5 }},
            .on_pick = .on(cx, self, pick, .{}),
            .style = .{ .width = .px(400), .height = .px(300) },
        };
        return ui.div(cx, .{}).child(switch (self.kind) {
            .line => charts.line(cx, o),
            .area => charts.area(cx, o),
            .bar => charts.bar(cx, o),
            .across => blk: {
                o.across = true;
                break :blk charts.bar(cx, o);
            },
            .pie => charts.pie(cx, .{ .label = "Visits", .slices = &.{ .{ .name = "One", .value = 30 }, .{ .name = "None", .value = 0 }, .{ .name = "Two", .value = 10 } }, .on_pick = .on(cx, self, pick, .{}), .style = .{ .width = .px(400), .height = .px(200) } }),
            .table => charts.table(cx, .{ .chart = o, .first = "Day" }),
        });
    }
};

const Bench = struct {
    app: *App,
    view: App.View(Page),
    h: Headless,

    fn init(p: Page) !Bench {
        const app: *App = try .create(testing.allocator, .{});
        const v = try app.view(Page, p);
        var b: Bench = .{ .app = app, .view = v, .h = .init(app, v, .{ 420, 320 }) };
        try b.h.settle();
        return b;
    }
    fn deinit(b: *Bench) void {
        b.h.deinit();
        b.app.destroy();
    }
    fn page(b: *Bench) *Page {
        return b.view.get(b.app).?;
    }
    fn said(b: *Bench) []const u8 {
        for (b.h.window.frame.hits.items) |x| if (x.el.a11y) |a| if (a.role == .image) return a.description orelse "";
        return "?";
    }
    fn click(b: *Bench, name: []const u8) !void {
        for (b.h.window.frame.hits.items) |x| if (x.el.a11y) |a| if (a.role == .checkbox and std.mem.eql(u8, a.label.?, name))
            return b.h.click(x.bounds.x + 4, x.bounds.y + 4);
        return error.NotThere;
    }
};

test "the values nearest the pointer show, and arrow keys go through them" {
    for ([_]@FieldType(Page, "kind"){ .line, .area, .bar, .across }) |kind| {
        var b: Bench = try .init(.{ .kind = kind });
        defer b.deinit();
        try testing.expectEqualStrings("", b.said());
        if (kind == .across) try b.h.move(200, 50) else try b.h.move(60, 150);
        try testing.expectEqualStrings("Mon, Here 1, There −2", b.said());
        if (kind == .across) try b.h.move(200, 260) else try b.h.move(380, 150);
        try testing.expectEqualStrings("Thu, Here 4, There 1", b.said());
        try b.h.click(380, 260);
        try testing.expectEqual(@as(?usize, 3), b.page().picked);
        try b.h.move(410, 310);
        try testing.expectEqualStrings("", b.said());
        try b.h.press("right right right");
        try testing.expectEqualStrings("Wed, Here –, There 6", b.said());
        try b.h.press("enter escape");
        try testing.expectEqual(@as(?usize, 2), b.page().picked);
        try testing.expectEqualStrings("", b.said());
    }
}

test "a legend hides a series, but not the last" {
    var b: Bench = try .init(.{ .kind = .bar, .stacked = true });
    defer b.deinit();
    try b.click("Here");
    try b.h.move(60, 150);
    try testing.expectEqualStrings("Mon, There −2", b.said());
    try b.click("There");
    try b.h.move(60, 150);
    try testing.expectEqualStrings("Mon, There −2", b.said());
}

test "a pie says the slice at the pointer, and passes over the empty ones" {
    var b: Bench = try .init(.{ .kind = .pie });
    defer b.deinit();
    try b.h.move(185, 100);
    try testing.expectEqualStrings("One 30, 75%", b.said());
    try b.h.click(40, 40);
    try testing.expectEqual(@as(?usize, 2), b.page().picked);
    try b.h.press("right");
    try testing.expectEqualStrings("One 30, 75%", b.said());
    try b.h.press("right");
    try testing.expectEqualStrings("Two 10, 25%", b.said());
}

test "a chart takes what comes: nothing, one value, gaps, and a million" {
    const many = try testing.allocator.alloc(f64, 200_000);
    defer testing.allocator.free(many);
    for (many, 0..) |*v, i| v.* = @sin(@as(f64, @floatFromInt(i)) / 900) * 1e6;
    for ([_][]const f64{ &.{}, &.{7}, &.{ nan, nan }, &.{ 0, 0, 0 }, &.{ std.math.inf(f64), 1 }, many }) |values|
        for ([_]@FieldType(Page, "kind"){ .line, .area, .bar, .across, .table }) |kind| for ([_]bool{ false, true }) |stacked| {
            if (values.len > 1000 and (kind == .bar or kind == .across)) continue;
            var b: Bench = try .init(.{ .kind = kind, .a = values, .b = &.{}, .names = &.{}, .stacked = stacked });
            defer b.deinit();
            try b.h.move(200, 150);
            try b.h.press("tab tab tab end");
        };
}

test "a chart's numbers are a table too" {
    var b: Bench = try .init(.{ .kind = .table });
    defer b.deinit();
    const out = try b.h.dumpAlloc(testing.allocator);
    defer testing.allocator.free(out);
    for ([_][]const u8{ "\"Day\"", "\"There\"", "\"Wed\"", "\"–\"", "\"−2\"" }) |s| try testing.expect(std.mem.find(u8, out, s) != null);
}
