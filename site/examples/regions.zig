//! Dates and times as different countries write them, and text in both directions.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

const Region = enum { system, germany, america, egypt };

const greetings = [_][]const u8{ "Hello, world", "مرحبا بالعالم", "שלום עולם", "こんにちは世界" };

pub const Regions = struct {
    region: Region = .system,
    system: zui.Locale = .{},
    day: ?zui.Date = .{ .year = 2026, .month = 12, .day = 24 },
    at: ?zui.Time = .{ .hour = 18, .minute = 30 },

    pub fn mounted(self: *Regions, cx: *zui.EventCx) void {
        self.system = cx.app.locale;
    }

    // [locale]
    fn change(self: *Regions, cx: *zui.EventCx) void {
        const locale = &cx.app.locale;
        locale.* = self.system;
        switch (self.region) {
            .system => {},
            .germany => {
                locale.order = .dmy;
                locale.setCountry("DE");
                locale.hour24 = true;
                locale.months[11] = "Dezember";
            },
            .america => {
                locale.order = .mdy;
                locale.setCountry("US");
                locale.hour24 = false;
            },
            .egypt => {
                locale.order = .dmy;
                locale.setCountry("EG");
                locale.hour24 = false;
            },
        }
    }
    // [/locale]

    pub fn render(self: *Regions, cx: *zui.RenderCx) *zui.Element {
        const lines = ui.col(cx, .{ .style = .{ .gap = .px(4), .padding = .px(12), .radius = .px(8), .background = .surface } });
        for (greetings) |g| lines.add(ui.text(cx, .{}, g));
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(16) } }).children(.{
            kit.select(cx, Region, .{ .label = "Region", .bind = &self.region, .on_change = .on0(cx, self, change) }),
            ui.row(cx, .{ .style = .{ .gap = .px(16) } }).children(.{
                kit.dateField(cx, .{ .label = "Day", .bind = &self.day, .style = .{ .flex_grow = 1 } }),
                kit.timeField(cx, .{ .label = "Time", .bind = &self.at, .style = .{ .flex_grow = 1 } }),
            }),
            // [format]
            ui.fmt(cx, "{f} at {f}", .{ cx.app.locale.date(self.day orelse return lines), cx.app.locale.time(self.at orelse return lines) }),
            // [/format]
            lines,
        });
    }
};

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Regions, .{}), .{ .title = "Regions", .size = .{ 480, 370 } });
}

test "dates follow the region" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    var h: zui.app.Headless = .init(app, try app.view(Regions, .{}), .{ 480, 370 });
    defer h.deinit();
    try h.settle();
    try h.clickOn(.combo_box, "Region");
    try h.press("down down enter");
    const tree = try h.accessText(std.testing.allocator);
    defer std.testing.allocator.free(tree);
    errdefer std.debug.print("{s}\n", .{tree});
    try std.testing.expect(std.mem.find(u8, tree, "12/24/2026 at 6:30 PM") != null);
    try std.testing.expect(std.mem.count(u8, tree, "12/24/2026") > 1);
}
