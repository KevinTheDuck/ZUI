//! Layout, states, transitions and gradients.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;

// [classes]
const grid: zui.Style = .{
    .display = .grid,
    .grid_template_columns = &.{ .{ .fr = 1 }, .{ .fr = 1 }, .{ .fr = 1 } },
    .gap = .px(16),
    .padding = .px(24),
};

// [card]
const card: zui.Style = .{
    .display = .flex,
    .flex_direction = .column,
    .gap = .px(6),
    .padding = .px(16),
    .radius = .px(12),
    .background = .surface,
    .border = .all(.px(1), .border),
    .cursor = .pointer,
    .transition = &.{.{
        .props = .{ .transform = true, .shadow = true, .border = true, .background = true, .color = true },
        .ms = 180,
    }},
    .hover = &.{
        .transform = .translate(.zero, .px(-3)),
        .border = .all(.px(1), .accent),
        .shadow = .{ .list = &.{
            .{ .y = .px(10), .blur = .px(24), .color = .rgba8(0, 0, 0, 0.18) },
        } },
    },
    .active = &.{ .transform = .scale(0.95) },
};
// [/card]

const chosen: zui.Style = .{ .background = .accent, .color = .on_accent };
// [/classes]

const swatch: zui.Style = .{ .height = .px(72), .radius = .px(8) };

const sunset: zui.Style = .{ .background = .linear(.{ .deg = 135, .stops = &.{ .{ .color = .hex("#ff7a59") }, .{ .color = .hex("#6f3df4") } } }) };
const sky: zui.Style = .{ .background = .linear(.{ .deg = 135, .stops = &.{ .{ .color = .hex("#4f7fe0") }, .{ .color = .hex("#8fe3ff") } } }) };
const moss: zui.Style = .{ .background = .linear(.{ .deg = 135, .stops = &.{ .{ .color = .hex("#1f7a4d") }, .{ .color = .hex("#c6e377") } } }) };

const Pack = struct { name: []const u8, look: *const zui.Style };
const packs = [_]Pack{ .{ .name = "Sunset", .look = &sunset }, .{ .name = "Sky", .look = &sky }, .{ .name = "Moss", .look = &moss } };

pub const Packs = struct {
    picked: usize = 1,

    fn pick(self: *Packs, cx: *zui.EventCx, i: usize) void {
        self.picked = i;
        cx.notify();
    }

    // [use]
    pub fn render(self: *Packs, cx: *zui.RenderCx) *zui.Element {
        const cards = ui.div(cx, .{ .class = &.{&grid} });
        for (packs, 0..) |p, i| {
            cards.add(ui.div(cx, .{
                .class = ui.classes(cx, .{ &card, .{ i == self.picked, &chosen } }),
                .on_click = .on(cx, self, pick, .{i}),
            }).children(.{
                ui.div(cx, .{ .class = &.{ &swatch, p.look } }),
                p.name,
            }));
        }
        return cards;
    }
    // [/use]
};

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Packs, .{}), .{ .title = "Styles", .size = .{ 560, 180 } });
}

test "a click picks a card" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Packs, .{});
    var h: zui.app.Headless = .init(app, view, .{ 560, 180 });
    defer h.deinit();
    try h.settle();
    try h.click(60, 60);
    try std.testing.expectEqual(0, view.get(app).?.picked);
}
