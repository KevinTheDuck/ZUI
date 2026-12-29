//! Some of the controls in `zui.kit`.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;
const icons = kit.icons;

pub const Controls = struct {
    wrap: bool = true,
    sound: bool = false,
    range: Range = .week,
    plan: Plan = .team,
    day: ?zui.Date = .{ .year = 2026, .month = 6, .day = 18 },
    volume: f32 = 40,
    asking: bool = false,

    const Range = enum { day, week, month };
    const Plan = enum { solo, team, company };

    const page: zui.Style = .{ .padding = .px(24), .gap = .px(20) };
    const line: zui.Style = .{ .gap = .px(12), .flex_wrap = .wrap, .align_items = .center };
    const fields: zui.Style = .{ .gap = .px(16), .flex_wrap = .wrap };
    const centered: zui.Style = .{ .align_items = .center };
    const field: zui.Style = .{ .flex_grow = 1, .flex_basis = .px(180) };

    // [render]
    pub fn render(self: *Controls, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .class = &.{&page} }).children(.{
            ui.row(cx, .{ .class = &.{&line} }).children(.{
                kit.button(cx, .{ .text = "Delete…", .variant = .primary, .on_click = .on0(cx, self, ask) }),
                kit.menuButton(cx, .{ .button = .{ .text = "Share" }, .items = &.{
                    .{ .text = "Link", .on_click = .on0(cx, self, copied) },
                    .{ .text = "File", .submenu = &.{ .{ .text = "PDF" }, .{ .text = "PNG" } } },
                } }),
                kit.tooltip(cx, .{ .text = "Rename", .shortcut = "F2" }, kit.button(cx, .{ .icon = &icons.pencil, .label = "Rename" })),
                kit.badge(cx, .{ .text = "Draft" }),
            }),
            ui.row(cx, .{ .class = &.{&line} }).children(.{
                kit.segmented(cx, Range, .{ .bind = &self.range, .label = "Range" }),
                kit.checkbox(cx, .{ .text = "Wrap lines", .bind = &self.wrap }),
                kit.toggleSwitch(cx, .{ .text = "Sound", .bind = &self.sound }),
            }),
            ui.row(cx, .{ .class = &.{&fields} }).children(.{
                ui.div(cx, .{ .class = &.{&field} }).child(kit.select(cx, Plan, .{ .label = "Plan", .bind = &self.plan })),
                ui.div(cx, .{ .class = &.{&field} }).child(kit.dateField(cx, .{ .label = "Start", .bind = &self.day })),
            }),
            ui.row(cx, .{ .class = &.{ &fields, &centered } }).children(.{
                ui.div(cx, .{ .class = &.{&field} }).child(kit.slider(cx, .{ .label = "Volume", .bind = &self.volume, .style = .{ .width = .pct(100) } })),
                ui.div(cx, .{ .class = &.{&field} }).child(kit.progress(cx, .{ .label = "Volume", .value = self.volume / 100 })),
            }),
            kit.banner(cx, .{ .text = "The buttons, the menu and the fields all work with the keyboard." }),
            if (self.asking) kit.modal(cx, .{ .title = "Delete 3 items?", .on_close = .on0(cx, self, close) }, .{
                "They move to the trash.",
                kit.actions(cx, .{
                    kit.button(cx, .{ .text = "Cancel", .on_click = .on0(cx, self, close) }),
                    kit.button(cx, .{ .text = "Delete", .variant = .danger, .on_click = .on0(cx, self, delete) }),
                }),
            }) else null,
            kit.toaster(cx, .{}),
        });
    }
    // [/render]

    fn ask(self: *Controls, cx: *zui.EventCx) void {
        self.asking = true;
        cx.notify();
    }

    fn close(self: *Controls, cx: *zui.EventCx) void {
        self.asking = false;
        cx.notify();
    }

    fn delete(self: *Controls, cx: *zui.EventCx) void {
        self.close(cx);
        kit.toast(cx, .{ .text = "Moved to the trash", .kind = .success });
    }

    fn copied(_: *Controls, cx: *zui.EventCx) !void {
        try cx.setClipboardText("https://example.com/drafts/3");
        kit.toast(cx, .{ .text = "Link copied" });
    }
};

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Controls, .{}), .{ .title = "Controls", .size = .{ 560, 360 } });
}

test "deleting asks first" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Controls, .{});
    var h: zui.app.Headless = .init(app, view, .{ 560, 400 });
    defer h.deinit();
    try h.settle();
    try h.clickOn(.button, "Delete…");
    try std.testing.expect(view.get(app).?.asking);
    try h.clickOn(.button, "Delete");
    try std.testing.expect(!view.get(app).?.asking);
}
