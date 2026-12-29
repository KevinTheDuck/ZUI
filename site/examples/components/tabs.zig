//! Tabs of an enum, with a panel for each.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 150 };

// [example]
const Section = enum { general, keys, about };

pub const Example = struct {
    section: Section = .general,

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.div(cx, .{ .style = .{ .padding = .px(24) } }).child(
            kit.tabs(cx, Section, .{ .bind = &self.section, .label = "Settings" }, switch (self.section) {
                .general => ui.text(cx, .{ .style = .{ .padding = .px(12) } }, "Language, start page and updates"),
                .keys => ui.text(cx, .{ .style = .{ .padding = .px(12) } }, "Keyboard shortcuts"),
                .about => ui.text(cx, .{ .style = .{ .padding = .px(12) } }, "Version and licenses"),
            }),
        );
    }
};
// [/example]
