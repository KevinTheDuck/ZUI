//! A window that draws its own title bar.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const Editor = struct {
    sidebar: bool = true,

    fn toggle(self: *Editor, cx: *zui.EventCx) void {
        self.sidebar = !self.sidebar;
        cx.notify();
    }

    // [bar]
    fn titleBar(self: *Editor, cx: *zui.RenderCx) *zui.Element {
        return kit.titleBar(cx, .{ .style = .{ .background = .surface } }, .{
            kit.button(cx, .{ .icon = &kit.icons.sidebar, .label = "Sidebar", .variant = .ghost, .size = .sm, .on_click = .on0(cx, self, toggle) }),
            ui.text(cx, .{ .style = .{ .font_weight = 500 } }, "Release notes"),
            ui.spacer(cx),
            kit.button(cx, .{ .text = "Share", .variant = .ghost, .size = .sm }),
        });
    }
    // [/bar]

    pub fn render(self: *Editor, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .style = .{ .height = .pct(100) } }).children(.{
            self.titleBar(cx),
            ui.row(cx, .{ .style = .{ .flex_grow = 1 } }).children(.{
                if (self.sidebar) ui.col(cx, .{ .style = .{ .width = .px(130), .padding = .px(12), .gap = .px(8), .background = .surface, .color = .muted } }).children(.{ "Drafts", "Published", "Archive" }) else null,
                ui.div(cx, .{ .style = .{ .padding = .px(20) } }).child("The title bar is part of the view."),
            }),
        });
    }
};

// [main]
pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Editor, .{}), .{ .title = "Release notes", .size = .{ 640, 420 }, .decorated = false });
}
// [/main]

test "the sidebar is hidden from the title bar" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    const editor = try app.view(Editor, .{});
    var h: zui.app.Headless = .init(app, editor, .{ 640, 420 });
    defer h.deinit();
    try h.settle();
    try h.clickOn(.button, "Sidebar");
    try std.testing.expect(!editor.get(app).?.sidebar);
}
