//! A screen of the components that `screen.zig` has not: tables, trees, docks, tabs, forms, dates,
//! colors and charts.

const std = @import("std");
const zui = @import("zui");
const damage = @import("damage.zig");
const ui = zui.ui;
const kit = zui.kit;
const charts = zui.charts;

const Page = enum { table, tree, dock, tabs, form, dates, color, xy, pie, palette };
const Fruit = enum { apple, pear, plum };
const Bump = struct {};
/// What `odd` numbers a chart may be given.
const odd = [_]f64{ 0, 1, -1, 1e-300, 1e300, -1e300, std.math.nan(f64), std.math.inf(f64), -std.math.inf(f64), 0.1, 1234567 };

pub const Parts = struct {
    random: std.Random,
    page: Page,
    flags: [4]bool = @splat(false),
    count: usize = 30,
    fruit: Fruit = .pear,
    maybe: ?Fruit = null,
    fruits: std.ArrayList(Fruit) = .empty,
    table: kit.Table = .{},
    picked: kit.Selection = .{},
    tree: kit.Tree = .{},
    kids: [3]u64 = .{ 0, 0, 0 },
    dock: kit.Dock(u8) = .{},
    open: u8 = 5,
    name: zui.TextField = .{},
    form: kit.Form = .{},
    port: u16 = 80,
    small: i8 = 0,
    share: f32 = 0.5,
    due: ?zui.Date = null,
    at: ?zui.Time = null,
    color: zui.Color = .hex("#4f7fe0"),
    current: usize = 1,
    ys: [2][40]f64 = undefined,
    asking: bool = true,

    pub fn deinit(self: *Parts, app: *zui.App) void {
        self.fruits.deinit(app.gpa);
        self.table.deinit(app);
        self.picked.deinit(app);
        self.tree.deinit(app);
        self.dock.deinit(app);
        self.name.deinit(app);
    }

    pub fn mounted(self: *Parts, cx: *zui.EventCx) !void {
        for (&self.ys) |*s| for (s) |*y| {
            y.* = if (self.random.uintLessThan(u8, 8) == 0) odd[self.random.uintLessThan(usize, odd.len)] else self.random.float(f64) * 100 - 20;
        };
        try self.dock.set(cx.app, .{ .row = .{
            .first = &.{ .pane = .{ .tabs = &.{ 0, 1, 2 }, .active = 1 } },
            .second = &.{ .column = .{ .share = 0.3, .first = &.{ .pane = .{ .tabs = &.{3} } }, .second = &.{ .pane = .{ .tabs = &.{4} } } } },
        } });
        cx.notify();
    }

    pub fn render(self: *Parts, cx: *zui.RenderCx) *zui.Element {
        const toggles = ui.row(cx, .{});
        for (&self.flags, 0..) |*f, i| _ = toggles.child(kit.checkbox(cx, .{ .key = .of(i), .text = "flag", .bind = f }));
        return ui.col(cx, .{ .style = .{ .width = .pct(100), .height = .pct(100) }, .actions = if (self.flags[0]) &.{.on0(cx, self, bump)} else &.{} }).children(.{
            kit.segmented(cx, Page, .{ .bind = &self.page, .label = "Page" }),
            toggles,
            kit.button(cx, .{ .text = "Other data", .on_click = .on0(cx, self, other) }),
            kit.scrollView(cx, .{}, switch (self.page) {
                .table => self.files(cx),
                .tree => self.nodes(cx),
                .dock => kit.dock(cx, u8, .{ .dock = &self.dock, .closes = !self.flags[1], .style = .{ .height = .px(200) } }, self, .{ .tab = dockTab, .view = dockView }),
                .tabs => self.tabs(cx),
                .form => self.fields(cx),
                .dates => ui.col(cx, .{}).children(.{
                    kit.dateField(cx, .{ .label = "Due", .bind = &self.due, .min = if (self.flags[0]) .{ .year = 2026, .month = 2, .day = 10 } else null, .max = if (self.flags[1]) .{ .year = 2026, .month = 3, .day = 1 } else null }),
                    kit.timeField(cx, .{ .label = "At", .bind = &self.at, .step = if (self.flags[2]) 7 else 30 }),
                    kit.calendar(cx, .{ .bind = &self.due, .allowed = if (self.flags[3]) even else null }),
                }),
                .color => ui.col(cx, .{}).children(.{
                    kit.colorPicker(cx, .{ .bind = &self.color, .alpha = self.flags[0] }),
                    kit.colorWell(cx, .{ .bind = &self.color, .label = "Fill" }, null),
                    kit.pager(cx, .{ .pages = self.count, .bind = &self.current }),
                }),
                .xy => self.plots(cx),
                .pie => self.pies(cx),
                .palette => self.palette(cx),
            }),
            kit.toaster(cx, .{}),
        });
    }

    fn files(self: *Parts, cx: *zui.RenderCx) *zui.Element {
        return kit.table(cx, .{
            .table = &self.table,
            .count = self.count,
            .columns = &.{
                .{ .text = "Name", .width = .px(90), .grow = if (self.flags[0]) 1 else 0 },
                .{ .text = "Size", .width = .px(60), .alignment = .end, .hidden = self.flags[1] },
                .{ .text = "Kind", .max = .px(80), .moves = false },
                .{ .text = "Date", .resizes = false, .sorts = false },
            },
            .selection = if (self.flags[2]) &self.picked else null,
            .striped = self.flags[3],
            .on_sort = .on(cx, self, sorted, .{}),
            .style = .{ .height = .px(150) },
        }, self, .{ .cell = cell });
    }

    fn cell(_: *Parts, cx: *zui.RenderCx, c: kit.Cell) *zui.Element {
        return ui.text(cx, .{}, ui.fmt(cx, "{d}/{d}", .{ c.row, c.column }));
    }

    fn sorted(self: *Parts, cx: *zui.EventCx, s: *kit.Sort) void {
        std.debug.assert(s.column < 3);
        self.count += 1;
        cx.notify();
    }

    fn nodes(self: *Parts, cx: *zui.RenderCx) *zui.Element {
        return kit.tree(cx, .{
            .tree = &self.tree,
            .selection = if (self.flags[0]) &self.picked else null,
            .click_opens = self.flags[1],
            .lines = self.flags[2],
            .style = .{ .height = .px(150) },
        }, self, .{ .children = under, .branch = isBranch, .row = node });
    }

    /// Three under each, and with the last flag one of them is what it is under.
    fn under(self: *Parts, of: ?u64) []const u64 {
        const n = of orelse 0;
        if (n > 1 << 40) return &.{};
        self.kids = .{ n * 3 + 1, n * 3 + 2, if (self.flags[3]) n else n * 3 + 3 };
        return self.kids[0..@min(3, self.count)];
    }

    fn isBranch(_: *Parts, id: u64) bool {
        return id % 4 != 0;
    }

    fn node(_: *Parts, cx: *zui.RenderCx, n: kit.Node) *zui.Element {
        return ui.text(cx, .{}, ui.fmt(cx, "node {d}", .{n.id}));
    }

    fn dockTab(_: *Parts, t: u8) kit.DockTab {
        return .{ .text = if (t % 2 == 0) "Even" else "Odd", .closes = t != 3 };
    }

    fn dockView(self: *Parts, cx: *zui.RenderCx, t: u8) *zui.Element {
        return kit.button(cx, .{ .text = ui.fmt(cx, "in {d}", .{t}), .on_click = .on0(cx, self, another) });
    }

    fn another(self: *Parts, cx: *zui.EventCx) !void {
        self.open +%= 1;
        try self.dock.open(cx.app, self.open);
        cx.notify();
    }

    fn tabs(self: *Parts, cx: *zui.RenderCx) *zui.Element {
        const all = [_]kit.Tab(usize){ .{ .value = 0, .text = "Zero" }, .{ .value = 1, .text = "One", .disabled = self.flags[0] }, .{ .value = 2, .text = "Two", .closes = false }, .{ .value = 3, .text = "Three" } };
        return ui.col(cx, .{}).children(.{
            kit.tabs(cx, usize, .{ .tabs = all[0..@min(all.len, self.count)], .bind = &self.current, .label = "Tabs", .on_close = if (self.flags[1]) .on(cx, self, closed, .{}) else null }, "panel"),
            kit.accordion(cx, .{ .one = self.flags[2] }, &.{ .{ .title = "A", .content = ui.text(cx, .{}, "a") }, .{ .title = "B", .open = true, .content = ui.text(cx, .{}, "b") } }),
            kit.disclosure(cx, .{ .title = "More" }, "more"),
            kit.breadcrumbs(cx, .{ .items = &.{ .{ .text = "Home", .on_click = .on0(cx, self, other) }, .{ .text = "Here" } } }),
            kit.toolbar(cx, .{ .label = "Bar" }, .{ kit.button(cx, .{ .text = "a" }), kit.toolbarSeparator(cx), kit.button(cx, .{ .text = "b", .disabled = self.flags[3] }) }),
        });
    }

    fn closed(self: *Parts, cx: *zui.EventCx, _: *kit.Change(usize)) void {
        self.count = @min(self.count, 4) -| 1;
        self.current = 0;
        cx.notify();
    }

    fn fields(self: *Parts, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{}).children(.{
            kit.textField(cx, .{ .label = "Name", .form = &self.form, .rules = &.{ .required, .atLeast(3), .email } }, &self.name),
            kit.numberField(cx, u16, .{ .label = "Port", .bind = &self.port, .min = 1, .max = if (self.flags[0]) 100 else null }),
            kit.numberField(cx, i8, .{ .label = "Small", .bind = &self.small, .step = 100 }),
            kit.numberField(cx, f32, .{ .label = "Share", .bind = &self.share, .min = 0, .max = 1, .step = 0.05, .decimals = if (self.flags[1]) 2 else null, .unit = "%" }),
            kit.comboBox(cx, Fruit, .{ .label = "Fruit", .bind = &self.fruit }),
            kit.select(cx, ?Fruit, .{ .label = "Maybe", .bind = &self.maybe }),
            kit.multiSelect(cx, Fruit, .{ .label = "Fruits", .bind = &self.fruits, .on_add = if (self.flags[2]) .on(cx, self, added, .{}) else null }),
            kit.button(cx, .{ .text = "Send", .on_click = self.form.submit(cx, .on(cx, self, sent, .{})) }),
        });
    }

    fn added(self: *Parts, cx: *zui.EventCx, _: *kit.AddOption) void {
        self.count += 1;
        cx.notify();
    }

    fn sent(self: *Parts, cx: *zui.EventCx) void {
        self.form.reset();
        kit.toast(cx, .{ .text = "Sent", .kind = .danger, .action = .{ .text = "Undo", .on_click = .on0(cx, self, other) } });
    }

    fn plots(self: *Parts, cx: *zui.RenderCx) *zui.Element {
        const n = @min(self.count, 40);
        const series = [_]charts.Series{ .{ .name = "One", .values = self.ys[0][0..n] }, .{ .name = "Two", .values = self.ys[1][0 .. n / 2] } };
        const opts: charts.Options = .{
            .label = "Chart",
            .series = series[0..if (self.flags[0]) 1 else 2],
            .stacked = self.flags[1],
            .across = self.flags[2],
            .values = self.flags[2],
            .marks = &.{.{ .value = 30, .name = "Limit" }},
            .axes = !self.flags[3],
            .on_pick = .on0(cx, self, other),
        };
        return ui.col(cx, .{}).children(.{ charts.line(cx, opts), charts.area(cx, opts), charts.bar(cx, opts) });
    }

    fn pies(self: *Parts, cx: *zui.RenderCx) *zui.Element {
        const opts: charts.PieOptions = .{ .label = "Pie", .hole = if (self.flags[0]) 0 else 0.6, .slices = &.{
            .{ .name = "a", .value = self.ys[0][0] },
            .{ .name = "b", .value = self.ys[0][1] },
            .{ .name = "c", .value = self.ys[0][2] },
        } };
        return ui.col(cx, .{}).children(.{ charts.pie(cx, opts), charts.table(cx, .{ .chart = .{ .label = "Data", .series = &.{.{ .name = "One", .values = &self.ys[0] }} } }) });
    }

    fn palette(self: *Parts, cx: *zui.RenderCx) *zui.Element {
        const list = [_]kit.Command{
            .{ .text = "Other data", .group = "Data", .on_run = .on0(cx, self, other) },
            .{ .text = "Bump", .action = .of(Bump{}) },
            .{ .text = "Größe ändern", .keywords = "size 日本" },
        };
        return ui.col(cx, .{}).children(.{
            kit.button(cx, .{ .text = "Commands", .on_click = .on(cx, self, ask, .{true}) }),
            if (self.asking) kit.commandPalette(cx, .{ .commands = &list, .on_close = .on(cx, self, ask, .{false}) }) else null,
            if (self.flags[1]) kit.sheet(cx, .{ .title = "Sheet", .on_close = .on0(cx, self, other) }, .{ui.input(cx, .{}, &self.name)}) else null,
        });
    }

    fn ask(self: *Parts, cx: *zui.EventCx, on: bool) void {
        self.asking = on;
        cx.notify();
    }

    fn bump(self: *Parts, cx: *zui.EventCx, _: *const Bump) void {
        self.count += 1;
        cx.notify();
    }

    fn even(d: zui.Date) bool {
        return d.day % 2 == 0;
    }

    /// Other data than what is shown, scrolled and picked.
    fn other(self: *Parts, cx: *zui.EventCx) void {
        const counts = [_]usize{ 0, 1, 2, 3, 7, 40, 1000, 1_000_000 };
        self.count = counts[self.random.uintLessThan(usize, counts.len)];
        for (&self.flags) |*f| f.* = self.random.boolean();
        self.ys[0][self.random.uintLessThan(usize, 40)] = odd[self.random.uintLessThan(usize, odd.len)];
        cx.notify();
    }
};
