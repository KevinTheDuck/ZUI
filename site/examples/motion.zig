//! Transitions, keyframes, and elements that enter and leave.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

// [styles]
/// The width is plain state; the style says that a change of it takes a while.
const panel: zui.Style = .{
    .height = .px(120),
    .radius = .px(10),
    .background = .accent,
    .transition = &.{.{ .props = .{ .width = true }, .ms = 320, .ease = .{ .easing = .ease_out } }},
};

const pulse = [_]zui.Keyframe{
    .{ .at = 0, .style = .{ .opacity = 0.35, .transform = .scale(0.9) } },
    .{ .at = 1, .style = .{ .opacity = 1, .transform = .scale(1) } },
};
const dot: zui.Style = .{
    .width = .px(16),
    .height = .px(16),
    .radius = .px(8),
    .background = .success,
    .animation = &.{.{ .keyframes = &pulse, .ms = 700, .direction = .alternate, .iterations = zui.Animation.infinite }},
};

/// Fades in when it first shows, and out while it is on its way.
const note: zui.Style = .{
    .padding = .px(12),
    .radius = .px(8),
    .background = .surface,
    .border = .all(1, .border),
    .transition = &.{.{ .props = .{ .opacity = true, .transform = true }, .ms = 200 }},
    .starting = &gone,
};
const gone: zui.Style = .{ .opacity = 0, .transform = .translate(.zero, .px(8)) };
// [/styles]

pub const Motion = struct {
    wide: bool = true,
    noted: bool = true,

    fn toggle(self: *Motion, cx: *zui.EventCx) void {
        self.wide = !self.wide;
        self.noted = !self.noted;
        cx.notify();
    }

    // [render]
    pub fn render(self: *Motion, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(16), .align_items = .start } }).children(.{
            ui.row(cx, .{ .style = .{ .gap = .px(12), .align_items = .center } }).children(.{
                kit.button(cx, .{ .text = "Toggle", .on_click = .on0(cx, self, toggle) }),
                ui.div(cx, .{ .class = &.{&dot} }),
            }),
            ui.div(cx, .{ .key = .of("panel"), .class = &.{&panel}, .style = .{ .width = if (self.wide) .px(360) else .px(120) } }),
            if (self.noted) ui.div(cx, .{ .key = .of("note"), .class = &.{&note}, .leave = &gone }).child("Here for now") else null,
        });
    }
    // [/render]
};

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Motion, .{}), .{ .title = "Motion", .size = .{ 420, 300 } });
}

test "what leaves shows until its transition ends" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Motion, .{});
    var h: zui.app.Headless = .init(app, view, .{ 420, 300 });
    defer h.deinit();
    try h.settle();
    try h.advance(1000);
    try h.clickOn(.button, "Toggle");
    try std.testing.expect(try shows(&h));
    try h.advance(1000);
    try std.testing.expect(!try shows(&h));
}

fn shows(h: *zui.app.Headless) !bool {
    const out = try h.dumpAlloc(std.testing.allocator);
    defer std.testing.allocator.free(out);
    return std.mem.find(u8, out, "Here for now") != null;
}
