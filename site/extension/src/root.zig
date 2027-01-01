//! An extension for ZUI.
//!
//!   template.view(cx, .{ .text = "Hello" })

const zui = @import("zui");

pub const Options = struct {
    /// Copied.
    text: []const u8,
    key: zui.Element.Key = .none,
    class: []const *const zui.Style = &.{},
    style: ?zui.Style = null,
};

/// Creates a box with a text.
pub fn view(cx: *zui.RenderCx, opts: Options) *zui.Element {
    return zui.ui.div(cx, .{
        .key = opts.key,
        .class = opts.class,
        .style = opts.style orelse box,
    }).child(opts.text);
}

const box: zui.Style = .{
    .padding = .all(.d(12)),
    .border = .all(.px(1), .border),
    .radius = .px(6),
    .background = .surface,
    .color = .text,
};

test {
    _ = @import("tests.zig");
}
