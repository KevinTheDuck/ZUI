//! A table that sorts its rows.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 230 };

// [example]
const Planet = struct { name: []const u8, moons: u16, days: f32 };

pub const Example = struct {
    planets: [6]Planet = .{
        .{ .name = "Mercury", .moons = 0, .days = 88 },
        .{ .name = "Venus", .moons = 0, .days = 224.7 },
        .{ .name = "Earth", .moons = 1, .days = 365.2 },
        .{ .name = "Mars", .moons = 2, .days = 687 },
        .{ .name = "Jupiter", .moons = 95, .days = 4331 },
        .{ .name = "Saturn", .moons = 146, .days = 10747 },
    },
    table: kit.Table = .{},

    pub fn deinit(self: *Example, app: *zui.App) void {
        self.table.deinit(app);
    }

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return kit.table(cx, .{
            .table = &self.table,
            .count = self.planets.len,
            .columns = &.{
                .{ .text = "Planet", .width = .px(140), .grow = 1 },
                .{ .text = "Moons", .width = .px(90), .alignment = .end },
                .{ .text = "Year in days", .width = .px(130), .alignment = .end },
            },
            .on_sort = .on(cx, self, sort, .{}),
            .striped = true,
            .label = "Planets",
            .style = .{ .height = .pct(100) },
        }, self, .{ .cell = cell });
    }

    fn cell(self: *Example, cx: *zui.RenderCx, c: kit.Cell) *zui.Element {
        const p = self.planets[c.row];
        return ui.text(cx, .{}, switch (c.column) {
            0 => p.name,
            1 => ui.fmt(cx, "{d}", .{p.moons}),
            else => ui.fmt(cx, "{d}", .{p.days}),
        });
    }

    fn sort(self: *Example, cx: *zui.EventCx, by: *kit.Sort) void {
        std.mem.sort(Planet, &self.planets, by.*, before);
        cx.notify();
    }

    fn before(by: kit.Sort, a: Planet, b: Planet) bool {
        const x, const y = if (by.descending) .{ b, a } else .{ a, b };
        return switch (by.column) {
            0 => std.mem.lessThan(u8, x.name, y.name),
            1 => x.moons < y.moons,
            else => x.days < y.days,
        };
    }
};
// [/example]
