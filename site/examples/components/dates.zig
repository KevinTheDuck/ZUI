//! A calendar, and fields for a date and a time.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 600, 330 };

// [example]
pub const Example = struct {
    day: ?zui.Date = .{ .year = 2026, .month = 6, .day = 18 },
    at: ?zui.Time = .{ .hour = 9, .minute = 30 },

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.row(cx, .{ .style = .{ .padding = .px(24), .gap = .px(24), .flex_wrap = .wrap, .align_items = .start } }).children(.{
            kit.calendar(cx, .{ .label = "Day", .bind = &self.day }),
            ui.col(cx, .{ .style = .{ .gap = .px(16), .flex_grow = 1 } }).children(.{
                kit.dateField(cx, .{ .label = "Day", .bind = &self.day }),
                kit.timeField(cx, .{ .label = "Time", .bind = &self.at, .step = 15 }),
            }),
        });
    }
};
// [/example]
