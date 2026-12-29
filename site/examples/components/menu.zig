//! A menu with a submenu, and one that a right click opens.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;
const icons = kit.icons;

pub const size: [2]u32 = .{ 480, 300 };

// [example]
pub const Example = struct {
    grid: bool = true,
    last: []const u8 = "Nothing chosen",

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return ui.row(cx, .{ .style = .{ .padding = .px(24), .gap = .px(12), .flex_wrap = .wrap, .align_items = .center, .align_content = .start } }).children(.{
            kit.menuButton(cx, .{ .button = .{ .text = "File" }, .items = &.{
                .{ .text = "Rename", .icon = &icons.pencil, .shortcut = "F2", .on_click = .on(cx, self, choose, .{"Rename"}) },
                .{ .text = "Export", .submenu = &.{
                    .{ .text = "PDF", .on_click = .on(cx, self, choose, .{"PDF"}) },
                    .{ .text = "PNG", .on_click = .on(cx, self, choose, .{"PNG"}) },
                } },
                .{ .text = "Show grid", .checked = self.grid, .on_click = .on0(cx, self, toggleGrid) },
                .separator,
                .{ .text = "Delete", .danger = true, .on_click = .on(cx, self, choose, .{"Delete"}) },
            } }),
            kit.contextMenu(cx, .{
                .items = &.{.{ .text = "Copy", .on_click = .on(cx, self, choose, .{"Copy"}) }},
                .style = .{ .padding = .px(8), .radius = .px(6), .background = .surface },
            }).child("Right-click here"),
            self.last,
        });
    }

    fn choose(self: *Example, cx: *zui.EventCx, name: []const u8) void {
        self.last = name;
        cx.notify();
    }

    fn toggleGrid(self: *Example, cx: *zui.EventCx) void {
        self.grid = !self.grid;
        cx.notify();
    }
};
// [/example]
