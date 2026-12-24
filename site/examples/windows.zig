//! More windows, the system's menus, an icon in the tray and a notification.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

const Show = struct {};
const Quit = struct {};

// [window]
const Note = struct {
    text: zui.TextField = .{},

    pub fn deinit(self: *Note, app: *zui.App) void {
        self.text.deinit(app.gpa);
    }

    pub fn render(self: *Note, cx: *zui.RenderCx) *zui.Element {
        return ui.textArea(cx, .{ .placeholder = "Write something", .style = .{ .height = .pct(100), .padding = .px(16) } }, &self.text);
    }
};

pub const Notes = struct {
    opened: u32 = 0,

    fn open(self: *Notes, cx: *zui.EventCx) !void {
        _ = try cx.openWindow(Note, .{}, .{ .title = "Note", .size = .{ 360, 280 } });
        self.opened += 1;
        cx.notify();
    }
    // [/window]

    // [tray]
    fn remind(_: *Notes, cx: *zui.EventCx) !void {
        try cx.showNotification(.{ .title = "Notes", .body = "You have notes to read.", .action = .of(Show{}) });
    }

    fn show(_: *Notes, cx: *zui.EventCx, _: *const Show) void {
        cx.raiseWindow();
    }

    fn quit(_: *Notes, cx: *zui.EventCx, _: *const Quit) void {
        cx.quit();
    }
    // [/tray]

    pub fn render(self: *Notes, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{
            .actions = &.{ .on0(cx, self, show), .on0(cx, self, quit) },
            .style = .{ .padding = .px(24), .gap = .px(12), .align_items = .start },
        }).children(.{
            kit.button(cx, .{ .text = "New note", .variant = .primary, .on_click = .on0(cx, self, open) }),
            kit.button(cx, .{ .text = "Remind me", .on_click = .on0(cx, self, remind) }),
            ui.textf(cx, .{ .style = .{ .color = .muted } }, "{d} opened", .{self.opened}),
        });
    }
};

// [main]
pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io, .id = "com.example.notes" });
    defer app.destroy();
    try app.setTray(.{ .icon = @embedFile("icon.png"), .tooltip = "Notes", .menu = &.{
        .{ .text = "Show", .action = .of(Show{}) },
        .separator,
        .{ .text = "Quit", .action = .of(Quit{}) },
    } });
    try app.run(try app.view(Notes, .{}), .{
        .title = "Notes",
        .size = .{ 360, 220 },
        .remember = "main", // opens where, and as large as, it was closed
        .hide_on_close = true, // stays in the tray
    });
}
// [/main]

test "a notification's click shows the window" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    var h: zui.app.Headless = .init(app, try app.view(Notes, .{}), .{ 360, 220 });
    defer h.deinit();
    try h.settle();
    try h.clickOn(.button, "Remind me");
    try h.clickNotification("Notes");
}
