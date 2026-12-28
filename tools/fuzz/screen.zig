//! A screen of the kit's components, used at random: clicked, typed in, scrolled, resized.

const std = @import("std");
const zui = @import("zui");
const damage = @import("damage.zig");
const Parts = @import("parts.zig").Parts;
const ui = zui.ui;
const kit = zui.kit;

const Fruit = enum { apple, pear, plum };
const Page = enum { fields, list, grid, text, cards, code, map };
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
    grid: kit.List = .{},
    groups: [5]usize = .{ 3, 0, 200, 7, 41 },
    source: []const u8,
    code: zui.TextField = .{},
    code_scroll: zui.Scroll = .{},
    caret: zui.CaretEvent = undefined,
    at: [2]f32 = .{ 0, 0 },
    zoom: f32 = 1,

    pub fn deinit(self: *Screen, app: *zui.App) void {
        self.name.deinit(app);
        self.bio.deinit(app);
        self.code.deinit(app);
        self.list.deinit(app);
        self.grid.deinit(app);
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
                kit.list(cx, .{ .count = self.rows, .row_height = if (self.wrap) .px(24) else null, .list = &self.list, .on_activate = .on(cx, self, opened, .{}), .style = .{ .height = .px(160) } }, self, row),
            }),
            .grid => kit.list(cx, .{
                .groups = if (self.fruit == .plum) null else &self.groups,
                .count = 100,
                .columns = if (self.wrap) .{ .at_least = .px(self.volume) } else .{ .exactly = 3 },
                .direction = if (self.open) .across else .down,
                .gap = .px(5),
                .row_height = if (self.fruit == .pear) .px(20) else null,
                .row_width = if (self.fruit == .pear) .px(30) else null,
                .list = &self.grid,
                .on_activate = .on0(cx, self, regroup),
                .style = .{ .height = .px(160) },
            }, self, cell),
            .text => kit.markdown(cx, .{ .source = self.source }),
            .cards => self.cards(cx),
            .code => self.editor(cx),
            .map => self.map(cx),
        };
        return ui.col(cx, .{ .style = .{ .width = .pct(100), .height = .pct(100) } }).children(.{
            kit.segmented(cx, Page, .{ .bind = &self.page, .label = "Page" }),
            kit.menuButton(cx, .{ .button = .{ .text = "Menu" }, .items = &.{ .{ .text = "Ask", .on_click = .on(cx, self, ask, .{true}) }, .{ .text = "Off", .disabled = true } } }),
            kit.splitPane(cx, .{ .bind = &self.side, .min = .px(40), .max = .px(300), .label = "Side", .style = .{ .flex_grow = 1 } }, ui.div(cx, .{}).child("side"), kit.scrollView(cx, .{}, body)),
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

    fn editor(self: *Screen, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{}).children(.{
            kit.checkbox(cx, .{ .text = "Wrap", .bind = &self.wrap }),
            ui.textArea(cx, .{
                .scroll = &self.code_scroll,
                .style = .{ .height = .px(150), .white_space = if (self.wrap) .pre_wrap else .pre, .tab_size = self.volume / 10 },
                .gutter = .{},
                .current_line = .hex("#333333"),
                .max_length = if (self.fruit == .plum) 200 else null,
                .read_only = self.fruit == .apple,
                .on_change = .on0(cx, self, coded),
                .on_caret = .on0(cx, self, moved),
            }, &self.code),
            if (self.open) null else ui.div(cx, .{ .key = .of("offer"), .overlay = .{ .anchor = .{ .caret = &self.code } } }).child(ui.fmt(cx, "{d}", .{self.rows})),
        });
    }

    /// Marks at random places, which need not be where characters start.
    fn coded(self: *Screen, cx: *zui.EventCx) void {
        const n: u32 = @intCast(self.code.text().len);
        var marks: [6]zui.Mark = undefined;
        for (&marks, 1..) |*m, i| {
            const at: u32 = @intCast(n * i / 7);
            m.* = .{ .start = at, .end = at + 9, .color = .hex("#ff0000"), .background = if (i % 2 == 0) .hex("#004400") else null, .whole_line = i == 4, .underline = .{ .shape = .wavy } };
        }
        self.code.setMarks(cx, "some", &marks) catch {};
        cx.notify();
    }

    fn moved(self: *Screen, cx: *zui.EventCx, e: *zui.CaretEvent) void {
        std.debug.assert(e.end <= self.code.text().len and e.line > 0);
        self.rows = e.line;
        cx.notify();
    }

    fn map(self: *Screen, cx: *zui.RenderCx) *zui.Element {
        const pannable = ui.div(cx, .{
            .style = .{ .height = .px(150), .overflow = .auto },
            .on_pan = .on0(cx, self, pan),
            .on_pinch = .on0(cx, self, pinch),
            .on_long_press = .on(cx, self, longPress, .{}),
        });
        return pannable.children(.{
            ui.div(cx, .{ .style = .{ .margin = .{ .left = .px(self.at[0]), .top = .px(self.at[1]) }, .font_size = .px(self.zoom * 14) } }).child("somewhere on the map"),
            ui.div(cx, .{ .on_pan = if (self.wrap) .on0(cx, self, pan) else null, .on_click = .on(cx, self, more, .{@as(usize, 1)}) }).child("a place"),
        });
    }

    fn pan(self: *Screen, cx: *zui.EventCx, e: *zui.PanEvent) void {
        for (&self.at, e.delta) |*a, d| a.* = std.math.clamp(a.* + d, -500, 500);
        for (e.velocity) |v| std.debug.assert(std.math.isFinite(v));
        cx.notify();
    }

    fn pinch(self: *Screen, cx: *zui.EventCx, e: *zui.PinchEvent) void {
        self.zoom = std.math.clamp(self.zoom * e.scale, 0.2, 5);
        cx.notify();
    }

    /// The box goes away under the press.
    fn longPress(self: *Screen, cx: *zui.EventCx, _: *zui.MouseEvent) void {
        self.page = .fields;
        cx.notify();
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

    fn cell(_: *Screen, cx: *zui.RenderCx, r: kit.Row) *zui.Element {
        return ui.div(cx, .{ .style = .{ .height = .px(@floatFromInt(10 + r.index % 9)) } }).child(ui.fmt(cx, "{s}{d}", .{ if (r.header) "head " else "", r.nth }));
    }

    /// The row opened goes, or its group fills up.
    fn regroup(self: *Screen, cx: *zui.EventCx, e: *kit.ListEvent) void {
        if (self.fruit != .plum) {
            const n = if (e.nth % 2 == 0) e.nth + 1 else 0;
            self.grid.splice(e.index - e.nth, n, 0) catch {};
            self.groups[e.group] -= n;
            if (n == 0) self.groups[e.group] += 30;
        }
        cx.notify();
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

const presses = [_][]const u8{ "tab", "tab", "shift-tab", "enter", "space", "escape", "up", "down", "left", "right", "shift-left", "shift-down", "home", "end", "pageup", "pagedown", "backspace", "delete", "ctrl-a", "ctrl-c", "ctrl-x", "ctrl-v", "ctrl-z", "ctrl-shift-z", "ctrl-left", "ctrl-backspace", "shift-right", "shift-up", "shift-end", "ctrl-shift-right", "ctrl-shift-left", "ctrl-shift-home" };

/// Uses one of the two screens at random.
pub fn use(gpa: std.mem.Allocator, r: std.Random, steps: usize) !void {
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    const source = try damage.damaged(arena.allocator(), r, damage.markdown, &damage.markdown_pieces);
    const app: *zui.App = try .create(gpa, .{});
    defer app.destroy();
    if (r.boolean()) return drive(app, r, try app.view(Parts, .{ .random = r, .page = r.enumValue(@FieldType(Parts, "page")) }), steps);
    return drive(app, r, try app.view(Screen, .{ .source = source }), steps);
}

fn drive(app: *zui.App, r: std.Random, v: anytype, steps: usize) !void {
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
        switch (r.uintLessThan(u8, 22)) {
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
            20 => try h.middleClick(x, y),
            21 => try h.pinch(x, y, r.float(f32) * 3),
            13 => try h.textEditing(damage.typed[r.uintLessThan(usize, damage.typed.len)], r.intRangeAtMost(i32, -1, 4), 0),
            14 => {
                size = .{ r.float(f32) * 800, r.float(f32) * 600 };
                h.window.resize(size, 1);
                try h.settle();
            },
            else => try h.advance(r.intRangeLessThan(i64, 0, 600)),
        }
        if (r.uintLessThan(u8, 4) == 0) try same(app, &h);
    }
}

/// The boxes are where a layout that takes nothing from the last one puts them.
fn same(app: *zui.App, h: *zui.app.Headless) !void {
    const f = &h.window.frame;
    const as_is = try h.dumpAlloc(app.gpa);
    defer app.gpa.free(as_is);
    f.tree_valid = false;
    f.laid = null;
    h.window.dirty = true;
    try h.settle();
    const afresh = try h.dumpAlloc(app.gpa);
    defer app.gpa.free(afresh);
    if (std.mem.eql(u8, as_is, afresh)) return;
    var a = std.mem.splitScalar(u8, as_is, '\n');
    var b = std.mem.splitScalar(u8, afresh, '\n');
    while (a.next()) |was| {
        const now = b.next() orelse "nothing";
        if (!std.mem.eql(u8, was, now)) std.debug.print("was {s}\nnow {s}\n", .{ was, now });
    }
    return error.LaidOutOtherwise;
}
