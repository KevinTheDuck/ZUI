//! A toolbar with toggle buttons, and breadcrumbs.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;
const icons = kit.icons;

pub const size: [2]u32 = .{ 480, 150 };

// [example]
pub const Example = struct {
    sidebar: bool = true,
    grid: bool = false,
    folder: []const u8 = "Pictures",

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(16), .align_items = .start } }).children(.{
            kit.toolbar(cx, .{ .label = "View" }, .{
                kit.button(cx, .{ .icon = &icons.sidebar, .label = "Sidebar", .variant = .ghost, .pressed = self.sidebar, .on_click = .on(cx, self, toggle, .{.sidebar}) }),
                kit.button(cx, .{ .icon = &icons.grid, .label = "Grid", .variant = .ghost, .pressed = self.grid, .on_click = .on(cx, self, toggle, .{.grid}) }),
                kit.toolbarSeparator(cx),
                kit.button(cx, .{ .icon = &icons.refresh, .label = "Reload", .variant = .ghost }),
            }),
            kit.breadcrumbs(cx, .{ .items = &.{
                .{ .text = "Home", .on_click = .on(cx, self, open, .{"Home"}) },
                .{ .text = "Albums", .on_click = .on(cx, self, open, .{"Albums"}) },
                .{ .text = self.folder },
            } }),
        });
    }

    fn toggle(self: *Example, cx: *zui.EventCx, what: enum { sidebar, grid }) void {
        switch (what) {
            .sidebar => self.sidebar = !self.sidebar,
            .grid => self.grid = !self.grid,
        }
        cx.notify();
    }

    fn open(self: *Example, cx: *zui.EventCx, folder: []const u8) void {
        self.folder = folder;
        cx.notify();
    }
};
// [/example]
