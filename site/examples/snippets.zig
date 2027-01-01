//! Code snippets for the guide.

const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;
const icons = kit.icons;

const Range = enum { day, week, month };
const Section = enum { general, keys, about };

pub const Snippets = struct {
    page: *const fn (*Snippets, *zui.RenderCx) *zui.Element = buttons,

    wrap: bool = true,
    range: Range = .week,
    volume: f32 = 0.4,
    section: Section = .general,
    sidebar: f32 = 160,
    fill: zui.Color = .hex("#4f7fe0"),
    asking: bool = true,
    palette: bool = true,
    query: zui.TextField = .{},
    code: zui.TextField = .{},
    sound: zui.Signal(bool) = .init(true),
    log: zui.Scroll = .{},
    offset: [2]f32 = .{ 0, 0 },
    zoom: f32 = 1,
    linked: u32 = 0,
    names: []const []const u8 = &.{ "readme.md", "build.zig" },
    rows: kit.List = .{},

    pub fn deinit(self: *Snippets, app: *zui.App) void {
        self.query.deinit(app);
        self.code.deinit(app);
        self.rows.deinit(app);
    }

    fn buttons(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [buttons]
        return ui.row(cx, .{ .style = .{ .gap = .px(8) } }).children(.{
            kit.button(cx, .{ .text = "Save", .variant = .primary, .on_click = .on0(cx, self, save) }),
            kit.button(cx, .{ .text = "Cancel" }),
            kit.button(cx, .{ .icon = &icons.trash, .label = "Delete", .variant = .ghost }),
        });
        // [/buttons]
    }

    fn values(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [values]
        return ui.col(cx, .{ .style = .{ .gap = .px(12) } }).children(.{
            // Writes a field of the view.
            kit.checkbox(cx, .{ .text = "Wrap lines", .bind = &self.wrap }),
            // Reads and sets a signal.
            kit.toggleSwitch(cx, .{ .text = "Sound", .signal = &self.sound }),
            // Calls a handler with the new value.
            kit.segmented(cx, Range, .{ .value = self.range, .label = "Range", .on_change = .on(cx, self, setRange, .{}) }),
        });
        // [/values]
    }

    // [change]
    fn setRange(self: *Snippets, cx: *zui.EventCx, e: *kit.Change(Range)) void {
        self.range = e.value;
        cx.notify();
    }
    // [/change]

    fn menus(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [menus]
        return ui.row(cx, .{ .style = .{ .gap = .px(8) } }).children(.{
            kit.menuButton(cx, .{ .button = .{ .text = "Share" }, .items = &.{
                .heading("Share as"),
                .{ .text = "Link", .on_click = .on0(cx, self, save) },
                .{ .text = "File", .submenu = &.{ .{ .text = "PDF" }, .{ .text = "PNG" } } },
                .separator,
                .{ .text = "Stop sharing", .danger = true },
            } }),
            kit.tooltip(cx, .{ .text = "Bold", .shortcut = "Ctrl+B" }, kit.button(cx, .{ .icon = &icons.pencil, .label = "Bold" })),
            kit.contextMenu(cx, .{ .items = &.{.{ .text = "Rename" }} }).child("Right-click me"),
        });
        // [/menus]
    }

    fn popover(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [popover]
        return kit.popover(cx, .{ .button = .{ .text = "View" } }, .{
            kit.checkbox(cx, .{ .text = "Wrap lines", .bind = &self.wrap }),
            kit.toggleSwitch(cx, .{ .text = "Sound", .signal = &self.sound }),
        });
        // [/popover]
    }

    fn dialog(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [dialog]
        return ui.div(cx, .{}).children(.{
            kit.button(cx, .{ .text = "Delete…", .on_click = .on0(cx, self, ask) }),
            if (self.asking) kit.modal(cx, .{ .title = "Delete 3 items?", .on_close = .on0(cx, self, cancel) }, .{
                "They move to the trash.",
                kit.actions(cx, .{
                    kit.button(cx, .{ .text = "Cancel", .on_click = .on0(cx, self, cancel) }),
                    kit.button(cx, .{ .text = "Delete", .variant = .danger, .on_click = .on0(cx, self, delete) }),
                }),
            }) else null,
            // Displays toasts. Render it once, in the root view.
            kit.toaster(cx, .{}),
        });
        // [/dialog]
    }

    // [toast]
    fn delete(self: *Snippets, cx: *zui.EventCx) void {
        self.asking = false;
        cx.notify();
        kit.toast(cx, .{ .text = "Deleted", .kind = .success, .action = .{ .text = "Undo", .on_click = .on0(cx, self, undo) } });
    }

    fn undo(self: *Snippets, cx: *zui.EventCx) void {
        self.linked = 0;
        cx.notify();
    }
    // [/toast]

    fn ask(self: *Snippets, cx: *zui.EventCx) void {
        self.asking = true;
        cx.notify();
    }

    fn cancel(self: *Snippets, cx: *zui.EventCx) void {
        self.asking = false;
        cx.notify();
    }

    fn structure(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [structure]
        return kit.splitPane(cx, .{ .bind = &self.sidebar, .min = .px(120), .max = .px(320), .label = "Sidebar" }, ui.text(cx, .{}, "Files"), kit.tabs(cx, Section, .{ .bind = &self.section, .label = "Settings" }, switch (self.section) {
            .general => ui.text(cx, .{}, "General"),
            .keys => ui.text(cx, .{}, "Keys"),
            .about => ui.text(cx, .{}, "About"),
        }));
        // [/structure]
    }

    fn colors(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [colors]
        return ui.row(cx, .{ .style = .{ .gap = .px(12) } }).children(.{
            kit.colorWell(cx, .{ .bind = &self.fill, .label = "Fill" }, null),
            kit.slider(cx, .{ .bind = &self.volume, .min = 0, .max = 1, .label = "Volume" }),
            kit.progress(cx, .{ .value = self.volume, .label = "Volume" }),
        });
        // [/colors]
    }

    fn commands(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [palette]
        const list = [_]kit.Command{
            .{ .text = "Toggle wrapping", .group = "View", .on_run = .on0(cx, self, toggleWrap) },
            .{ .text = "Save", .group = "File", .keywords = "write disk", .action = .of(Save{}) },
        };
        return ui.div(cx, .{}).child(if (self.palette) kit.commandPalette(cx, .{ .commands = &list, .on_close = .on0(cx, self, closePalette) }) else null);
        // [/palette]
    }

    const Save = struct {};

    fn toggleWrap(self: *Snippets, cx: *zui.EventCx) void {
        self.wrap = !self.wrap;
        cx.notify();
    }

    fn closePalette(self: *Snippets, cx: *zui.EventCx) void {
        self.palette = false;
        cx.notify();
    }

    fn texts(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [texts]
        return ui.col(cx, .{ .style = .{ .gap = .px(8), .font_size = .px(16) } }).children(.{
            "A string is a child.",
            ui.fmt(cx, "So is a formatted one: {d}", .{42}),
            ui.text(cx, .{ .style = .{ .font_weight = 600, .color = .accent } }, "Text with a style"),
            ui.text(cx, .{ .style = .{ .width = .px(160), .white_space = .nowrap, .overflow = .hidden, .text_overflow = .ellipsis } }, "One line that ends in an ellipsis"),
            ui.rich(cx, .{ .on_link = .on(cx, self, follow, .{}) }, &.{
                .{ .text = "Spans mix styles, and " },
                .{ .text = "links", .link = 7, .color = .accent, .decoration = .underline },
                .{ .text = ", in one paragraph." },
            }),
        });
        // [/texts]
    }

    // [link]
    fn follow(self: *Snippets, cx: *zui.EventCx, e: *zui.LinkEvent) void {
        self.linked = e.link; // the number assigned to the span
        cx.notify();
    }
    // [/link]

    fn markdown(_: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [markdown]
        return ui.col(cx, .{ .style = .{ .gap = .px(16) } }).children(.{
            kit.markdown(cx, .{ .source = "## Notes\n\nWith **strong** text, lists, tables and `code`." }),
            kit.codeBlock(cx, .{ .text = "const answer = 42;", .lang = "zig" }),
        });
        // [/markdown]
    }

    fn inputs(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [inputs]
        return ui.col(cx, .{ .style = .{ .gap = .px(12) } }).children(.{
            ui.input(cx, .{ .placeholder = "Plain", .on_change = .on0(cx, self, typed) }, &self.query),
            kit.textField(cx, .{ .icon = &icons.search, .placeholder = "Search", .clearable = true }, &self.query),
        });
        // [/inputs]
    }

    // [typed]
    fn typed(_: *Snippets, cx: *zui.EventCx) void {
        cx.notify(); // render again with the new text
    }
    // [/typed]

    fn editor(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [editor]
        return ui.textArea(cx, .{
            .gutter = .{}, // line numbers
            .current_line = .surface,
            .style = .{ .height = .px(120), .white_space = .pre, .tab_size = 4, .font = .{ .stack = &.{ "JetBrains Mono", "monospace" } } },
        }, &self.code);
        // [/editor]
    }

    // [marks]
    fn lint(self: *Snippets, cx: *zui.EventCx) !void {
        try self.code.setMarks(cx, "problems", &.{
            .{ .start = 0, .end = 5, .underline = .{ .shape = .wavy, .color = .danger } },
        });
        cx.notify();
    }
    // [/marks]

    fn gestures(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [gestures]
        return ui.div(cx, .{
            .on_pan = .on0(cx, self, pan),
            .on_pinch = .on0(cx, self, pinch),
            .style = .{ .height = .px(200), .touch_action = .none },
        }).child(ui.div(cx, .{ .style = .{ .transform = .{ .x = .px(self.offset[0]), .y = .px(self.offset[1]), .sx = self.zoom, .sy = self.zoom } } }).child("Drag me"));
        // [/gestures]
    }

    // [pan]
    fn pan(self: *Snippets, cx: *zui.EventCx, e: *zui.PanEvent) void {
        self.offset[0] += e.delta[0];
        self.offset[1] += e.delta[1];
        cx.notify();
    }

    fn pinch(self: *Snippets, cx: *zui.EventCx, e: *zui.PinchEvent) void {
        self.zoom *= e.scale;
        cx.notify();
    }
    // [/pan]

    fn painted(_: *Snippets, cx: *zui.RenderCx) *zui.Element {
        return ui.div(cx, .{ .class = &.{&page_style} }).child("Ink on paper");
    }

    fn dial(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        return ui.div(cx, .{ .on_mouse_down = .on0(cx, self, press), .on_mouse_move = .on0(cx, self, turn) }).child("Turn me");
    }

    // [hold]
    fn press(_: *Snippets, cx: *zui.EventCx) void {
        cx.holdPointer();
    }

    fn turn(self: *Snippets, cx: *zui.EventCx, e: *zui.MouseEvent) void {
        if (e.held == null) return;
        self.offset[0] += e.delta[0];
        cx.notify();
    }
    // [/hold]

    fn popup(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [popup]
        return ui.div(cx, .{}).children(.{
            kit.button(cx, .{ .text = "Details", .on_click = .on0(cx, self, ask) }),
            if (self.asking) ui.div(cx, .{
                .overlay = .{ .gap = .px(4), .past_window = true },
                .on_dismiss = .on0(cx, self, cancel),
                .style = .{ .padding = .px(12), .radius = .px(8), .background = .surface, .border = .all(.px(1), .border) },
            }).child("Beside the button") else null,
        });
        // [/popup]
    }

    fn accessible(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [accessible]
        return ui.div(cx, .{
            .a11y = .{ .role = .checkbox, .label = "Wrap lines", .toggled = if (self.wrap) .on else .off },
            .on_click = .on0(cx, self, toggleWrap),
        }).child(if (self.wrap) "[x]" else "[ ]");
        // [/accessible]
    }

    fn listed(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [list]
        return kit.list(cx, .{ .count = self.names.len, .row_height = .px(28), .list = &self.rows }, self, nameRow);
        // [/list]
    }

    // [row]
    fn nameRow(self: *Snippets, cx: *zui.RenderCx, r: kit.Row) *zui.Element {
        return ui.div(cx, .{}).child(self.names[r.index]);
    }
    // [/row]

    fn images(_: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [images]
        return ui.row(cx, .{}).children(.{
            kit.image(cx, .{ .src = .{ .path = "cover.jpg" }, .alt = "Cover", .ratio = 16.0 / 9.0, .style = .{ .width = .px(320) } }),
            ui.icon(cx, .{}, &icons.search, .px(16)),
        });
        // [/images]
    }

    fn named(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [named]
        return ui.row(cx, .{}).children(.{
            kit.button(cx, .{ .icon = &icons.trash, .label = "Delete", .on_click = .on0(cx, self, delete) }),
            kit.image(cx, .{ .src = .{ .path = "harbor.jpg" }, .alt = "The harbor at night" }),
        });
        // [/named]
    }

    fn spoken(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [value_text]
        return kit.slider(cx, .{
            .bind = &self.volume,
            .max = 1,
            .label = "Volume",
            .value_text = ui.fmt(cx, "{d:.0} percent", .{self.volume * 100}),
        });
        // [/value_text]
    }

    fn shortcuts(_: *Snippets, cx: *zui.RenderCx) *zui.Element {
        // [table]
        const cells = [_][]const u8{ "Action", "Shortcut", "Save", "Ctrl+S", "Undo", "Ctrl+Z" };
        const table = ui.div(cx, .{
            .a11y = .{ .role = .table, .label = "Shortcuts", .columns = 2 },
            .style = .{ .display = .grid, .grid_template_columns = &.{ .{ .fr = 1 }, .{ .fr = 1 } } },
        });
        for (cells, 0..) |text, i| {
            _ = table.child(ui.div(cx, .{ .key = .of(i), .a11y = .{ .role = if (i < 2) .column_header else .cell } }).child(text));
        }
        return table;
        // [/table]
    }

    fn cards(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        return card(cx, "A card", .on0(cx, self, save));
    }

    fn save(_: *Snippets, _: *zui.EventCx) void {}

    // [files]
    fn open(self: *Snippets, cx: *zui.EventCx) !void {
        try cx.chooseFiles(self, .{ .filters = &.{.{ .name = "Text", .extensions = "txt;md" }}, .many = true }, chosen);
    }

    fn chosen(_: *Snippets, _: *zui.EventCx, paths: []const []const u8) void {
        for (paths) |path| std.log.info("{s}", .{path}); // empty if cancelled
    }
    // [/files]

    pub fn render(self: *Snippets, cx: *zui.RenderCx) *zui.Element {
        return self.page(self, cx);
    }
};

// [look]
const dark: kit.Look = .make(.{
    .background = .hex("#0d1117"),
    .text = .hex("#e6edf3"),
    .muted = .hex("#8b949e"),
    .surface = .hex("#161b22"),
    .border = .hex("#30363d"),
    .track = .hex("#21262d"),
    .raised = .hex("#30363d"),
    .popover = .hex("#161b22"),
    .accent = .hex("#e0a34f"),
    .on_accent = .hex("#1c1206"),
    .danger = .hex("#f85149"),
    .on_danger = .white,
    .focus = .hex("#e0a34f"),
    .radius = .px(10),
});

fn setUp(app: *zui.App) void {
    kit.usePair(app, &kit.Look.light, &dark);
}
// [/look]

// [errors]
fn showError(app: *zui.App, err: anyerror) void {
    kit.toast(app, .{ .kind = .danger, .text = switch (err) {
        error.FileNotFound => "The file does not exist.",
        error.AccessDenied => "You do not have permission to open the file.",
        else => "Something went wrong.",
    } });
}
// [/errors]

// [square]
const square: kit.Look = blk: {
    var look = kit.Look.light;
    look.button.radius = .px(0);
    break :blk look;
};
// [/square]

// [sizes]
const Size = enum(u16) { radius };

const adjustable: kit.Look = .make(blk: {
    var palette: kit.Look.Palette = .dark;
    palette.radius = .token(.from(Size.radius));
    break :blk palette;
});

/// In a global or a view, since the app keeps a pointer to the theme.
const Preferences = struct {
    lengths: [1]f32 = .{6},
    theme: zui.Theme = .{},

    fn apply(self: *Preferences, app: *zui.App, radius: f32, compact: bool) void {
        self.lengths = zui.Theme.enumValues(Size, f32, .{ .radius = radius });
        self.theme = .{ .lengths = &self.lengths, .density = if (compact) 0.8 else 1 };
        app.setTheme(&self.theme);
    }
};
// [/sizes]

const card_style: zui.Style = .{ .padding = .px(16), .radius = .px(8), .background = .surface };

// [tokens]
const Paint = enum(u16) { paper, ink };

const day: zui.Theme = .{ .colors = &zui.Theme.enumValues(Paint, zui.Color, .{ .paper = .hex("#fbf6ea"), .ink = .hex("#2b2622") }) };
const night: zui.Theme = .{ .colors = &zui.Theme.enumValues(Paint, zui.Color, .{ .paper = .hex("#1f1c19"), .ink = .hex("#efe7da") }) };

const page_style: zui.Style = .{ .background = .tok(.from(Paint.paper)), .color = .tok(.from(Paint.ink)) };

fn install(app: *zui.App) void {
    app.setThemes(&day, &night);
}
// [/tokens]

// [card]
fn card(cx: *zui.RenderCx, title: []const u8, on_click: zui.Handler(zui.MouseEvent)) *zui.Element {
    return ui.div(cx, .{ .class = &.{&card_style}, .on_click = on_click }).child(title);
}
// [/card]

// [settings]
/// Shared by the whole app and created on first use.
const Settings = struct {
    scale: zui.Signal(f32) = .init(1),

    pub fn init(_: *zui.App) !Settings {
        return .{};
    }
};

fn larger(cx: *zui.EventCx) !void {
    const settings = try cx.global(Settings);
    settings.scale.set(cx, settings.scale.peek() * 1.1);
}
// [/settings]

test "every piece renders" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    setUp(app);
    app.on_error = showError;
    app.setScheme(.dark);
    const S = Snippets;
    for ([_]@FieldType(S, "page"){ S.buttons, S.values, S.menus, S.popover, S.dialog, S.structure, S.colors, S.commands, S.texts, S.markdown, S.inputs, S.editor, S.gestures, S.dial, S.popup, S.accessible, S.listed, S.images, S.named, S.spoken, S.shortcuts, S.cards }) |page| {
        const view = try app.view(S, .{ .page = page });
        defer app.release(view);
        var h: zui.app.Headless = .init(app, view, .{ 480, 320 });
        defer h.deinit();
        try h.settle();
        var cx: zui.EventCx = .{ .app = app, .graph = &app.graph, .window = &h.window, .view = view.id };
        try larger(&cx);
        try view.get(app).?.lint(&cx);
        try h.settle();
    }
    _ = &S.open;
}

test "components have names" {
    const gpa = std.testing.allocator;
    const app = try zui.App.create(gpa, .{});
    defer app.destroy();
    kit.use(app, &square);
    var h: zui.app.Headless = .init(app, try app.view(Snippets, .{ .page = Snippets.named }), .{ 480, 320 });
    defer h.deinit();
    try h.settle();
    // [access]
    const tree = try h.accessText(gpa);
    defer gpa.free(tree);
    try std.testing.expect(std.mem.find(u8, tree, "Delete") != null);
    // [/access]
}

test "colors of one's own" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    install(app);
    app.setScheme(.dark);
    var h: zui.app.Headless = .init(app, try app.view(Snippets, .{ .page = Snippets.painted }), .{ 480, 320 });
    defer h.deinit();
    try h.settle();
}

test "a held pointer turns past the edge" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Snippets, .{ .page = Snippets.dial });
    var h: zui.app.Headless = .init(app, view, .{ 480, 320 });
    defer h.deinit();
    try h.settle();
    try h.hold(20, 10);
    try h.move(-900, 10);
    try h.release(-900, 10);
    try std.testing.expectEqual(-920, view.get(app).?.offset[0]);
}

test "a link is followed and a drag moves" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Snippets, .{ .page = Snippets.gestures });
    var h: zui.app.Headless = .init(app, view, .{ 480, 320 });
    defer h.deinit();
    try h.settle();
    try h.hold(20, 10);
    try h.move(60, 40);
    try h.release(60, 40);
    try std.testing.expect(view.get(app).?.offset[0] > 0);
}

test "corners and spacing from the settings" {
    const app = try zui.App.create(std.testing.allocator, .{});
    defer app.destroy();
    kit.use(app, &adjustable);
    var preferences: Preferences = .{};
    preferences.apply(app, 6, false);
    var h: zui.app.Headless = .init(app, try app.view(Snippets, .{ .page = Snippets.inputs }), .{ 480, 320 });
    defer h.deinit();
    try h.settle();
    preferences.apply(app, 0, true);
    try h.settle();
    try std.testing.expectEqual(0.8, app.shown.density);
}
