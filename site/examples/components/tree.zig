//! A tree of folders and files.

const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

pub const size: [2]u32 = .{ 480, 230 };

// [example]
const Entry = struct { name: []const u8, inside: ?u64 = null, folder: bool = false };

/// A node's id is its index.
const entries = [_]Entry{
    .{ .name = "src", .folder = true },
    .{ .name = "main.zig", .inside = 0 },
    .{ .name = "views", .inside = 0, .folder = true },
    .{ .name = "sidebar.zig", .inside = 2 },
    .{ .name = "editor.zig", .inside = 2 },
    .{ .name = "build.zig" },
    .{ .name = "README.md" },
};

pub const Example = struct {
    files: kit.Tree = .{},

    pub fn mounted(self: *Example, cx: *zui.EventCx) !void {
        try self.files.setOpen(cx.app, 0, true);
    }

    pub fn deinit(self: *Example, app: *zui.App) void {
        self.files.deinit(app);
    }

    pub fn render(self: *Example, cx: *zui.RenderCx) *zui.Element {
        return kit.tree(cx, .{ .tree = &self.files, .label = "Files", .click_opens = true, .style = .{ .height = .pct(100) } }, self, .{
            .children = children,
            .branch = isFolder,
            .row = row,
        });
    }

    fn children(_: *Example, of: ?u64) []const u64 {
        const id = of orelse return &.{ 0, 5, 6 };
        return switch (id) {
            0 => &.{ 1, 2 },
            2 => &.{ 3, 4 },
            else => &.{},
        };
    }

    fn isFolder(_: *Example, id: u64) bool {
        return entries[@intCast(id)].folder;
    }

    fn row(_: *Example, cx: *zui.RenderCx, n: kit.Node) *zui.Element {
        return ui.text(cx, .{}, entries[@intCast(n.id)].name);
    }
};
// [/example]
