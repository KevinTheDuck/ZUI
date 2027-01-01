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

/// The character 最, read zui, in leaning panels.
const mark: zui.Icon = .{ .view = 32, .parts = &.{.{ .d = "M13.25 5.74L27.92 5.74L26.12 12.43L8.79 12.43L10.03 7.79zM32 13.05L28.78 15.11L13.97 15.11L10.98 26.26L8.93 26.26L9.36 24.66L0 24.66L3.22 22.6L5.23 15.11L2.56 15.11L5.78 13.05zM12.08 7.79L11.86 8.64L25.09 8.64L25.31 7.79zM11.46 10.11L11.23 10.96L24.46 10.96L24.69 10.11zM7.28 15.11L6.87 16.62L11.52 16.62L11.92 15.11zM6.48 18.1L6.07 19.61L10.71 19.61L11.12 18.1zM5.68 21.09L5.27 22.6L9.91 22.6L10.32 21.09zM13.9 18.19L17.05 16.18L31.16 16.18L23.64 20.87L22.33 19.6L24.72 18.19L19.54 18.19L21.17 19.6L19.19 20.87L16.25 18.19zM18.88 22.02L20.19 23.28L15.35 26.26L12.06 26.26zM23.33 22.02L21.35 23.28L24.59 26.26L27.88 26.26z", .fill = true }} };
/// The joint of its last two strokes.
const diamond: zui.Icon = .{ .view = 32, .parts = &.{.{ .d = "M21.67 19.92L23.24 21.44L20.85 22.96L19.28 21.44z", .fill = true }} };

const Banner = struct {
    animate: bool,

    const fill: zui.Style = .{ .width = .pct(100), .height = .pct(100), .display = .flex, .align_items = .center, .justify_content = .center, .color = .white };

    pub fn render(self: *Banner, cx: *zui.RenderCx) *zui.Element {
        const over: zui.Style = .{ .position = .absolute, .inset = .{ .top = .zero, .left = .zero }, .color = .hex("#e8b061") };
        const logo = ui.div(cx, .{ .style = .{ .position = .relative } }).children(.{
            ui.icon(cx, .{ .a11y = .{ .role = .image, .label = "ZUI" } }, &mark, .px(190)),
            ui.icon(cx, .{ .style = over }, &diamond, .px(190)),
        });
        return ui.surface(cx, .{ .class = &.{&fill} }, .{ .shader = &sweep, .params = &.{1.6}, .animate = self.animate }).child(logo);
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
