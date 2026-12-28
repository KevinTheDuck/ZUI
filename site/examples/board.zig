//! Drag and drop between lists and from other apps.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;

// [types]
const Card = struct { id: u8 };
// [/types]

const names = [_][]const u8{ "Draw the icon", "Write the guide", "Fix the scroll bar", "Answer mail" };
const titles = [_][]const u8{ "To do", "Done" };

const column: zui.Style = .{
    .display = .flex,
    .flex_direction = .column,
    .gap = .px(8),
    .padding = .px(12),
    .flex_grow = 1,
    .flex_basis = .px(0),
    .radius = .px(10),
    .border = .all(.px(1), .border),
    .drag_over = &.{ .border = .all(.px(1), .accent) },
};
const card: zui.Style = .{ .padding = .px(10), .radius = .px(6), .background = .surface, .border = .all(.px(1), .border), .cursor = .grab, .dragging = &.{ .opacity = 0.4 } };

pub const Board = struct {
    /// The column of each card.
    in: [names.len]u8 = .{ 0, 0, 0, 1 },
    files: usize = 0,

    // [handlers]
    fn place(self: *Board, cx: *zui.EventCx, drop: *const zui.Drop(Card), to: u8) void {
        self.in[drop.item.id] = to;
        cx.notify();
    }

    fn addFiles(self: *Board, cx: *zui.EventCx, drop: *const zui.Drop(zui.Files), _: u8) void {
        self.files += drop.item.paths.len;
        cx.notify();
    }

    pub fn render(self: *Board, cx: *zui.RenderCx) *zui.Element {
        const board = ui.row(cx, .{ .style = .{ .gap = .px(16), .padding = .px(24), .min_height = .pct(100) } });
        for (titles, 0..) |title, c| {
            const col: u8 = @intCast(c);
            const list = ui.div(cx, .{
                .class = &.{&column},
                .drops = &.{ .on(cx, self, place, .{col}), .on(cx, self, addFiles, .{col}) },
            }).child(ui.text(cx, .{ .style = .{ .color = .muted, .font_size = .px(13) } }, title));
            for (names, self.in, 0..) |name, in, i| if (in == col) {
                list.add(ui.div(cx, .{ .key = .of(i), .class = &.{&card}, .drag = .of(cx, Card{ .id = @intCast(i) }) }).child(name));
            };
            board.add(list);
        }
        return board;
    }
    // [/handlers]
};

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Board, .{}), .{ .title = "Board", .size = .{ 520, 260 } });
}

test "a card drops in the other column" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Board, .{});
    var h: zui.app.Headless = .init(app, view, .{ 520, 260 });
    defer h.deinit();
    try h.settle();
    try h.hold(80, 80);
    try h.move(400, 120);
    try h.release(400, 120);
    try std.testing.expectEqual(1, view.get(app).?.in[0]);
}
