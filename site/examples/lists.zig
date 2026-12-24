//! A hundred thousand rows in a table that sorts, of which only those in view are built.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

const City = struct { id: u32, people: u32 };

pub const Cities = struct {
    // [state]
    rows: std.ArrayList(City) = .empty,
    table: kit.Table = .{},
    picked: kit.Selection = .{},
    // [/state]

    pub fn mounted(self: *Cities, cx: *zui.EventCx) !void {
        var random: std.Random.DefaultPrng = .init(1);
        try self.rows.ensureTotalCapacity(cx.app.gpa, 100_000);
        for (0..100_000) |i| self.rows.appendAssumeCapacity(.{ .id = @intCast(i), .people = random.random().uintLessThan(u32, 9_000_000) });
    }

    pub fn deinit(self: *Cities, app: *zui.App) void {
        self.rows.deinit(app.gpa);
        self.table.deinit(app);
        self.picked.deinit(app);
    }

    // [render]
    pub fn render(self: *Cities, cx: *zui.RenderCx) *zui.Element {
        return kit.table(cx, .{
            .table = &self.table,
            .count = self.rows.items.len,
            .columns = &.{
                .{ .text = "City", .width = 200, .grow = 1 },
                .{ .text = "People", .width = 120, .@"align" = .end },
            },
            .selection = &self.picked,
            .on_sort = .on(cx, self, sort, .{}),
            .label = "Cities",
            .style = .{ .height = .pct(100) },
        }, self, .{ .cell = cell });
    }

    fn cell(self: *Cities, cx: *zui.RenderCx, c: kit.Cell) *zui.Element {
        const city = self.rows.items[c.row];
        return switch (c.column) {
            0 => ui.textf(cx, .{}, "City {d}", .{city.id}),
            else => ui.textf(cx, .{ .style = .{ .color = .muted } }, "{d}", .{city.people}),
        };
    }

    fn sort(self: *Cities, cx: *zui.EventCx, by: *kit.Sort) void {
        std.mem.sort(City, self.rows.items, by.*, before);
        cx.notify();
    }
    // [/render]

    fn before(by: kit.Sort, a: City, b: City) bool {
        const x, const y = if (by.column == 0) .{ a.id, b.id } else .{ a.people, b.people };
        return if (by.descending) y < x else x < y;
    }
};

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Cities, .{}), .{ .title = "Cities", .size = .{ 480, 400 } });
}

test "a click on a title sorts" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Cities, .{});
    var h: zui.app.Headless = .init(app, view, .{ 480, 400 });
    defer h.deinit();
    try h.settle();
    try h.clickOn(.column_header, "People");
    const rows = view.get(app).?.rows.items;
    try std.testing.expect(rows[0].people <= rows[1].people);
}
