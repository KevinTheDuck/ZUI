//! A screen of the kit's components, used at random: clicked, typed in, scrolled, resized.

const std = @import("std");
const zui = @import("zui");
const damage = @import("damage.zig");
const ui = zui.ui;
const kit = zui.kit;

const Fruit = enum { apple, pear, plum };
const Page = enum { fields, list, text, cards };
/// A card dragged about, by where it is.
const Card = struct { at: usize };

const Screen = struct {
    page: Page = .fields,
    fruit: Fruit = .pear,
    wrap: bool = false,
    volume: f32 = 40,
    side: f32 = 120,
    open: bool = false,
    rows: usize = 40,
    order: [12]u8 = .{ 0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11 },
    name: zui.TextField = .{},
    bio: zui.TextField = .{},
    list: kit.List = .{},
    source: []const u8,

    pub fn deinit(self: *Screen, app: *zui.App) void {
        self.name.deinit(app.gpa);
        self.bio.deinit(app.gpa);
        self.list.deinit(app);
    }

    pub fn render(self: *Screen, cx: *zui.RenderCx) *zui.Element {
        const body = switch (self.page) {
            .fields => ui.col(cx, .{ .style = .{ .gap = .px(6) } }).children(.{
                kit.textField(cx, .{ .label = "Name", .clearable = true }, &self.name),
                kit.textField(cx, .{ .label = "Bio", .multiline = true }, &self.bio),
                kit.checkbox(cx, .{ .text = "Wrap", .bind = &self.wrap }),
                kit.toggleSwitch(cx, .{ .text = "Wrap too", .bind = &self.wrap }),
                kit.radioGroup(cx, Fruit, .{ .bind = &self.fruit, .label = "Fruit" }),
                kit.select(cx, Fruit, .{ .bind = &self.fruit, .label = "Pick" }),
                kit.slider(cx, .{ .bind = &self.volume, .label = "Volume" }),
                if (self.wrap) kit.tooltip(cx, .{ .text = "Now it wraps" }, kit.button(cx, .{ .text = "Hint" })) else null,
            }),
            .list => ui.col(cx, .{}).children(.{
                kit.button(cx, .{ .text = "More", .on_click = .on(cx, self, more, .{@as(usize, 1000)}) }),
                kit.button(cx, .{ .text = "None", .on_click = .on(cx, self, more, .{@as(usize, 0)}) }),
                kit.list(cx, .{ .count = self.rows, .row_height = if (self.wrap) 24 else null, .list = &self.list, .on_activate = .on(cx, self, opened, .{}), .style = .{ .height = .px(160) } }, self, row),
            }),
            .text => kit.markdown(cx, .{ .source = self.source }),
            .cards => self.cards(cx),
        };
        return ui.col(cx, .{ .style = .{ .width = .pct(100), .height = .pct(100) } }).children(.{
            kit.segmented(cx, Page, .{ .bind = &self.page, .label = "Page" }),
            kit.menuButton(cx, .{ .button = .{ .text = "Menu" }, .items = &.{ .{ .text = "Ask", .on_click = .on(cx, self, ask, .{true}) }, .{ .text = "Off", .disabled = true } } }),
            kit.splitPane(cx, .{ .bind = &self.side, .min = 40, .max = 300, .label = "Side", .style = .{ .flex_grow = 1 } }, ui.div(cx, .{}).child("side"), kit.scrollView(cx, .{}, body)),
            if (self.open) kit.modal(cx, .{ .title = "Sure?", .on_close = .on(cx, self, ask, .{false}) }, .{kit.button(cx, .{ .text = "OK", .on_click = .on(cx, self, ask, .{false}) })}) else null,
        });
    }

    fn cards(self: *Screen, cx: *zui.RenderCx) *zui.Element {
        const all = ui.div(cx, .{ .style = .{ .height = .px(120), .overflow_y = .auto }, .drops = &.{.on(cx, self, dropped, .{})} });
        for (self.order, 0..) |c, i| _ = all.child(ui.div(cx, .{
            .key = .of(c),
            .style = .{ .height = .px(24), .dragging = &.{ .opacity = 0.4 }, .drag_over = &.{ .height = .px(40) } },
            .drag = .of(cx, Card{ .at = i }),
            .drag_ghost = !self.wrap,
            .drops = &.{ .on(cx, self, swap, .{i}), .on(cx, self, dropped, .{}) },
            .on_drag_over = .on(cx, self, over, .{i}),
        }).child(ui.fmt(cx, "card {d}", .{c})));
        if (cx.dragged(Card)) |c| if (self.wrap) {
            _ = all.child(ui.div(cx, .{ .overlay = .{ .anchor = .pointer } }).child(ui.fmt(cx, "{d}", .{c.at})));
        };
        return all;
    }

    fn swap(self: *Screen, cx: *zui.EventCx, drop: *const zui.Drop(Card), to: usize) void {
        std.mem.swap(u8, &self.order[drop.item.at], &self.order[to]);
        cx.notify();
    }

    fn over(_: *Screen, e: *zui.DragEvent, at: usize) void {
        if (at % 3 == 0) e.refuse();
    }

    fn dropped(self: *Screen, cx: *zui.EventCx, drop: *const zui.Drop(zui.Files)) void {
        self.rows = drop.item.paths.len;
        cx.notify();
    }

    fn row(self: *Screen, cx: *zui.RenderCx, r: kit.Row) *zui.Element {
        return ui.div(cx, .{ .style = .{ .height = .px(if (self.wrap) 24 else 16 + @as(f32, @floatFromInt(r.index % 5))) } }).child(ui.fmt(cx, "row {d}", .{r.index}));
    }

    fn more(self: *Screen, cx: *zui.EventCx, n: usize) void {
        self.rows = if (n == 0) 0 else self.rows + n;
        cx.notify();
    }

    fn opened(self: *Screen, cx: *zui.EventCx, e: *kit.ListEvent) void {
        self.rows = e.index;
        cx.notify();
    }

    fn ask(self: *Screen, cx: *zui.EventCx, on: bool) void {
        self.open = on;
        cx.notify();
    }
};

const presses = [_][]const u8{ "tab", "tab", "shift-tab", "enter", "space", "escape", "up", "down", "left", "right", "shift-left", "shift-down", "home", "end", "pageup", "pagedown", "backspace", "delete", "ctrl-a", "ctrl-c", "ctrl-x", "ctrl-v", "ctrl-z", "ctrl-shift-z", "ctrl-left", "ctrl-backspace" };

pub fn use(gpa: std.mem.Allocator, r: std.Random, steps: usize) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const source = try damage.damaged(arena.allocator(), r, damage.markdown, &damage.markdown_pieces);
    const app: *zui.App = try .create(gpa, .{});
    defer app.destroy();
    const v = try app.view(Screen, .{ .source = source });
    var size: [2]f32 = .{ 420, 360 };
    var h: zui.app.Headless = .init(app, v, size);
    defer h.deinit();
    // Half the time menus may leave the window.
    if (r.boolean()) h.window.screen = .{ .area = .{ .x = -200, .y = -100, .w = 900, .h = 700 }, .size = .{ 900, 700 } };
    try h.settle();
    for (0..steps) |_| {
        // Some of them past the window's edges, where popups are.
        const x = r.float(f32) * (size[0] + 100);
        const y = r.float(f32) * (size[1] + 100);
        switch (r.uintLessThan(u8, 20)) {
            0...3 => try h.click(x, y),
            4 => try h.rightClick(x, y),
            5 => try h.move(x, y),
            6 => try h.pointer(x, y, r.intRangeAtMost(u8, 1, 3), .{ .shift = r.boolean() }, .{ r.float(f32) * size[0], r.float(f32) * size[1] }),
            7 => try h.wheel(x, y, r.float(f32) * 20 - 10),
            8...10 => try h.press(presses[r.uintLessThan(usize, presses.len)]),
            11, 12 => try h.textInput(damage.typed[r.uintLessThan(usize, damage.typed.len)]),
            // Held, moved and let go apart, so that anything may come in the middle of a drag.
            16 => try h.hold(x, y),
            17 => try h.release(x, y),
            18 => try h.dropFiles(x, y, &.{ "/a", "/b" }),
            19 => try h.dropText(x, y, damage.typed[r.uintLessThan(usize, damage.typed.len)]),
            13 => try h.textEditing(damage.typed[r.uintLessThan(usize, damage.typed.len)], r.intRangeAtMost(i32, -1, 4), 0),
            14 => {
                size = .{ r.float(f32) * 800, r.float(f32) * 600 };
                h.window.resize(size, 1);
                try h.settle();
            },
            else => try h.advance(r.intRangeLessThan(i64, 0, 600)),
        }
    }
}
