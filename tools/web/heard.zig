//! Shows the last thing it heard: an app for `steps.zig`.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;

pub const Heard = struct {
    last: [64]u8 = undefined,
    len: usize = 0,

    fn say(self: *Heard, cx: *zui.EventCx, comptime fmt: []const u8, args: anytype) void {
        self.len = (std.fmt.bufPrint(&self.last, fmt, args) catch return).len;
        cx.notify();
    }

    fn key(self: *Heard, cx: *zui.EventCx, e: *zui.KeyEvent) void {
        self.say(cx, "key {d} {b}", .{ @backingInt(e.code), @as(u8, @bitCast(e.mods)) });
    }

    fn pressed(self: *Heard, cx: *zui.EventCx, e: *zui.MouseEvent) void {
        if (e.button == .middle) cx.holdPointer();
        self.say(cx, "press {t} {d} at {d}, {d}", .{ e.button, e.clicks, e.x, e.y });
    }

    fn moved(self: *Heard, cx: *zui.EventCx, e: *zui.MouseEvent) void {
        if (e.held == .middle) self.say(cx, "held by {d}, {d} to {d}, {d}", .{ e.delta[0], e.delta[1], e.x, e.y });
    }

    fn turned(self: *Heard, cx: *zui.EventCx, e: *zui.WheelEvent) void {
        e.preventScroll();
        self.say(cx, "wheel {d}, {d}", .{ e.dx, e.dy });
    }

    fn pinched(self: *Heard, cx: *zui.EventCx, e: *zui.PinchEvent) void {
        if (e.phase == .move) self.say(cx, "pinch {d:.2}", .{e.scale});
    }

    fn follow(_: *Heard, cx: *zui.EventCx) void {
        _ = cx.openUrl("https://example.com/?a=b");
    }

    pub fn render(self: *Heard, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{
            .focus = .of("all"),
            .on_key_down = .on(cx, self, key, .{}),
            .on_mouse_down = .on(cx, self, pressed, .{}),
            .on_mouse_move = .on(cx, self, moved, .{}),
            .on_wheel = .on(cx, self, turned, .{}),
            .on_pinch = .on(cx, self, pinched, .{}),
            .style = .{ .height = .pct(100), .padding = .px(16), .gap = .px(16), .align_items = .start },
        }).children(.{
            ui.text(cx, .{ .style = .{ .font_size = .px(24), .user_select = false } }, self.last[0..self.len]),
            zui.kit.button(cx, .{ .text = "Follow", .on_click = .on0(cx, self, follow) }),
        });
    }
};

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Heard, .{}), .{ .title = "Heard", .size = .{ 480, 200 } });
}
