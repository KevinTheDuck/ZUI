//! A list in groups with a selection.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 300 };

// [example]
const line: zui.Style = .{ .height = .pct(100), .padding = .xy(.px(12), .px(4)), .align_items = .center };
const groups = [_][]const u8{ "Today", "Yesterday", "Earlier" };

pub const Example = struct {
    list: kit.List = .{},
    picked: kit.Selection = .{},

    pub fn deinit(self: *Example, app: *zui.App) void {
        self.list.deinit(app);
        self.picked.deinit(app);
    }

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return kit.list(cx, .{
            .groups = &.{ 3, 5, 1000 },
            .row_height = .px(32),
            .list = &self.list,
            .selection = &self.picked,
            .label = "Messages",
            .style = .{ .height = .pct(100) },
        }, self, row);
    }

    fn row(_: *Example, cx: *zui.RenderCx, r: kit.Row) *zui.Element {
        const text = if (r.header) groups[r.group] else ui.fmt(cx, "Message {d}", .{r.index + 1});
        return ui.row(cx, .{ .class = &.{&line} }).child(text);
    }
};
// [/example]
