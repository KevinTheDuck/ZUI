//! An SVG document to zoom and pan.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 230 };

// [example]
const diagram: zui.Svg = .{
    .size = .{ 320, 160 },
    .view = .{ 0, 0, 320, 160 },
    .parts = &.{
        .{ .d = "M20 50h100v60h-100z", .fill = .hex("#4f7fe0") },
        .{ .d = "M200 50h100v60h-100z", .fill = .hex("#e0a34f") },
        .{ .d = "M120 78h60v-10l20 12l-20 12v-10h-60z", .fill = .hex("#8b949e") },
    },
};

pub const Example = struct {
    pub fn render(_: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.div(cx, .{ .style = .{ .padding = .px(24) } }).child(kit.svgView(cx, .{ .doc = &diagram, .label = "Two boxes and an arrow" }));
    }
};
// [/example]
