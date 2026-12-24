//! Actions, the keys bound to them, and menus that show both.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

// [actions]
const Zoom = struct { by: i32 };
const ResetZoom = struct {};
// [/actions]

pub const Reader = struct {
    size: i32 = 16,

    // [handlers]
    fn zoom(self: *Reader, cx: *zui.EventCx, a: *const Zoom) void {
        self.size = std.math.clamp(self.size + a.by, 10, 40);
        cx.notify();
    }

    fn reset(self: *Reader, cx: *zui.EventCx, _: *const ResetZoom) void {
        self.size = 16;
        cx.notify();
    }

    pub fn render(self: *Reader, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{
            .key_context = "Reader",
            .actions = &.{ .on0(cx, self, zoom), .on0(cx, self, reset) },
            .style = .{ .height = .pct(100) },
        }).children(.{
            kit.menuBar(cx, .{}),
            ui.text(cx, .{ .style = .{ .padding = .px(24), .font_size = .px(@floatFromInt(self.size)) } }, "Actions name what can be done. Keys, menus and the command palette all send the same ones."),
        });
    }
    // [/handlers]
};

// [bind]
pub fn setUp(app: *zui.App) !void {
    try app.keymap.bind("primary-=", .of(Zoom{ .by = 2 }), "Reader");
    try app.keymap.bind("primary--", .of(Zoom{ .by = -2 }), "Reader");
    try app.keymap.bind("primary-0", .of(ResetZoom{}), "Reader");
    try app.setMenus(&.{
        .{ .text = "View", .items = &.{
            .{ .text = "Larger", .action = .of(Zoom{ .by = 2 }) },
            .{ .text = "Smaller", .action = .of(Zoom{ .by = -2 }) },
            .separator,
            .{ .text = "Actual size", .action = .of(ResetZoom{}) },
        } },
    });
}
// [/bind]

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try setUp(app);
    try app.run(try app.view(Reader, .{}), .{ .title = "Actions", .size = .{ 480, 300 } });
}

test "keys and menus send the same actions" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    try setUp(app);
    const view = try app.view(Reader, .{});
    var h: zui.app.Headless = .init(app, view, .{ 480, 300 });
    defer h.deinit();
    try h.settle();
    const reader = view.get(app).?;
    try h.press("primary-=");
    try std.testing.expectEqual(18, reader.size);
    try h.pickMenu("Smaller");
    try std.testing.expectEqual(16, reader.size);
}
