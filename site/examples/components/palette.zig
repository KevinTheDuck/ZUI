//! A command palette that a button opens.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 560, 380 };

// [example]
pub const Example = struct {
    open: bool = false,
    last: []const u8 = "No command yet",

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        const commands = [_]kit.Command{
            .{ .text = "Toggle sidebar", .group = "View", .on_run = .on(cx, self, run, .{}) },
            .{ .text = "Dark theme", .group = "Theme", .keywords = "appearance", .on_run = .on(cx, self, run, .{}) },
            .{ .text = "Light theme", .group = "Theme", .keywords = "appearance", .on_run = .on(cx, self, run, .{}) },
            .{ .text = "Save", .group = "File", .keywords = "write disk", .shortcut = "Ctrl+S", .on_run = .on(cx, self, run, .{}) },
        };
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(16), .align_items = .start } }).children(.{
            kit.button(cx, .{ .text = "Open the palette", .on_click = .on0(cx, self, show) }),
            self.last,
            if (self.open) kit.commandPalette(cx, .{ .commands = &commands, .on_close = .on0(cx, self, close) }) else null,
        });
    }

    fn run(self: *Example, cx: *zui.EventCx, e: *kit.CommandRun) void {
        self.last = e.command.text;
        cx.notify();
    }

    fn show(self: *Example, cx: *zui.EventCx) void {
        self.open = true;
        cx.notify();
    }

    fn close(self: *Example, cx: *zui.EventCx) void {
        self.open = false;
        cx.notify();
    }
};
// [/example]
