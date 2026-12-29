//! A code block with a copy button.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 210 };

// [example]
const source =
    \\const std = @import("std");
    \\
    \\pub fn main() void {
    \\    std.debug.print("Hello\n", .{});
    \\}
;

pub const Example = struct {
    pub fn render(_: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.div(cx, .{ .style = .{ .padding = .px(24) } }).child(kit.codeBlock(cx, .{ .text = source, .lang = "zig" }));
    }
};
// [/example]
