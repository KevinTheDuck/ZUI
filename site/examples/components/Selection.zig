//! Rows picked one by one or in a range.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 260 };

// [example]
pub const Example = struct {
    list: kit.List = .{},
    picked: kit.Selection = .{},

    pub fn sample(app: *zui.App) !Example {
        var self: Example = .{};
        errdefer self.deinit(app);
        for ([_]u64{ 1, 2, 4 }) |id| try self.picked.add(app, id);
        return self;
    }

    pub fn deinit(self: *Example, app: *zui.App) void {
        self.list.deinit(app);
        self.picked.deinit(app);
    }

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .style = .{ .height = .pct(100) } }).children(.{
            ui.text(cx, .{ .style = .{ .padding = .px(12) } }, ui.fmt(cx, "{d} selected", .{self.picked.count()})),
            kit.list(cx, .{
                .count = 100,
                .row_height = .px(32),
                .list = &self.list,
                .selection = &self.picked,
                .on_select = .on0(cx, self, changed),
                .label = "Photos",
                .style = .{ .flex_grow = 1, .min_height = .zero },
            }, self, row),
        });
    }

    fn row(_: *Example, cx: *zui.RenderCx, r: kit.Row) *zui.Element {
        return ui.row(cx, .{ .style = .{ .height = .pct(100), .padding = .xy(.px(12), .zero), .align_items = .center } }).child(ui.fmt(cx, "Photo {d}", .{r.index + 1}));
    }

    fn changed(_: *Example, cx: *zui.EventCx) void {
        cx.notify();
    }
};
// [/example]
