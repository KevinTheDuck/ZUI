//! A segmented control from an enum, and a radio group with texts of its own.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 200 };

// [example]
const Range = enum { day, week, month };
const Size = enum { small, large };

pub const Example = struct {
    range: Range = .week,
    size: Size = .small,

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(20), .align_items = .start } }).children(.{
            kit.segmented(cx, Range, .{ .label = "Range", .bind = &self.range }),
            kit.radioGroup(cx, Size, .{ .label = "Size", .bind = &self.size, .options = &.{
                .{ .value = .small, .text = "Small", .description = "Up to 2 GB" },
                .{ .value = .large, .text = "Large", .description = "Up to 50 GB" },
            } }),
        });
    }
};
// [/example]
