//! The README's banner: ZUI's mark over a shader, both drawn by ZUI.
//!
//!   zig build run-banner
//!   zig build banner && zig-out/bin/banner --out banner.png, then saved as banner.jpg

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;

const size: [2]u32 = .{ 1280, 320 };

const sweep: zui.Shader = .{
    .spv = @embedFile("bin/banner.frag.spv"),
    .msl = @embedFile("bin/banner.frag.msl"),
    .dxil = @embedFile("bin/banner.frag.dxil"),
};

/// Two panels, as layers of an interface, held by the joint between them: a Z.
const mark: zui.Icon = .{ .view = 6, .parts = &.{
    .{ .d = "M2 0h4l-2 2h-4z", .fill = true },
    .{ .d = "M3 2l1 1l-1 1l-1 -1z", .fill = true },
    .{ .d = "M2 4h4l-2 2h-4z", .fill = true },
} };

const Banner = struct {
    animate: bool,

    const fill: zui.Style = .{ .width = .pct(100), .height = .pct(100), .display = .flex, .align_items = .center, .justify_content = .center, .color = .white };

    pub fn render(self: *Banner, cx: *zui.RenderCx) *zui.Element {
        return ui.surface(cx, .{ .class = &.{&fill} }, .{ .shader = &sweep, .params = &.{1.6}, .animate = self.animate })
            .child(ui.icon(cx, .{ .a11y = .{ .role = .image, .label = "ZUI" } }, &mark, 108));
    }
};

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    const out = if (args.len == 3 and std.mem.eql(u8, args[1], "--out")) args[2] else null;
    const view = try app.view(Banner, .{ .animate = out == null });
    const path = out orelse return app.run(view, .{ .title = "ZUI", .size = size });
    var h: zui.app.Headless = .init(app, view, .{ @floatFromInt(size[0]), @floatFromInt(size[1]) });
    defer h.deinit();
    try h.savePicture(init.io, path, .{ .scale = 2 });
}
