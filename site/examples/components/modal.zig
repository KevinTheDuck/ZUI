//! A dialog that asks, and a sheet at the side.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 560, 320 };

// [example]
pub const Example = struct {
    open: enum { nothing, dialog, sheet } = .nothing,

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.row(cx, .{ .style = .{ .padding = .px(24), .gap = .px(8) } }).children(.{
            kit.button(cx, .{ .text = "Delete…", .on_click = .on(cx, self, show, .{.dialog}) }),
            kit.button(cx, .{ .text = "Details", .on_click = .on(cx, self, show, .{.sheet}) }),
            switch (self.open) {
                .nothing => null,
                .dialog => kit.modal(cx, .{ .title = "Delete 3 files?", .on_close = .on(cx, self, show, .{.nothing}) }, .{
                    "This cannot be undone.",
                    kit.actions(cx, .{
                        kit.button(cx, .{ .text = "Cancel", .on_click = .on(cx, self, show, .{.nothing}) }),
                        kit.button(cx, .{ .text = "Delete", .variant = .danger, .on_click = .on(cx, self, show, .{.nothing}) }),
                    }),
                }),
                .sheet => kit.sheet(cx, .{ .title = "Details", .on_close = .on(cx, self, show, .{.nothing}) }, "3 files, 1.2 MB"),
            },
        });
    }

    fn show(self: *Example, cx: *zui.EventCx, what: @FieldType(Example, "open")) void {
        self.open = what;
        cx.notify();
    }
};
// [/example]
