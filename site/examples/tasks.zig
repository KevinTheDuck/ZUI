//! The task list from the tutorial.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

// [state]
const Task = struct { id: u32, text: []const u8, done: bool = false };

pub const Tasks = struct {
    list: std.ArrayList(Task) = .empty,
    next_id: u32 = 0,
    draft: zui.TextField = .{},

    pub fn deinit(self: *Tasks, app: *zui.App) void {
        for (self.list.items) |t| app.gpa.free(t.text);
        self.list.deinit(app.gpa);
        self.draft.deinit(app);
    }
    // [/state]

    // [styles]
    const page: zui.Style = .{ .padding = .px(24), .gap = .px(16), .min_height = .pct(100) };
    const row: zui.Style = .{
        .align_items = .center,
        .gap = .px(8),
        .padding = .xy(.px(12), .px(8)),
        .radius = .px(8),
        .background = .surface,
        .border = .all(.px(1), .border),
        .transition = &.{.{ .props = .{ .opacity = true, .border = true }, .ms = 150 }},
        .hover = &.{ .border = .all(.px(1), .accent) },
        .starting = &.{ .opacity = 0 },
    };
    const leaving: zui.Style = .{ .opacity = 0 };
    const grow: zui.Style = .{ .flex_grow = 1 };
    // [/styles]

    /// Tasks to start with.
    pub fn sample(app: *zui.App) !Tasks {
        var self: Tasks = .{};
        errdefer self.deinit(app);
        for ([_][]const u8{ "Water the plants", "Call the bank", "Book a table" }) |text| try self.append(app.gpa, text);
        self.list.items[0].done = true;
        return self;
    }

    // [render]
    pub fn render(self: *Tasks, cx: *zui.RenderCx) *zui.Element {
        const rows = ui.col(cx, .{ .style = .{ .gap = .px(8) } });
        for (self.list.items) |t| rows.add(self.taskRow(cx, t));

        return ui.col(cx, .{ .class = &.{&page} }).children(.{
            ui.row(cx, .{ .style = .{ .gap = .px(8) } }).children(.{
                kit.textField(cx, .{ .placeholder = "What needs doing?", .on_submit = .on0(cx, self, add), .class = &.{&grow} }, &self.draft),
                kit.button(cx, .{ .text = "Add", .variant = .primary, .on_click = .on0(cx, self, add) }),
            }),
            if (self.list.items.len > 0) rows else ui.text(cx, .{ .style = .{ .color = .muted } }, "Nothing to do."),
        });
    }

    fn taskRow(self: *Tasks, cx: *zui.RenderCx, t: Task) *zui.Element {
        return ui.row(cx, .{ .key = .of(t.id), .class = &.{&row}, .leave = &leaving }).children(.{
            kit.checkbox(cx, .{ .text = t.text, .value = t.done, .on_change = .on(cx, self, setDone, .{t.id}) }),
            ui.spacer(cx),
            kit.button(cx, .{ .icon = &kit.icons.trash, .label = "Delete", .variant = .ghost, .size = .sm, .on_click = .on(cx, self, delete, .{t.id}) }),
        });
    }
    // [/render]

    // [handlers]
    fn add(self: *Tasks, cx: *zui.EventCx) !void {
        const text = std.mem.trim(u8, self.draft.text(), " ");
        if (text.len == 0) return;
        try self.append(cx.app.gpa, text);
        try self.draft.set(cx, "");
        cx.notify();
    }

    fn append(self: *Tasks, gpa: std.mem.Allocator, text: []const u8) !void {
        try self.list.ensureUnusedCapacity(gpa, 1);
        self.list.appendAssumeCapacity(.{ .id = self.next_id, .text = try gpa.dupe(u8, text) });
        self.next_id += 1;
    }

    fn setDone(self: *Tasks, cx: *zui.EventCx, e: *kit.Change(bool), id: u32) void {
        self.list.items[self.indexOf(id)].done = e.value;
        cx.notify();
    }

    fn delete(self: *Tasks, cx: *zui.EventCx, id: u32) void {
        const gone = self.list.orderedRemove(self.indexOf(id));
        cx.app.gpa.free(gone.text);
        cx.notify();
    }
    // [/handlers]

    fn indexOf(self: *const Tasks, id: u32) usize {
        return for (self.list.items, 0..) |t, i| {
            if (t.id == id) break i;
        } else unreachable;
    }
};

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Tasks, try .sample(app)), .{ .title = "Tasks", .size = .{ 480, 560 } });
}

// [test]
test "tasks are added, done and deleted" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Tasks, .{});
    var h: zui.app.Headless = .init(app, view, .{ 480, 560 });
    defer h.deinit();
    try h.settle();
    const tasks = view.get(app).?;

    try h.fill(.text_input, "What needs doing?", "Water the plants");
    try h.press("enter");
    try std.testing.expectEqualStrings("Water the plants", tasks.list.items[0].text);

    try h.clickOn(.checkbox, "Water the plants");
    try std.testing.expect(tasks.list.items[0].done);

    try h.clickOn(.button, "Delete");
    try std.testing.expectEqual(0, tasks.list.items.len);
}
// [/test]
