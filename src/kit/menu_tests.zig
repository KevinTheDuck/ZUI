//! Menus that run actions, and the menu bar, in a window driven by the pointer and keys.

const std = @import("std");
const app_mod = @import("app");
const element = @import("element");
const text = @import("text");
const editing = @import("input").editing;
const kit = @import("root.zig");

const App = app_mod.App;
const Headless = app_mod.Headless;
const ui = element.ui;
const testing = std.testing;

const Save = struct {};
const Close = struct {};
const Show = struct { n: u32 };
const Lost = struct {};

const Doc = struct {
    field: text.Field = .{},
    saved: u32 = 0,
    closed: u32 = 0,
    shown: u32 = 0,

    pub fn deinit(self: *Doc, app: *App) void {
        self.field.deinit(app);
    }

    fn save(self: *Doc, _: *App.EventCx, _: *const Save) void {
        self.saved += 1;
    }
    fn close(self: *Doc, _: *App.EventCx, _: *const Close) void {
        self.closed += 1;
    }
    fn show(self: *Doc, cx: *App.EventCx, a: *const Show) void {
        self.shown = a.n;
        cx.showNotification(.{ .title = "Shown", .action = .of(Save{}) }) catch {};
    }

    pub fn render(self: *Doc, cx: *App.RenderCx) *element.Element {
        return ui.div(cx, .{ .key_context = "Doc", .actions = &.{ .on0(cx, self, save), .on0(cx, self, close), .on0(cx, self, show) }, .style = .{ .display = .flex, .flex_direction = .column, .gap = .px(200) } }).children(.{
            kit.menuBar(cx, .{}),
            kit.textField(cx, .{ .label = "Text" }, &self.field),
            kit.menuButton(cx, .{ .button = .{ .text = "More" }, .items = &.{ .{ .text = "Save it", .action = .of(Save{}) }, .{ .text = "Close it", .action = .of(Close{}) } } }),
        });
    }
};

const menus = [_]app_mod.Menu{
    .{ .text = "File", .items = &.{
        .{ .text = "Save", .action = .of(Save{}) },
        .{ .text = "Lost", .action = .of(Lost{}) },
        .separator,
        .{ .text = "Close", .action = .of(Close{}) },
    } },
    .{ .text = "Edit", .items = &.{ .{ .text = "Copy", .action = .of(editing.Copy{}) }, .{ .text = "Cut", .action = .of(editing.Cut{}) } } },
    .{ .text = "View", .items = &.{ .{ .text = "Zoom", .submenu = &.{.{ .text = "Twice", .action = .of(Show{ .n = 2 }) }} }, .{ .text = "Once", .action = .of(Show{ .n = 1 }), .checked = true } } },
};

fn at(h: *Headless, role: Headless.Role, name: []const u8) ![2]f32 {
    const n = (try h.access()).find(role, name) orelse return error.NotThere;
    return .{ n.bounds.x + n.bounds.w / 2, n.bounds.y + n.bounds.h / 2 };
}

test "a menu bar runs its items where focus was, by the pointer and by keys" {
    if (@import("builtin").os.tag == .macos) return error.SkipZigTest;
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    try app.setMenus(&menus);
    try app.keymap.bind("primary-s", .of(Save{}), "Doc");
    const v = try app.view(Doc, .{});
    const doc = v.get(app).?;
    var h: Headless = .init(app, v, .{ 600, 500 });
    defer h.deinit();
    try h.settle();
    try h.fill(.text_input, "Text", "one two");
    try h.press("primary-a");

    // A press opens a menu, the pointer moves on to the one beside it, and Copy finds the
    // input's selection.
    const file = try at(&h, .menu_item, "File");
    const edit = try at(&h, .menu_item, "Edit");
    try h.click(file[0], file[1]);
    var tree = try h.access();
    try testing.expect(tree.find(.menu_item, "File").?.expanded.?);
    try testing.expect(tree.find(.menu_item, "Lost").?.disabled and !tree.find(.menu_item, "Save").?.disabled);
    const dump = try h.dumpAlloc(testing.allocator);
    defer testing.allocator.free(dump);
    try testing.expect(std.mem.indexOf(u8, dump, "text \"Ctrl+S\"") != null);
    try h.move(edit[0], edit[1]);
    tree = try h.access();
    try testing.expect(!tree.find(.menu_item, "File").?.expanded.? and tree.find(.menu_item, "Save") == null);
    const cut = try at(&h, .menu_item, "Cut");
    try h.click(cut[0], cut[1]);
    try testing.expectEqualStrings("", doc.field.text());
    const clip = try app.clipboardText(testing.allocator);
    defer testing.allocator.free(clip);
    try testing.expectEqualStrings("one two", clip);
    // Focus is back in the input.
    try h.textInput("x");
    try testing.expectEqualStrings("x", doc.field.text());

    // Pointing at the one beside opens it, and a press on it then closes it.
    try h.click(edit[0], edit[1]);
    try h.move(file[0], file[1]);
    try testing.expect((try h.access()).find(.menu_item, "Save") != null);
    try h.click(file[0], file[1]);
    try testing.expect((try h.access()).find(.menu_item, "Save") == null);
    try h.textInput("y");
    try testing.expectEqualStrings("xy", doc.field.text());

    // Right goes on to the menu beside, or into a submenu; left comes back.
    try h.click(file[0], file[1]);
    try h.press("right right");
    try testing.expect((try h.access()).find(.menu_item, "Zoom") != null);
    try h.press("right enter");
    try testing.expectEqual(2, doc.shown);
    try h.click(file[0], file[1]);
    try h.press("left down enter");
    try testing.expectEqual(1, doc.shown);
    try h.click(file[0], file[1]);
    try h.press("escape");
    try h.textInput("z");
    try testing.expectEqualStrings("xyz", doc.field.text());
}

test "a menu button's items run actions where it is, and the system's menus and notifications do in the window" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Doc, .{});
    const doc = v.get(app).?;
    var h: Headless = .init(app, v, .{ 600, 500 });
    defer h.deinit();
    try h.settle();
    try h.clickOn(.button, "More");
    try h.clickOn(.menu_item, "Close it");
    try testing.expectEqual(1, doc.closed);

    try app.setTray(.{ .icon = "", .menu = &.{ .{ .text = "Save now", .action = .of(Save{}) }, .{ .text = "Show", .action = .of(Show{ .n = 7 }) } } });
    try h.pickMenu("Save now");
    try testing.expectEqual(1, doc.saved);
    try h.pickMenu("Show");
    try testing.expectEqual(7, doc.shown);
    try h.clickNotification("Shown");
    try testing.expectEqual(2, doc.saved);
    try testing.expectError(error.NotThere, h.clickNotification("Shown"));
    try testing.expectError(error.NotThere, h.pickMenu("Gone"));
}

test "a finger opens a menu and its submenu by tapping, and picks from it" {
    if (@import("builtin").os.tag == .macos) return error.SkipZigTest;
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    try app.setMenus(&menus);
    const v = try app.view(Doc, .{});
    const doc = v.get(app).?;
    var h: Headless = .init(app, v, .{ 600, 500 });
    defer h.deinit();
    try h.settle();
    inline for (.{ .{ .menu_item, "View" }, .{ .menu_item, "Zoom" }, .{ .menu_item, "Twice" } }) |it| {
        const p = try at(&h, it[0], it[1]);
        try h.tap(p[0], p[1]);
        try h.advance(400);
    }
    try testing.expectEqual(2, doc.shown);
}

test "a long menu shows all of its items where there is room, and keeps its separators where there isn't" {
    const Long = struct {
        const items = blk: {
            var all: [29]kit.MenuItem = undefined;
            for (&all, 0..) |*it, i| it.* = if (i % 2 == 1) .separator else .{ .text = if (i == 28) "Last" else "Another" };
            break :blk all;
        };

        pub fn render(_: *@This(), cx: *App.RenderCx) *element.Element {
            return kit.menuButton(cx, .{ .button = .{ .text = "More" }, .items = &items });
        }
    };
    for ([_]f32{ 800, 300 }) |height| {
        const app = try App.create(testing.allocator, .{});
        defer app.destroy();
        const view = try app.view(Long, .{});
        var h: Headless = .init(app, view, .{ 400, height });
        defer h.deinit();
        try h.settle();
        try h.clickOn(.button, "More");
        try h.settle();
        const tree = try h.access();
        var separators: usize = 0;
        for (tree.nodes.items) |n| if (n.is(.separator)) {
            separators += 1;
            try testing.expectEqual(1, n.bounds.h);
        };
        try testing.expectEqual(14, separators);
        const last = tree.find(.menu_item, "Last").?.bounds;
        try testing.expectEqual(height == 800, last.y >= 0 and last.y + last.h <= height);
    }
}
