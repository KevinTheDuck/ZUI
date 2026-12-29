//! A dock with three panels in two panes.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 600, 280 };

// [example]
const Panel = enum { files, search, editor, terminal };

pub const Example = struct {
    dock: kit.Dock(Panel) = .{},

    pub fn mounted(self: *Example, cx: *zui.EventCx) !void {
        try self.dock.set(cx.app, .{ .row = .{
            .share = 0.35,
            .first = &.{ .pane = .{ .tabs = &.{ .files, .search } } },
            .second = &.{ .pane = .{ .tabs = &.{ .editor, .terminal } } },
        } });
    }

    pub fn deinit(self: *Example, app: *zui.App) void {
        self.dock.deinit(app);
    }

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return kit.dock(cx, Panel, .{ .dock = &self.dock, .style = .{ .height = .pct(100) } }, self, .{ .tab = tabOf, .view = panelOf });
    }

    fn tabOf(_: *Example, p: Panel) kit.DockTab {
        return .{ .text = switch (p) {
            .files => "Files",
            .search => "Search",
            .editor => "Editor",
            .terminal => "Terminal",
        } };
    }

    fn panelOf(self: *Example, cx: *zui.RenderCx, p: Panel) *zui.Element {
        return ui.div(cx, .{ .style = .{ .padding = .px(16) } }).child(ui.fmt(cx, "The {s} panel. Drag its tab to another pane or to an edge.", .{self.tabOf(p).text}));
    }
};
// [/example]
