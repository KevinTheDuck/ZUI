//! Markdown with a task list, a table and a callout.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 480 };

// [example]
const source =
    \\## Release notes
    \\
    \\Text can be **bold**, *italic* or `code`, with [links](https://ziglang.org).
    \\
    \\- [x] Tables
    \\- [ ] Footnotes
    \\
    \\| Format | Import | Export |
    \\| --- | :---: | :---: |
    \\| CSV | Yes | Yes |
    \\| PDF | No | Yes |
    \\
    \\> [!NOTE]
    \\> Exports are saved next to the original.
;

pub const Example = struct {
    pub fn render(_: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.div(cx, .{ .style = .{ .padding = .px(24) } }).child(kit.markdown(cx, .{ .source = source }));
    }
};
// [/example]
