//! Every component of the kit, a page of them at a time: an app for `steps.zig`, to compare what
//! screen readers get of them.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;
const icons = kit.icons;

const Page = enum { controls, fields, lists, content, layers };
const Size = enum { small, medium, large };
const City = enum { bergen, oslo, tromso };

const lesson =
    \\# Pointers
    \\
    \\Who *frees* it is a matter of `ownership`, see [the reference](https://example.com).
    \\
    \\- [x] Read
    \\- [ ] Try
    \\
    \\1. One owner
    \\
    \\> Two owners free twice.
    \\
    \\| Pointer | Owners |
    \\|:--|--:|
    \\| unique | one |
    \\
    \\```zig
    \\const a = 1;
    \\```
;

pub const Parts = struct {
    page: Page = .controls,
    on: bool = true,
    off: bool = false,
    size: Size = .medium,
    volume: f32 = 30,
    color: zui.Color = zui.Color.hex("#5b8def"),
    at_page: usize = 3,
    name: zui.TextField = .{},
    notes: zui.TextField = .{},
    pin: zui.TextField = .{},
    form: kit.Form = .{},
    copies: u8 = 3,
    city: City = .bergen,
    cities: std.ArrayList(City) = .empty,
    due: ?zui.Date = .{ .year = 2026, .month = 12, .day = 24 },
    at: ?zui.Time = .{ .hour = 9, .minute = 30 },
    list: kit.List = .{},
    picked: kit.Selection = .{},
    table: kit.Table = .{},
    rows: kit.Selection = .{},
    tree: kit.Tree = .{},
    dock: kit.Dock(Size) = .{},
    side: f32 = 200,
    asking: bool = false,
    sheet: bool = false,
    palette: bool = false,

    pub fn mounted(self: *Parts, cx: *zui.EventCx) !void {
        try self.dock.set(cx.app, .{ .pane = .{ .tabs = &.{ .small, .large } } });
    }

    pub fn deinit(self: *Parts, app: *zui.App) void {
        inline for (.{ "name", "notes", "pin" }) |f| @field(self, f).deinit(app.gpa);
        inline for (.{ "list", "picked", "table", "rows", "tree", "dock" }) |f| @field(self, f).deinit(app);
        self.cities.deinit(app.gpa);
    }

    fn flip(self: *Parts, cx: *zui.EventCx, comptime what: std.meta.FieldEnum(Parts)) void {
        @field(self, @tagName(what)) = !@field(self, @tagName(what));
        cx.notify();
    }
    fn ask(self: *Parts, cx: *zui.EventCx) void {
        self.flip(cx, .asking);
    }
    fn slide(self: *Parts, cx: *zui.EventCx) void {
        self.flip(cx, .sheet);
    }
    fn command(self: *Parts, cx: *zui.EventCx) void {
        self.flip(cx, .palette);
    }
    fn tell(_: *Parts, cx: *zui.EventCx) void {
        kit.toast(cx, .{ .kind = .success, .text = "Saved" });
    }
    fn nothing(_: *Parts) void {}

    fn row(_: *Parts, cx: *zui.RenderCx, r: kit.Row) *zui.Element {
        return ui.text(cx, .{}, ui.fmt(cx, "File {d}", .{r.index + 1}));
    }
    fn cell(_: *Parts, cx: *zui.RenderCx, c: kit.Cell) *zui.Element {
        if (c.column == 1) return kit.button(cx, .{ .text = "Open", .size = .sm });
        return ui.text(cx, .{}, ui.fmt(cx, "Row {d}", .{c.row + 1}));
    }
    fn children(_: *Parts, of: ?u64) []const u64 {
        const parent = of orelse return &.{ 1, 2 };
        return if (parent == 1) &.{ 3, 4 } else &.{};
    }
    fn node(_: *Parts, cx: *zui.RenderCx, n: kit.Node) *zui.Element {
        return ui.text(cx, .{}, ui.fmt(cx, "Node {d}", .{n.id}));
    }
    fn tab(_: *Parts, p: Size) kit.DockTab {
        return .{ .text = @tagName(p) };
    }
    fn panel(_: *Parts, cx: *zui.RenderCx, p: Size) *zui.Element {
        return ui.div(cx, .{}).child(ui.fmt(cx, "In {t}", .{p}));
    }

    fn controls(self: *Parts, cx: *zui.RenderCx) *zui.Element {
        return column(cx).children(.{
            ui.div(cx, .{ .a11y = .{ .role = .heading, .level = 1 } }).child("Controls"),
            kit.button(cx, .{ .text = "Save", .on_click = .on0(cx, self, nothing) }),
            kit.button(cx, .{ .text = "Never", .disabled = true }),
            kit.button(cx, .{ .icon = &icons.trash, .label = "Delete" }),
            kit.checkbox(cx, .{ .text = "Wrap", .bind = &self.on }),
            kit.toggleSwitch(cx, .{ .text = "Sound", .bind = &self.off }),
            kit.radioGroup(cx, Size, .{ .label = "Size", .bind = &self.size }),
            kit.segmented(cx, Size, .{ .label = "Width", .bind = &self.size }),
            kit.slider(cx, .{ .label = "Volume", .bind = &self.volume }),
            kit.progress(cx, .{ .label = "Copying", .value = 0.4, .value_text = "2 of 5 files" }),
            kit.progress(cx, .{ .label = "Looking" }),
            kit.toolbar(cx, .{ .label = "Text" }, .{
                kit.button(cx, .{ .icon = &icons.code, .label = "Code", .pressed = self.on }),
                kit.toolbarSeparator(cx),
                kit.button(cx, .{ .icon = &icons.copy, .label = "Copy" }),
            }),
            kit.breadcrumbs(cx, .{ .items = &.{ .{ .text = "Home", .on_click = .on0(cx, self, nothing) }, .{ .text = "Music" } } }),
            kit.pager(cx, .{ .pages = 12, .bind = &self.at_page }),
            kit.badge(cx, .{ .text = "Beta", .kind = .info }),
            kit.badge(cx, .{ .label = "Online", .kind = .success }),
            kit.banner(cx, .{ .kind = .warning, .text = "No connection", .description = "Changes are kept here.", .on_close = .on0(cx, self, nothing) }),
            kit.skeleton(cx, .{}),
            kit.spinner(cx, .{}),
        });
    }

    fn fields(self: *Parts, cx: *zui.RenderCx) *zui.Element {
        return column(cx).children(.{
            kit.fieldGroup(cx, .{ .title = "Member", .description = "Who it is for." }, .{
                kit.textField(cx, .{ .label = "Name", .form = &self.form, .rules = &.{.required}, .placeholder = "Yours", .description = "Shown to others" }, &self.name),
                kit.textField(cx, .{ .label = "Notes", .multiline = true }, &self.notes),
                kit.textField(cx, .{ .label = "Pin", .secret = true }, &self.pin),
            }),
            kit.select(cx, Size, .{ .label = "Size", .bind = &self.size }),
            kit.numberField(cx, u8, .{ .label = "Copies", .bind = &self.copies, .min = 1, .max = 9 }),
            kit.comboBox(cx, City, .{ .label = "City", .bind = &self.city }),
            kit.multiSelect(cx, City, .{ .label = "Cities", .bind = &self.cities }),
            kit.dateField(cx, .{ .label = "Due", .bind = &self.due }),
            kit.timeField(cx, .{ .label = "At", .bind = &self.at }),
            kit.formField(cx, .{ .label = "Notify me", .description = "By mail", .row = true }, kit.toggleSwitch(cx, .{ .bind = &self.on, .label = "Notify me" })),
            kit.button(cx, .{ .text = "Send", .on_click = self.form.submit(cx, .on0(cx, self, tell)) }),
            kit.calendar(cx, .{ .bind = &self.due, .label = "Day" }),
            kit.colorPicker(cx, .{ .bind = &self.color, .alpha = true }),
            kit.colorWell(cx, .{ .bind = &self.color, .label = "Fill" }, null),
        });
    }

    fn lists(self: *Parts, cx: *zui.RenderCx) *zui.Element {
        const tall: zui.Style = .{ .height = .px(180) };
        return column(cx).children(.{
            kit.list(cx, .{ .list = &self.list, .selection = &self.picked, .label = "Files", .count = 1000, .row_height = .px(24), .style = tall }, self, row),
            kit.table(cx, .{
                .table = &self.table,
                .count = 500,
                .columns = &.{ .{ .text = "Name", .width = .px(200), .grow = 1 }, .{ .text = "Do", .width = .px(100) } },
                .selection = &self.rows,
                .on_sort = .on0(cx, self, nothing),
                .label = "Rows",
                .style = tall,
            }, self, .{ .cell = cell }),
            kit.tree(cx, .{ .tree = &self.tree, .label = "Nodes", .style = tall }, self, .{ .children = children, .row = node }),
            kit.scrollView(cx, .{ .style = .{ .height = .px(60) } }, .{ "One", "Two", "Three", "Four" }),
        });
    }

    fn content(self: *Parts, cx: *zui.RenderCx) *zui.Element {
        return column(cx).children(.{
            kit.markdown(cx, .{ .source = lesson }),
            kit.codeBlock(cx, .{ .text = "const b = 2;\nconst c = 3;", .lang = "zig" }),
            kit.image(cx, .{ .src = .{ .path = "none.png" }, .alt = "Album cover", .style = .{ .width = .px(40), .height = .px(40) } }),
            kit.avatar(cx, .{ .name = "Ada Lovelace" }),
            kit.disclosure(cx, .{ .title = "Advanced", .bind = &self.on }, "What is in it."),
            kit.accordion(cx, .{ .one = true }, &.{
                .{ .title = "Shipping", .content = ui.div(cx, .{}).child("Two days."), .open = true },
                .{ .title = "Returns", .content = ui.div(cx, .{}).child("Thirty days.") },
            }),
            ui.div(cx, .{ .style = .{ .height = .px(120) } }).child(kit.splitPane(cx, .{ .bind = &self.side, .label = "Side" }, "Left", "Right")),
            kit.dock(cx, Size, .{ .dock = &self.dock, .style = .{ .height = .px(160) } }, self, .{ .tab = tab, .view = panel }),
        });
    }

    fn layers(self: *Parts, cx: *zui.RenderCx) *zui.Element {
        const items = &[_]kit.MenuItem{ .heading("Order"), .{ .text = "Newest", .checked = true }, .separator, .{ .text = "More", .submenu = &.{.{ .text = "By size" }} }, .{ .text = "None", .disabled = true } };
        return column(cx).children(.{
            kit.menuBar(cx, .{ .menus = &.{ .{ .text = "File", .items = &.{.{ .text = "Open" }} }, .{ .text = "View", .items = &.{.{ .text = "Larger" }} } } }),
            kit.menuButton(cx, .{ .button = .{ .text = "Sort" }, .items = items }),
            kit.contextMenu(cx, .{ .items = items }).child("Press the other button"),
            kit.tooltip(cx, .{ .text = "To the trash", .delay_ms = 0 }, kit.button(cx, .{ .text = "Bin" })),
            kit.button(cx, .{ .text = "Ask", .on_click = .on0(cx, self, ask) }),
            kit.button(cx, .{ .text = "Slide", .on_click = .on0(cx, self, slide) }),
            kit.button(cx, .{ .text = "Command", .on_click = .on0(cx, self, command) }),
            kit.button(cx, .{ .text = "Tell", .on_click = .on0(cx, self, tell) }),
            if (self.asking) kit.modal(cx, .{ .title = "Leave?", .on_close = .on0(cx, self, ask) }, .{ "Nothing is saved.", kit.actions(cx, kit.button(cx, .{ .text = "Stay", .on_click = .on0(cx, self, ask) })) }) else null,
            if (self.sheet) kit.sheet(cx, .{ .title = "Details", .on_close = .on0(cx, self, slide) }, "Along the edge.") else null,
            if (self.palette) kit.commandPalette(cx, .{ .commands = &.{ .{ .text = "Sort by name", .group = "Sort" }, .{ .text = "Sort by age", .group = "Sort" }, .{ .text = "Leave" } }, .on_close = .on0(cx, self, command) }) else null,
        });
    }

    fn column(cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .style = .{ .gap = .px(10), .align_items = .stretch, .max_width = .px(560) } });
    }

    pub fn render(self: *Parts, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .style = .{ .padding = .px(16), .gap = .px(12) } }).children(.{
            kit.tabs(cx, Page, .{ .label = "Pages", .bind = &self.page }, switch (self.page) {
                inline else => |p| @field(Parts, @tagName(p))(self, cx),
            }),
            kit.toaster(cx, .{}),
        });
    }
};

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Parts, .{}), .{ .title = "Parts", .size = .{ 640, 1400 } });
}
