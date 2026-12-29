//! A combo box, and a multi-select whose list the app owns.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 360 };

// [example]
const Country = enum { brazil, france, germany, indonesia, japan, kenya, norway };
const Tag = enum { design, docs, performance, testing };

pub const Example = struct {
    country: Country = .japan,
    tags: std.ArrayList(Tag) = .empty,

    pub fn deinit(self: *Example, app: *zui.App) void {
        self.tags.deinit(app.gpa);
    }

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(16) } }).children(.{
            kit.comboBox(cx, Country, .{ .label = "Country", .bind = &self.country }),
            kit.multiSelect(cx, Tag, .{ .label = "Tags", .placeholder = "Add tags", .bind = &self.tags }),
        });
    }
};
// [/example]
