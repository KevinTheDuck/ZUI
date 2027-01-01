//! Components at work together, in windows driven by the pointer and keys.

const std = @import("std");
const App = @import("app").App;
const Signal = @import("reactive").Signal;
const kit = @import("root.zig");

const Look = kit.Look;
const state = kit.state;
const Change = kit.Change;
const fuzzy = kit.fuzzy;
const button = kit.button;
const checkbox = kit.checkbox;
const toggleSwitch = kit.toggleSwitch;
const radioGroup = kit.radioGroup;
const segmented = kit.segmented;
const menuButton = kit.menuButton;
const contextMenu = kit.contextMenu;
const select = kit.select;
const tooltip = kit.tooltip;
const modal = kit.modal;
const actions = kit.actions;
const toast = kit.toast;
const toaster = kit.toaster;
const Command = kit.Command;
const CommandRun = kit.CommandRun;
const commandPalette = kit.commandPalette;
const textField = kit.textField;
const slider = kit.slider;
const Tab = kit.Tab;
const tabs = kit.tabs;
const splitPane = kit.splitPane;
const scrollView = kit.scrollView;
const List = kit.List;
const Row = kit.Row;
const ListEvent = kit.ListEvent;
const list = kit.list;
const image = kit.image;
const avatar = kit.avatar;
const MarkdownLink = kit.MarkdownLink;
const markdown = kit.markdown;
const svgView = kit.svgView;
const use = kit.use;

test "kit controls: bind, signal and on_change; Space toggles; arrows pick in a segmented control" {
    const testing = std.testing;
    const app_mod = @import("app");
    const ui = @import("element").ui;
    const Range = enum { day, week, month };
    const Prefs = struct {
        wrap: bool = false,
        sound: Signal(bool) = .init(true),
        range: Range = .week,
        size: u8 = 1,
        saved: u32 = 0,
        last: ?bool = null,

        fn save(self: *@This()) void {
            self.saved += 1;
        }
        fn heard(self: *@This(), e: *Change(bool)) void {
            self.last = e.value;
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *@import("element").Element {
            return ui.div(cx, .{ .style = .{ .display = .flex, .flex_direction = .column, .gap = .px(4) } }).children(.{
                button(cx, .{ .text = "Save", .variant = .primary, .on_click = .on0(cx, self, save) }),
                checkbox(cx, .{ .text = "Wrap", .bind = &self.wrap, .on_change = .on(cx, self, heard, .{}) }),
                toggleSwitch(cx, .{ .text = "Sound", .signal = &self.sound }),
                segmented(cx, Range, .{ .bind = &self.range, .label = "Range" }),
                radioGroup(cx, u8, .{ .value = self.size, .options = &.{ .{ .value = 0, .text = "S" }, .{ .value = 1, .text = "M" } } }),
            });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Prefs, .{});
    const p = v.get(app).?;
    var h: app_mod.Headless = .init(app, v, .{ 400, 300 });
    defer h.deinit();
    try h.settle();

    try h.press("tab enter");
    try testing.expectEqual(@as(u32, 1), p.saved);
    try h.press("tab space");
    try testing.expect(p.wrap);
    try testing.expectEqual(@as(?bool, true), p.last);
    try h.press("tab space");
    try testing.expect(!p.sound.peek());
    // Tab lands on the picked segment; arrows pick the next.
    try h.press("tab right");
    try testing.expectEqual(Range.month, p.range);
    try h.press("left left");
    try testing.expectEqual(Range.day, p.range);

    const dump = try h.dumpAlloc(testing.allocator);
    defer testing.allocator.free(dump);
    try testing.expect(std.mem.indexOf(u8, dump, "[checkbox on]") != null);
    try testing.expect(std.mem.indexOf(u8, dump, "[toggle_switch off]") != null);
    try testing.expect(std.mem.indexOf(u8, dump, "[radio_group \"Range\"]") != null);

    // A click on the text toggles it too: the line after the checkbox's is its box, then its
    // text, at "x y wxh".
    const at = std.mem.indexOf(u8, dump, "text \"Wrap\" ").? + "text \"Wrap\" ".len;
    var it = std.mem.tokenizeScalar(u8, dump[at..], ' ');
    const x = try std.fmt.parseFloat(f32, it.next().?);
    const y = try std.fmt.parseFloat(f32, it.next().?);
    try h.click(x + 4, y + 4);
    try testing.expect(!p.wrap);
    try testing.expectEqual(@as(?bool, false), p.last);

    // Another look, for every component.
    use(app, &Look.light);
    try h.settle();
    try testing.expect((try app.global(@import("theme.zig").Installed)).light.peek() == &Look.light);
}

test "an option has its description on a second line, and is still told apart by its text" {
    const testing = std.testing;
    const app_mod = @import("app");
    const ui = @import("element").ui;
    const Element = @import("element").Element;
    const Plan = enum { solo, team };
    const Doc = struct {
        plan: Plan = .solo,
        described: bool = false,

        pub fn render(self: *@This(), cx: *App.RenderCx) *Element {
            const options: []const kit.Option(Plan) = if (self.described)
                &.{ .{ .value = .solo, .text = "Solo", .description = "For yourself" }, .{ .value = .team, .text = "Team", .description = "Shared with others" } }
            else
                &.{ .{ .value = .solo, .text = "Solo" }, .{ .value = .team, .text = "Team" } };
            return ui.div(cx, .{ .style = .{ .display = .flex, .gap = .px(8), .align_items = .start } }).children(.{
                select(cx, Plan, .{ .placeholder = "Plan", .bind = &self.plan, .options = options }),
                radioGroup(cx, Plan, .{ .bind = &self.plan, .options = options }),
            });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Doc, .{});
    const d = v.get(app).?;
    var h: app_mod.Headless = .init(app, v, .{ 600, 400 });
    defer h.deinit();
    var heights: [2][2]f32 = undefined;
    for (&heights, [_]bool{ false, true }) |*to, described| {
        d.described = described;
        v.notify(app);
        try h.settle();
        try h.clickOn(.combo_box, "Plan");
        for (to, [_]@import("element").A11y.Role{ .option, .radio }) |*tall, role| {
            const node = (try h.access()).find(role, "Team") orelse return error.NotThere;
            tall.* = node.bounds.h;
            try testing.expectEqualStrings(if (described) "Shared with others" else "", node.description);
        }
        try h.press("down enter");
        try testing.expectEqual(.team, d.plan);
        d.plan = .solo;
    }
    for (heights[0], heights[1]) |plain, tall| try testing.expect(tall > plain + 10);
}

test "menus and selects: open by keys, move, pick, submenus, Escape and focus back" {
    const testing = std.testing;
    const app_mod = @import("app");
    const ui = @import("element").ui;
    const Element = @import("element").Element;
    const Theme = enum { system, light, dark };
    const Doc = struct {
        theme: Theme = .system,
        picked: []const u8 = "",
        wrap: bool = false,
        after: u32 = 0,

        fn pick(self: *@This(), name: []const u8) void {
            self.picked = name;
        }
        fn toggleWrap(self: *@This(), cx: *App.EventCx) void {
            self.wrap = !self.wrap;
            cx.notify();
        }
        fn last(self: *@This()) void {
            self.after += 1;
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *Element {
            return ui.div(cx, .{ .style = .{ .display = .flex, .gap = .px(8), .align_items = .start } }).children(.{
                menuButton(cx, .{ .button = .{ .text = "Edit" }, .items = &.{
                    .{ .text = "Undo", .shortcut = "Ctrl+Z", .on_click = .on(cx, self, pick, .{"undo"}) },
                    .separator,
                    .{ .text = "Wrap", .checked = self.wrap, .on_click = .on0(cx, self, toggleWrap) },
                    .{ .text = "Gone", .disabled = true },
                    .{ .text = "Sort", .submenu = &.{
                        .{ .text = "By name", .on_click = .on(cx, self, pick, .{"name"}) },
                        .{ .text = "By size", .on_click = .on(cx, self, pick, .{"size"}) },
                    } },
                } }),
                select(cx, Theme, .{ .bind = &self.theme, .label = "Theme" }),
                button(cx, .{ .text = "After", .on_click = .on0(cx, self, last) }),
                contextMenu(cx, .{ .style = .{ .width = .px(100), .height = .px(40) }, .items = &.{
                    .{ .text = "Open", .on_click = .on(cx, self, pick, .{"open"}) },
                } }),
            });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Doc, .{});
    const d = v.get(app).?;
    var h: app_mod.Headless = .init(app, v, .{ 600, 400 });
    defer h.deinit();
    try h.settle();

    // Enter opens with focus on the first item; Down skips the separator; Enter on a
    // checkable item runs it and closes, with focus back on the button.
    try h.press("tab enter down enter");
    try testing.expect(d.wrap);
    try h.press("enter");
    var dump = try h.dumpAlloc(testing.allocator);
    try testing.expect(std.mem.indexOf(u8, dump, "[menu_item_checkbox on]") != null);
    testing.allocator.free(dump);
    // Up from the closed button opens at the last item, the submenu's; Right opens it, Left
    // comes back, Right again and Enter picks.
    try h.press("escape up right left right down enter");
    try testing.expectEqualStrings("size", d.picked);
    dump = try h.dumpAlloc(testing.allocator);
    try testing.expect(std.mem.indexOf(u8, dump, "[menu]") == null);
    testing.allocator.free(dump);

    // Escape closes a menu with focus back on its button: Tab goes on to the select.
    try h.press("down escape tab enter");
    dump = try h.dumpAlloc(testing.allocator);
    try testing.expect(std.mem.indexOf(u8, dump, "[list_box \"Theme\"]") != null);
    testing.allocator.free(dump);
    try h.press("down down enter");
    try testing.expectEqual(Theme.dark, d.theme);
    // It opens on the picked option; Home goes to the first.
    try h.press("space home enter");
    try testing.expectEqual(Theme.system, d.theme);
    try h.press("tab enter");
    try testing.expectEqual(@as(u32, 1), d.after);

    // The mouse: a right-click opens the context menu there, a click picks.
    dump = try h.dumpAlloc(testing.allocator);
    const region = std.mem.lastIndexOf(u8, dump, "\n  div ").? + "\n  div ".len;
    var it = std.mem.tokenizeScalar(u8, dump[region..], ' ');
    const x = try std.fmt.parseFloat(f32, it.next().?);
    const y = try std.fmt.parseFloat(f32, it.next().?);
    testing.allocator.free(dump);
    try h.rightClick(x + 10, y + 10);
    dump = try h.dumpAlloc(testing.allocator);
    const open_at = std.mem.indexOf(u8, dump, "[menu_item] ").? + "[menu_item] ".len;
    it = std.mem.tokenizeScalar(u8, dump[open_at..], ' ');
    const ix = try std.fmt.parseFloat(f32, it.next().?);
    const iy = try std.fmt.parseFloat(f32, it.next().?);
    testing.allocator.free(dump);
    try testing.expect(ix >= x + 10 and iy >= y + 10);
    try h.click(ix + 4, iy + 4);
    try testing.expectEqualStrings("open", d.picked);
    // A press outside closes a menu and leaves focus where the press puts it.
    try h.rightClick(x + 10, y + 10);
    try h.click(590, 390);
    dump = try h.dumpAlloc(testing.allocator);
    defer testing.allocator.free(dump);
    try testing.expect(std.mem.indexOf(u8, dump, "[menu]") == null);
}

test "a press on a confirmation's backdrop closes it and leaves the dialog under it open" {
    const testing = std.testing;
    const app_mod = @import("app");
    const ui = @import("element").ui;
    const Element = @import("element").Element;
    const Page = struct {
        dialog: bool = true,
        confirm: bool = true,

        fn closeDialog(self: *@This(), cx: *App.EventCx) void {
            self.dialog = false;
            cx.notify();
        }
        fn closeConfirm(self: *@This(), cx: *App.EventCx) void {
            self.confirm = false;
            cx.notify();
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *Element {
            return ui.div(cx, .{ .style = .{ .height = .pct(100) } }).children(.{
                if (self.dialog) modal(cx, .{ .key = .of("dialog"), .title = "Set up", .on_close = .on0(cx, self, closeDialog) }, .{"Everything it needs."}) else null,
                if (self.confirm) modal(cx, .{ .key = .of("confirm"), .title = "Free space?", .size = .sm, .on_close = .on0(cx, self, closeConfirm) }, .{"Frees it."}) else null,
            });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Page, .{});
    const p = v.get(app).?;
    var h: app_mod.Headless = .init(app, v, .{ 800, 500 });
    defer h.deinit();
    try h.settle();
    // The window's corner is backdrop of both: the confirmation is on top.
    try h.click(5, 5);
    try testing.expect(!p.confirm);
    try testing.expect(p.dialog);
    try h.click(5, 5);
    try testing.expect(!p.dialog);
}

test "tooltips, modals and toasts: delays, focus trap and return, Escape, expiry" {
    const testing = std.testing;
    const app_mod = @import("app");
    const ui = @import("element").ui;
    const Element = @import("element").Element;
    const Page = struct {
        confirming: bool = false,
        closed: u32 = 0,
        undone: u32 = 0,

        fn open(self: *@This(), cx: *App.EventCx) void {
            self.confirming = true;
            cx.notify();
        }
        fn close(self: *@This(), cx: *App.EventCx) void {
            self.confirming = false;
            self.closed += 1;
            cx.notify();
        }
        fn save(_: *@This(), cx: *App.EventCx) void {
            toast(cx, .{ .text = "Saved", .kind = .success, .ms = 1000 });
        }
        fn undo(self: *@This(), cx: *App.EventCx) void {
            self.undone += 1;
            cx.notify();
        }
        fn trash(self: *@This(), cx: *App.EventCx) void {
            toast(cx, .{ .text = "Moved to trash", .ms = 0, .action = .{ .text = "Undo", .on_click = .on0(cx, self, undo) } });
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *Element {
            return ui.div(cx, .{ .style = .{ .display = .flex, .gap = .px(8), .height = .pct(100), .align_items = .start } }).children(.{
                tooltip(cx, .{ .text = "Delete everything" }, button(cx, .{ .text = "Delete", .focus = .of("delete"), .on_click = .on0(cx, self, open) })),
                button(cx, .{ .text = "Save", .on_click = .on0(cx, self, save) }),
                button(cx, .{ .text = "Trash", .on_click = .on0(cx, self, trash) }),
                if (self.confirming) modal(cx, .{ .title = "Delete?", .on_close = .on0(cx, self, close) }, .{
                    "This cannot be undone.",
                    actions(cx, .{
                        button(cx, .{ .text = "Cancel", .on_click = .on0(cx, self, close) }),
                        button(cx, .{ .text = "Delete", .variant = .danger, .on_click = .on0(cx, self, close) }),
                    }),
                }) else null,
                toaster(cx, .{}),
            });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Page, .{});
    const p = v.get(app).?;
    var h: app_mod.Headless = .init(app, v, .{ 800, 500 });
    defer h.deinit();
    try h.settle();

    const has = struct {
        fn f(hh: *app_mod.Headless, what: []const u8) !bool {
            const dump = try hh.dumpAlloc(testing.allocator);
            defer testing.allocator.free(dump);
            return std.mem.indexOf(u8, dump, what) != null;
        }
    }.f;

    // The pointer resting shows the tooltip after its delay; leaving hides it, and the next
    // shows at once.
    try h.move(20, 16);
    try testing.expect(!try has(&h, "[tooltip]"));
    try h.advance(700);
    try testing.expect(try has(&h, "[tooltip]"));
    try h.move(400, 300);
    try testing.expect(!try has(&h, "[tooltip]"));
    try h.move(20, 16);
    try testing.expect(try has(&h, "[tooltip]"));
    try h.move(400, 300);
    try h.advance(1000);
    // Keyboard focus shows it at once; Escape hides it.
    try h.press("tab");
    try testing.expect(try has(&h, "[tooltip]"));
    try h.press("escape");
    try testing.expect(!try has(&h, "[tooltip]"));

    // Enter opens the modal with focus in it; Tab stays in it, wrapping; Escape closes it
    // and focus is back on Delete.
    try h.press("enter");
    try testing.expect(try has(&h, "[dialog \"Delete?\"]"));
    try testing.expect(!try has(&h, "[tooltip]"));
    try h.press("tab tab tab tab");
    try h.press("escape");
    try testing.expectEqual(@as(u32, 1), p.closed);
    try testing.expect(!try has(&h, "[dialog"));
    try h.press("enter");
    try testing.expect(p.confirming);
    // Tab: the close button, Cancel, then Delete closes it.
    try h.press("tab tab tab enter");
    try testing.expectEqual(@as(u32, 2), p.closed);
    // A press on the backdrop closes it; one on the dialog does not.
    try h.press("enter");
    try h.click(400, 250);
    try testing.expect(p.confirming);
    try h.click(5, 495);
    try testing.expectEqual(@as(u32, 3), p.closed);

    // Toasts show, close when their time is up, and run their action.
    try h.press("tab enter");
    try testing.expect(try has(&h, "[status]"));
    try h.advance(1100);
    try testing.expect(!try has(&h, "[status]"));
    try h.press("tab enter");
    try h.advance(5000);
    try testing.expect(try has(&h, "[status]"));
    const ts = try app.global(@import("toast.zig").Toasts);
    try testing.expectEqual(@as(usize, 1), ts.items.items.len);
}

test "command palette: shortcuts and commands from where focus was, fuzzy filter, recent first, run, Escape" {
    const testing = std.testing;
    const app_mod = @import("app");
    const element = @import("element");
    const ui = element.ui;
    const Save = struct {};
    const Bold = struct {};
    const Missing = struct {};
    const Open = struct {};
    const Page = struct {
        palette: bool = false,
        saved: u32 = 0,
        bolded: u32 = 0,
        dark: u32 = 0,
        closed: ?element.DismissEvent.Reason = null,

        const commands = [_]Command{
            .{ .text = "Save file", .group = "File", .action = .of(Save{}) },
            .{ .text = "Toggle bold", .group = "Format", .action = .of(Bold{}) },
            .{ .text = "Missing", .action = .of(Missing{}) },
            .{ .text = "Dark theme", .keywords = "appearance", .shortcut = "F9" },
        };

        fn open(self: *@This(), cx: *App.EventCx, _: *const Open) void {
            self.palette = true;
            cx.notify();
        }
        fn save(self: *@This(), _: *const Save) void {
            self.saved += 1;
        }
        fn bold(self: *@This(), _: *const Bold) void {
            self.bolded += 1;
        }
        fn darken(self: *@This(), _: *CommandRun) void {
            self.dark += 1;
        }
        fn close(self: *@This(), cx: *App.EventCx, e: *element.DismissEvent) void {
            self.palette = false;
            self.closed = e.reason;
            cx.notify();
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            var cmds = commands;
            cmds[3].on_run = .on(cx, self, darken, .{});
            return ui.div(cx, .{
                .style = .{ .display = .flex, .height = .pct(100), .align_items = .start },
                .key_context = "Page",
                .actions = &.{ .on0(cx, self, open), .on0(cx, self, save) },
            }).children(.{
                ui.div(cx, .{ .key_context = "Doc", .actions = &.{.on0(cx, self, bold)} }).child(button(cx, .{ .text = "Doc", .focus = .of("doc") })),
                button(cx, .{ .text = "Other", .focus = .of("other") }),
                if (self.palette) commandPalette(cx, .{ .commands = &cmds, .on_close = .on(cx, self, close, .{}) }) else null,
            });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    try app.keymap.bind("primary-shift-p", .of(Open{}), "");
    try app.keymap.bind("primary-s", .of(Save{}), "");
    try app.keymap.bind("primary-b", .of(Bold{}), "Doc");
    const v = try app.view(Page, .{});
    const p = v.get(app).?;
    var h: app_mod.Headless = .init(app, v, .{ 800, 500 });
    defer h.deinit();
    try h.settle();

    const dump = struct {
        fn f(hh: *app_mod.Headless) ![]u8 {
            return hh.dumpAlloc(testing.allocator);
        }
    }.f;
    const has = struct {
        fn f(hh: *app_mod.Headless, what: []const u8) !bool {
            const d = try hh.dumpAlloc(testing.allocator);
            defer testing.allocator.free(d);
            return std.mem.indexOf(u8, d, what) != null;
        }
    }.f;
    const mac = @import("builtin").os.tag == .macos;

    // Opened from the Doc button: Bold is there with its shortcut, Missing is not.
    try h.press("tab primary-shift-p");
    try testing.expect(p.palette);
    try testing.expect(try has(&h, "[dialog \"Command palette\"]"));
    try testing.expect(try has(&h, "[option \"Toggle bold\""));
    try testing.expect(!try has(&h, "Missing"));
    try testing.expect(try has(&h, if (mac) "\"⌘B\"" else "\"Ctrl+B\""));
    try testing.expect(try has(&h, "\"F9\""));

    // The query narrows it; Enter runs the lit one from the Doc button, which handles Bold.
    try h.textInput("tgbld");
    try testing.expect(!try has(&h, "[option \"Save file\""));
    try testing.expect(try has(&h, "[option \"Toggle bold\" active]"));
    try h.press("enter");
    try testing.expectEqual(@as(u32, 1), p.bolded);
    try testing.expectEqual(element.DismissEvent.Reason.done, p.closed.?);
    try testing.expect(!try has(&h, "[dialog"));
    try testing.expectEqual(@import("element").Element.Key.of("doc"), h.window.input.focused);

    // Bold was run last, so it leads; keywords find a command, arrows wrap, and its handler runs.
    try h.press("primary-shift-p");
    {
        const d = try dump(&h);
        defer testing.allocator.free(d);
        try testing.expect(std.mem.indexOf(u8, d, "Toggle bold").? < std.mem.indexOf(u8, d, "Save file").?);
    }
    try h.textInput("appear");
    try testing.expect(try has(&h, "[option \"Dark theme\" active]"));
    try testing.expect(!try has(&h, "[option \"Toggle bold\""));
    try h.press("down up enter");
    try testing.expectEqual(@as(u32, 1), p.dark);

    // Nothing matches; Escape closes it with focus back where it was.
    try h.press("primary-shift-p");
    try h.textInput("zzzz");
    try testing.expect(try has(&h, "No matching commands"));
    try h.press("escape");
    try testing.expectEqual(element.DismissEvent.Reason.escape, p.closed.?);
    try testing.expectEqual(@import("element").Element.Key.of("doc"), h.window.input.focused);

    // From the other button, Bold is not offered: nothing there handles it.
    try h.press("tab primary-shift-p");
    try testing.expect(!try has(&h, "Toggle bold"));
    try testing.expect(try has(&h, "[option \"Save file\""));
}

test "text fields and sliders: label focus, clear, error, focus within; press, drag, keys, steps" {
    const testing = std.testing;
    const app_mod = @import("app");
    const element = @import("element");
    const ui = element.ui;
    const core = @import("core");
    const Form = struct {
        name: @import("text").Field = .{},
        changes: u32 = 0,
        last: [16]u8 = undefined,
        last_len: usize = 0,
        volume: f32 = 50,
        zoom: Signal(f32) = .init(100),

        fn changed(self: *@This(), e: *element.ChangeEvent) void {
            self.changes += 1;
            @memcpy(self.last[0..e.text.len], e.text);
            self.last_len = e.text.len;
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            return ui.div(cx, .{ .style = .{ .display = .flex, .flex_direction = .column, .gap = .px(10), .padding = .px(10) } }).children(.{
                textField(cx, .{
                    .label = "Name",
                    .clearable = true,
                    .error_text = if (self.name.text().len > 4) "Too long" else null,
                    .focus = .of("name"),
                    .on_change = .on(cx, self, changed, .{}),
                    .style = .{ .width = .px(300) },
                }, &self.name),
                slider(cx, .{ .bind = &self.volume, .label = "Volume", .focus = .of("volume") }),
                slider(cx, .{ .signal = &self.zoom, .min = 50, .max = 200, .step = 25, .label = "Zoom", .focus = .of("zoom") }),
            });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Form, .{});
    const form = v.get(app).?;
    defer form.name.deinit(testing.allocator);
    var h: app_mod.Headless = .init(app, v, .{ 400, 300 });
    defer h.deinit();
    try h.settle();

    const has = struct {
        fn f(hh: *app_mod.Headless, what: []const u8) !bool {
            const d = try hh.dumpAlloc(testing.allocator);
            defer testing.allocator.free(d);
            return std.mem.indexOf(u8, d, what) != null;
        }
    }.f;
    const boxOf = struct {
        fn f(hh: *app_mod.Headless) *const element.Element {
            const hits = hh.window.frame.hits.items;
            for (hits) |x| if (x.el.kind == .input) return hits[x.parent].el;
            unreachable;
        }
    }.f;

    // A click on the label puts focus in the input; the box shows it, as :focus-within.
    try testing.expect(!try has(&h, "\"Clear\""));
    const idle = boxOf(&h).computed.border_color.top;
    try h.click(20, 16);
    try testing.expectEqual(element.Element.Key.of("name"), h.window.input.focused);
    try h.advance(300);
    try testing.expectEqual(core.Color.hex("#2f63d1"), boxOf(&h).computed.border_color.top);
    try testing.expect(!std.meta.eql(idle, boxOf(&h).computed.border_color.top));

    // Typing shows the clear button; too much text marks an error under the box.
    try h.textInput("Ada");
    try testing.expect(try has(&h, "[button \"Clear\"]"));
    try testing.expect(!try has(&h, "Too long"));
    try h.textInput(" Lovelace");
    try testing.expect(try has(&h, "Too long"));
    try testing.expect(try has(&h, "[text_input \"Name\""));
    // Clearing empties it, tells on_change, and keeps focus in it.
    const before = form.changes;
    const clear = blk: {
        for (h.window.frame.hits.items) |x| if (x.el.a11y) |a| if (a.label) |lab| if (std.mem.eql(u8, lab, "Clear")) break :blk x.bounds;
        unreachable;
    };
    try h.click(clear.x + clear.w / 2, clear.y + clear.h / 2);
    try testing.expectEqualStrings("", form.name.text());
    try testing.expectEqual(before + 1, form.changes);
    try testing.expectEqual(@as(usize, 0), form.last_len);
    try testing.expectEqual(element.Element.Key.of("name"), h.window.input.focused);
    try testing.expect(!try has(&h, "\"Clear\""));

    // A press on a slider's track sets it there and focuses its thumb; dragging follows the
    // pointer past the end, where it stops at the max.
    const track = blk: {
        for (h.window.frame.hits.items) |x| if (x.el.a11y) |a| if (a.role == .slider) break :blk h.window.frame.hits.items[x.parent].bounds;
        unreachable;
    };
    const y = track.y + track.h / 2;
    try h.pointer(track.x + 8, y, 1, .{}, .{ track.x + 8, y });
    try testing.expectEqual(@as(f32, 0), form.volume);
    try testing.expectEqual(element.Element.Key.of("volume"), h.window.input.focused);
    try h.pointer(track.x + 8 + (track.w - 16) / 4, y, 1, .{}, .{ track.x + track.w + 50, y });
    try testing.expectEqual(@as(f32, 100), form.volume);
    // Keys step a hundredth, Page Down a tenth, Home and End go to the ends.
    try h.press("left left");
    try testing.expectApproxEqAbs(@as(f32, 98), form.volume, 1e-3);
    try h.press("pagedown");
    try testing.expectApproxEqAbs(@as(f32, 88), form.volume, 1e-3);
    try h.press("home");
    try testing.expectEqual(@as(f32, 0), form.volume);
    // A moving pointer with no button held changes nothing.
    try h.move(track.x + track.w / 2, y);
    try testing.expectEqual(@as(f32, 0), form.volume);

    // With a step, values snap: 50, 75, ... 200, and keys move by it.
    try h.press("tab");
    try testing.expectEqual(element.Element.Key.of("zoom"), h.window.input.focused);
    try h.press("right");
    try testing.expectEqual(@as(f32, 125), form.zoom.peek());
    try h.press("end left left");
    try testing.expectEqual(@as(f32, 150), form.zoom.peek());
    try testing.expect(try has(&h, "[slider \"Zoom\""));
}

test "tabs and split panes: pick, arrows, close, panel; drag, keys, limits, group hover" {
    const testing = std.testing;
    const app_mod = @import("app");
    const element = @import("element");
    const ui = element.ui;
    const Section = enum { general, advanced, about };
    const Page = struct {
        section: Section = .general,
        open: [3]bool = .{ true, true, true },
        closed: ?Section = null,
        sidebar: f32 = 200,

        fn close(self: *@This(), cx: *App.EventCx, e: *Change(Section)) void {
            self.open[@backingInt(e.value)] = false;
            self.closed = e.value;
            if (self.section == e.value) for (std.enums.values(Section)) |s| if (self.open[@backingInt(s)]) {
                self.section = s;
                break;
            };
            cx.notify();
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            var open: [3]Tab(Section) = undefined;
            var n: usize = 0;
            for (std.enums.values(Section)) |s| if (self.open[@backingInt(s)]) {
                open[n] = .{ .value = s, .text = @tagName(s) };
                n += 1;
            };
            return splitPane(cx, .{ .bind = &self.sidebar, .min = .px(100), .max = .px(300), .min_end = .px(200), .label = "Sidebar", .style = .{ .height = .pct(100) } }, ui.text(cx, .{}, "side"), tabs(cx, Section, .{
                .bind = &self.section,
                .label = "Settings",
                .tabs = open[0..n],
                .on_close = .on(cx, self, close, .{}),
            }, switch (self.section) {
                .general => ui.text(cx, .{}, "General panel"),
                .advanced => ui.text(cx, .{}, "Advanced panel"),
                .about => ui.text(cx, .{}, "About panel"),
            }));
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Page, .{});
    const p = v.get(app).?;
    var h: app_mod.Headless = .init(app, v, .{ 800, 400 });
    defer h.deinit();
    try h.settle();

    const has = struct {
        fn f(hh: *app_mod.Headless, what: []const u8) !bool {
            const d = try hh.dumpAlloc(testing.allocator);
            defer testing.allocator.free(d);
            return std.mem.indexOf(u8, d, what) != null;
        }
    }.f;
    const find = struct {
        fn f(hh: *app_mod.Headless, role: element.A11y.Role, label: []const u8) @import("scene").Bounds {
            for (hh.window.frame.hits.items) |x| if (x.el.a11y) |a| if (a.role == role) if (a.label) |lab| if (std.mem.eql(u8, lab, label)) return x.bounds;
            unreachable;
        }
    }.f;

    // A click picks a tab and shows its panel; arrows pick on along the row, wrapping.
    try testing.expect(try has(&h, "General panel"));
    try testing.expect(try has(&h, "[tab_panel \"general\"]"));
    const adv = find(&h, .tab, "advanced");
    try h.click(adv.x + 10, adv.y + adv.h / 2);
    try testing.expectEqual(Section.advanced, p.section);
    try testing.expect(try has(&h, "Advanced panel"));
    try h.press("right");
    try testing.expectEqual(Section.about, p.section);
    try h.press("right");
    try testing.expectEqual(Section.general, p.section);

    // The close button is hidden until the pointer is on its tab, as group hover has it.
    const closeOf = struct {
        fn f(hh: *app_mod.Headless, tab: @import("scene").Bounds) *const element.Element {
            for (hh.window.frame.hits.items) |x| if (x.el.a11y) |a| if (a.role == .button and x.bounds.x > tab.x and x.bounds.x < tab.x + tab.w) return x.el;
            unreachable;
        }
    }.f;
    const about = find(&h, .tab, "about");
    try testing.expectEqual(@as(f32, 0), closeOf(&h, about).computed.opacity);
    try h.move(about.x + 10, about.y + about.h / 2);
    try testing.expectEqual(@as(f32, 1), closeOf(&h, about).computed.opacity);
    // Its button closes it without picking it; Delete closes the focused one; so does a
    // middle click.
    for (h.window.frame.hits.items) |hit| if (hit.el.a11y) |a| if (a.role == .button and hit.bounds.x > about.x and hit.bounds.x < about.x + about.w) {
        try h.click(hit.bounds.x + hit.bounds.w / 2, hit.bounds.y + hit.bounds.h / 2);
        break;
    };
    try testing.expectEqual(Section.about, p.closed.?);
    try testing.expectEqual(Section.general, p.section);
    try testing.expect(!try has(&h, "\"about\""));
    // A middle click closes a tab, leaving focus on the picked one.
    p.open[2] = true;
    v.notify(app);
    try h.settle();
    const ab = find(&h, .tab, "about");
    const mid: @import("core").event.Button = .{ .window = 0, .x = ab.x + 10, .y = ab.y + 5, .button = .middle, .clicks = 1, .mods = .{} };
    _ = try h.window.handle(.{ .mouse_down = mid }, 0);
    _ = try h.window.handle(.{ .mouse_up = mid }, 0);
    try h.settle();
    try testing.expectEqual(Section.about, p.closed.?);
    // Delete closes the focused tab; the app picks another and focus goes to it, so Delete
    // goes on closing.
    try h.press("delete");
    try testing.expectEqual(Section.general, p.closed.?);
    try testing.expectEqual(Section.advanced, p.section);
    try h.press("delete");
    try testing.expectEqual(Section.advanced, p.closed.?);
    try testing.expect(!try has(&h, "[tab "));

    // Dragging the divider resizes the first pane, within its limits and the second's least.
    const div = find(&h, .separator, "Sidebar");
    try testing.expectEqual(@as(f32, 200), div.x);
    try h.pointer(div.x + 2, 50, 1, .{}, .{ 260, 50 });
    try testing.expectApproxEqAbs(@as(f32, 258), p.sidebar, 1);
    try h.pointer(258 + 1, 50, 1, .{}, .{ 20, 50 });
    try testing.expectEqual(@as(f32, 100), p.sidebar);
    try h.pointer(101, 50, 1, .{}, .{ 790, 50 });
    try testing.expectEqual(@as(f32, 300), p.sidebar);
    try testing.expectEqual(@as(f32, 300), find(&h, .separator, "Sidebar").x);
    // Keys move it from where focus is, on the divider.
    try h.press("left left");
    try testing.expectEqual(@as(f32, 268), p.sidebar);
    try h.press("home");
    try testing.expectEqual(@as(f32, 100), p.sidebar);
    // A move with no button held does not drag.
    try h.move(400, 50);
    try testing.expectEqual(@as(f32, 100), p.sidebar);
}

test "scroll views: overlay bars that fade when idle, presses through hidden bars, sticking to the end" {
    const testing = std.testing;
    const app_mod = @import("app");
    const element = @import("element");
    const ui = element.ui;
    const Log = struct {
        lines: usize = 20,
        clicked: usize = 99,
        list: element.Scroll = .{},
        stick: bool = false,

        fn hit(self: *@This(), cx: *App.EventCx, i: usize) void {
            self.clicked = i;
            cx.notify();
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            const rows = ui.div(cx, .{ .style = .{ .display = .flex, .flex_direction = .column } });
            for (0..self.lines) |i| rows.add(ui.div(cx, .{ .key = .of(i), .style = .{ .height = .px(20) }, .on_click = .on(cx, self, hit, .{i}) }));
            return ui.div(cx, .{}).children(.{scrollView(cx, .{ .scroll = &self.list, .stick_to_end = self.stick, .style = .{ .width = .px(200), .height = .px(100) } }, rows)});
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Log, .{});
    const p = v.get(app).?;
    var h: app_mod.Headless = .init(app, v, .{ 400, 300 });
    defer h.deinit();
    try h.settle();
    const sb = for (h.window.frame.hits.items) |x| {
        if (x.el.scroll == &p.list) break x.el.computed.scrollbar;
    } else unreachable;

    // The bar lies over the rows, which keep the whole width, and shows only once woken.
    try testing.expect(p.list.bars[1]);
    try testing.expectEqual(@as(f32, 200), p.list.client[0]);
    try testing.expectEqual(@as(f32, 300), p.list.max[1]);
    try testing.expectEqual(@as(f32, 0), p.list.shown(sb, h.now_ms));
    // Hidden, it lets a press at the edge through to the row under it.
    const edge: @import("core").event.Button = .{ .window = 0, .x = 196, .y = 30, .button = .left, .clicks = 1, .mods = .{} };
    _ = try h.window.handle(.{ .mouse_down = edge }, h.now_ms);
    _ = try h.window.handle(.{ .mouse_up = edge }, h.now_ms);
    try h.settle();
    try testing.expectEqual(@as(usize, 1), p.clicked);
    // Scrolling shows it; it holds, fades, and is gone, a frame being due when it starts to.
    try h.wheel(50, 50, 1);
    try h.advance(300);
    try testing.expect(p.list.offset[1] > 0);
    try testing.expectEqual(@as(f32, 1), p.list.shown(sb, h.now_ms));
    try testing.expect(h.window.deadline() != null);
    try h.advance(element.Scroll.hold_ms + element.Scroll.fade_ms / 2);
    const mid = p.list.shown(sb, h.now_ms);
    try testing.expect(mid > 0 and mid < 1);
    try testing.expect(h.window.frame.animating);
    try h.advance(element.Scroll.fade_ms);
    try testing.expectEqual(@as(f32, 0), p.list.shown(sb, h.now_ms));
    try testing.expect(!h.window.frame.animating);
    try testing.expectEqual(@as(?i64, null), h.window.deadline());
    // Moving the pointer over it shows it again, and a press on the bar then scrolls.
    try h.move(100, 50);
    try testing.expectEqual(@as(f32, 1), p.list.shown(sb, h.now_ms));
    const before = p.list.offset[1];
    try h.click(196, 95);
    try h.advance(300);
    try testing.expectEqual(@as(usize, 1), p.clicked);
    try testing.expect(p.list.offset[1] > before);

    // The app moves it from code.
    p.list.to(0, 40);
    v.notify(app);
    try h.settle();
    try testing.expectEqual(@as(f32, 40), p.list.offset[1]);

    // Stuck to the end, it goes there and stays as rows come, until scrolled back.
    p.stick = true;
    p.list.to(0, p.list.max[1]);
    v.notify(app);
    try h.settle();
    p.lines = 30;
    v.notify(app);
    try h.settle();
    try testing.expectEqual(@as(f32, 500), p.list.offset[1]);
    p.list.to(0, 100);
    p.lines = 40;
    v.notify(app);
    try h.settle();
    try testing.expectEqual(@as(f32, 100), p.list.offset[1]);
}

test "images: hold a box while loading, take their size and aspect, fit, fade in; avatars" {
    const testing = std.testing;
    const app_mod = @import("app");
    const element = @import("element");
    const ui = element.ui;
    const core = @import("core");
    var buf: std.Io.Writer.Allocating = .init(testing.allocator);
    defer buf.deinit();
    const px = try testing.allocator.alloc(u8, 40 * 20 * 4);
    defer testing.allocator.free(px);
    @memset(px, 200);
    try core.png.writeRgba(&buf.writer, 40, 20, px);
    const Gallery = struct {
        png: []const u8,

        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            return ui.div(cx, .{ .style = .{ .display = .flex, .flex_direction = .column, .align_items = .start } }).children(.{
                image(cx, .{ .src = .{ .bytes = self.png }, .alt = "Cover", .ratio = 16.0 / 9.0, .style = .{ .width = .px(160) } }),
                image(cx, .{ .src = .{ .bytes = self.png } }),
                image(cx, .{ .src = .{ .bytes = self.png }, .fit = .contain, .style = .{ .width = .px(100), .height = .px(100) } }),
                image(cx, .{ .src = .{ .bytes = "broken" }, .ratio = 2, .style = .{ .width = .px(50) } }),
                avatar(cx, .{ .name = "Ada Lovelace" }),
                avatar(cx, .{ .name = "Grace Hopper", .src = .{ .bytes = self.png }, .size = .lg }),
            });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Gallery, .{ .png = buf.written() });
    var h: app_mod.Headless = .init(app, v, .{ 400, 600 });
    defer h.deinit();
    try h.settle();

    const boxes = struct {
        fn of(hh: *app_mod.Headless, out: *[8]@import("scene").Bounds) usize {
            var n: usize = 0;
            for (hh.window.frame.hits.items) |x| if (x.el.kind == .image and n < out.len) {
                out[n] = x.bounds;
                n += 1;
            };
            std.sort.insertion(@import("scene").Bounds, out[0..n], {}, struct {
                fn lt(_: void, p: @import("scene").Bounds, q: @import("scene").Bounds) bool {
                    return p.y < q.y;
                }
            }.lt);
            return n;
        }
    }.of;
    var b: [8]@import("scene").Bounds = undefined;
    // While loading: the box with a ratio holds its shape; one without has no size yet.
    try testing.expectEqual(@as(usize, 5), boxes(&h, &b));
    try testing.expectEqual(@as(f32, 160), b[0].w);
    try testing.expectEqual(@as(f32, 90), b[0].h);
    try testing.expectEqual(@as(f32, 0), b[1].w);
    try testing.expectEqual(@as(usize, 0), h.window.scene.poly_sprites.items.len);
    {
        const d = try h.dumpAlloc(testing.allocator);
        defer testing.allocator.free(d);
        try testing.expect(std.mem.indexOf(u8, d, "[image \"Cover\"]") != null);
        try testing.expect(std.mem.indexOf(u8, d, "[image \"Grace Hopper\"]") != null);
        // Initials stand in for the pictures.
        try testing.expect(std.mem.indexOf(u8, d, "\"AL\"") != null);
        try testing.expect(std.mem.indexOf(u8, d, "\"GH\"") != null);
    }

    try h.loadImages();
    try testing.expectEqual(@as(usize, 5), boxes(&h, &b));
    // Its own size once it lands, and laid out again around it.
    try testing.expectEqual(@as(f32, 40), b[1].w);
    try testing.expectEqual(@as(f32, 20), b[1].h);
    try testing.expectEqual(@as(f32, 90), b[1].y);
    // Those that waited fade in.
    try testing.expect(h.window.frame.animating);
    try h.advance(300);
    try testing.expect(!h.window.frame.animating);
    // Contain: the whole image, centered in its square.
    var sprites: [8]@import("scene").Bounds = undefined;
    var n: usize = 0;
    for (h.window.scene.poly_sprites.items) |s| {
        sprites[n] = s.bounds;
        n += 1;
    }
    std.sort.insertion(@import("scene").Bounds, sprites[0..n], {}, struct {
        fn lt(_: void, p: @import("scene").Bounds, q: @import("scene").Bounds) bool {
            return p.y < q.y;
        }
    }.lt);
    try testing.expectEqual(@as(usize, 4), n);
    try testing.expectEqual(@as(f32, 100), sprites[2].w);
    try testing.expectEqual(@as(f32, 50), sprites[2].h);
    try testing.expectEqual(b[2].y + 25, sprites[2].y);
    // The broken one keeps its box, and draws nothing.
    try testing.expectEqual(@as(f32, 25), b[3].h);
    // The avatar's picture covers its circle; its initials went once it had faded in.
    try testing.expectEqual(@as(f32, 40), sprites[3].h);
    try testing.expectEqual(@as(f32, 80), sprites[3].w);
    {
        const d = try h.dumpAlloc(testing.allocator);
        defer testing.allocator.free(d);
        try testing.expect(std.mem.indexOf(u8, d, "\"AL\"") != null);
        try testing.expect(std.mem.indexOf(u8, d, "\"GH\"") == null);
    }
}

test "what cannot be used is passed over: disabled options, headings, commands; and a field's own buttons keep focus" {
    const testing = std.testing;
    const app_mod = @import("app");
    const element = @import("element");
    const ui = element.ui;
    const Key = element.Element.Key;
    const Page = struct {
        size: u8 = 1,
        name: @import("text").Field = .{},
        off: @import("text").Field = .{},
        palette: bool = false,
        ran: u32 = 0,

        fn run(self: *@This(), _: *CommandRun) void {
            self.ran += 1;
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            return ui.col(cx, .{}).children(.{
                select(cx, u8, .{ .focus = .of("size"), .bind = &self.size, .options = &.{
                    .{ .value = 0, .text = "Small" },
                    .{ .value = 1, .text = "Medium", .disabled = true },
                    .{ .value = 2, .text = "Large" },
                } }),
                menuButton(cx, .{ .button = .{ .text = "Edit", .focus = .of("edit") }, .items = &.{
                    .{ .text = "Sort", .submenu = &.{ .heading("By"), .{ .text = "Gone", .disabled = true }, .{ .text = "Date" } } },
                } }),
                textField(cx, .{ .label = "Name", .focus = .of("name"), .end = button(cx, .{ .text = "Go", .focus = .of("go") }) }, &self.name),
                textField(cx, .{ .label = "Off", .focus = .of("off"), .disabled = true }, &self.off),
                if (self.palette) commandPalette(cx, .{ .commands = &.{
                    .{ .text = "First", .disabled = true },
                    .{ .text = "Second", .on_run = .on(cx, self, run, .{}) },
                    .{ .text = "Third", .disabled = true },
                } }) else null,
            });
        }
        pub fn deinit(self: *@This(), a: *App) void {
            self.name.deinit(a.gpa);
            self.off.deinit(a.gpa);
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Page, .{});
    const p = v.get(app).?;
    var h: app_mod.Headless = .init(app, v, .{ 500, 500 });
    defer h.deinit();
    try h.settle();
    const S = struct {
        fn press(hh: *app_mod.Headless, key: Key) !void {
            for (hh.window.frame.hits.items) |x| if (x.el.focusKey() == key) return hh.click(x.bounds.x + x.bounds.w / 2, x.bounds.y + x.bounds.h / 2);
            return error.TestUnexpectedResult;
        }
        fn focused(hh: *app_mod.Headless) []const u8 {
            for (hh.window.frame.hits.items) |x| if (x.el.focusKey() == hh.window.input.focused) return textIn(x.el);
            return "";
        }
        fn textIn(el: *const element.Element) []const u8 {
            if (el.kind == .text) return el.data.text;
            var it = el.iterator();
            while (it.next()) |c| if (textIn(c).len > 0) return textIn(c);
            return "";
        }
        fn click(hh: *app_mod.Headless, label: []const u8) !void {
            for (hh.window.frame.hits.items) |x| if (x.el.kind == .text and std.mem.eql(u8, x.el.data.text, label)) return hh.click(x.bounds.x + 2, x.bounds.y + 2);
            return error.TestUnexpectedResult;
        }
    };

    // The picked option cannot take focus: it opens on the first that can, and arrows go on.
    h.window.input.focus(.of("size"));
    try h.press("enter down enter");
    try testing.expectEqual(@as(u8, 2), p.size);
    h.window.input.focus(.of("edit"));
    try h.press("enter right");
    try testing.expectEqualStrings("Date", S.focused(&h));
    try h.press("escape escape");

    try S.press(&h, .of("go"));
    try testing.expectEqual(Key.of("go"), h.window.input.focused);
    try S.click(&h, "Name");
    try testing.expectEqual(Key.of("name"), h.window.input.focused);
    try S.click(&h, "Off");
    try testing.expect(h.window.input.focused != Key.of("off"));

    p.palette = true;
    v.notify(app);
    try h.settle();
    try h.press("down up pagedown pageup enter");
    try testing.expectEqual(@as(u32, 1), p.ran);
}

test "an animated image asks for a frame when its next one is due, unless motion is reduced" {
    const testing = std.testing;
    const app_mod = @import("app");
    const element = @import("element");
    const Gif = struct {
        pub fn render(_: *@This(), cx: *App.RenderCx) *element.Element {
            return image(cx, .{ .src = .{ .bytes = @import("image").testdata.three_gif } });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Gif, .{});
    var h: app_mod.Headless = .init(app, v, .{ 100, 100 });
    defer h.deinit();
    try h.settle();
    try h.loadImages();
    // It fades in, then waits for its first frame's 100 ms.
    try h.advance(300);
    const start = app.images.get(.{ .bytes = @import("image").testdata.three_gif }, h.now_ms).started_ms.?;
    // 300 ms in, the third frame shows, until 600.
    try testing.expectEqual(start + 600, h.window.deadline().?);
    try h.advance(300);
    try testing.expectEqual(start + 700, h.window.deadline().?);
    // Under reduced motion it holds its first frame and asks for none.
    app.setReducedMotion(true);
    try h.advance(1);
    try testing.expectEqual(@as(?i64, null), h.window.deadline());
}

test "lists build only the rows in view, scroll to any, keep rows still as heights come in, and pick by keys" {
    const testing = std.testing;
    const app_mod = @import("app");
    const element = @import("element");
    const ui = element.ui;
    const Files = struct {
        count: usize = 100_000,
        /// Rows of their own heights, 20 to 40 tall, from `shift`.
        varied: bool = false,
        shift: usize = 0,
        list: List = .{},
        picked: ?usize = null,
        opened: ?usize = null,
        pressed: ?usize = null,
        renders: usize = 0,

        fn row(self: *@This(), cx: *App.RenderCx, r: Row) *element.Element {
            const item = r.index -% self.shift;
            const h: f32 = if (self.varied) 20 + @as(f32, @floatFromInt(item % 3)) * 10 else 20;
            return ui.div(cx, .{ .style = .{ .height = .px(h) }, .on_mouse_down = .on(cx, self, press, .{item}) });
        }
        fn press(self: *@This(), cx: *App.EventCx, _: *element.MouseEvent, item: usize) void {
            self.pressed = item;
            cx.notify();
        }
        fn chose(self: *@This(), e: *ListEvent) void {
            self.picked = e.index;
        }
        fn open(self: *@This(), e: *ListEvent) void {
            self.opened = e.index;
        }
        pub fn deinit(self: *@This(), app: *App) void {
            self.list.deinit(app);
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            self.renders += 1;
            return ui.div(cx, .{}).children(.{list(cx, .{
                .count = self.count,
                .row_height = if (self.varied) null else .px(20),
                .estimate = .px(20),
                .list = &self.list,
                .on_select = .on(cx, self, chose, .{}),
                .on_activate = .on(cx, self, open, .{}),
                .style = .{ .width = .px(200), .height = .px(200) },
            }, self, row)});
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Files, .{});
    const p = v.get(app).?;
    var h: app_mod.Headless = .init(app, v, .{ 400, 300 });
    defer h.deinit();
    try h.settle();

    const S = struct {
        /// Row `i`'s top in the window, if it was built.
        fn top(hh: *app_mod.Headless, i: usize) ?f32 {
            for (hh.window.frame.hits.items) |x| if (x.el.key == element.Element.Key.of(i) and x.el.role() == .option) return x.el.bounds.y;
            return null;
        }
    };
    // A hundred thousand rows build the ten in view and some past them: before its first
    // layout the list takes the window's height for its own.
    const rows = &p.list.rows.?;
    try testing.expectEqual(@as(u32, 0), rows.first);
    try testing.expect(rows.end >= 15 and rows.end <= 25);
    try testing.expectEqual(@as(f32, 2_000_000 - 200), p.list.scroll.max[1]);
    try testing.expectEqual(@as(?f32, 0), S.top(&h, 0));

    // The wheel brings others in: the frame renders the list again before it paints.
    const host_renders = p.renders;
    for (0..4) |_| try h.wheel(100, 100, 3);
    try h.advance(400);
    const off = p.list.scroll.offset[1];
    try testing.expect(off > 400);
    const first_shown: usize = @intFromFloat(@floor(off / 20));
    try testing.expect(S.top(&h, first_shown) != null);
    try testing.expect(S.top(&h, first_shown + 9) != null);
    try testing.expectEqual(host_renders, p.renders);

    // From code, to any row.
    p.list.scrollTo(50_000, .start);
    v.notify(app);
    try h.settle();
    try testing.expectEqual(@as(f32, 1_000_000), p.list.scroll.offset[1]);
    try testing.expectEqual(@as(?f32, 0), S.top(&h, 50_000));

    // A click picks a row; arrows move on and keep it in view; Enter opens it.
    try h.click(100, 30);
    try testing.expectEqual(@as(?usize, 50_001), p.picked);
    try testing.expectEqual(@as(?usize, 50_001), p.pressed);
    try h.press("down");
    try testing.expectEqual(@as(?usize, 50_002), p.list.active);
    try h.press("end");
    try h.settle();
    try testing.expectEqual(@as(?usize, 99_999), p.picked);
    try testing.expectEqual(@as(f32, 2_000_000 - 200), p.list.scroll.offset[1]);
    try testing.expectEqual(@as(?f32, 180), S.top(&h, 99_999));
    try h.press("enter");
    try testing.expectEqual(@as(?usize, 99_999), p.opened);
    try h.press("home");
    try h.settle();
    try testing.expectEqual(@as(f32, 0), p.list.scroll.offset[1]);

    // Rows of their own heights, taken as 20 until they show, land where asked all the same.
    p.varied = true;
    p.count = 2000;
    v.notify(app);
    try h.settle();
    p.list.scrollTo(900, .start);
    v.notify(app);
    try h.settle();
    try testing.expectEqual(@as(?f32, 0), S.top(&h, 900));
    // Scrolling up through rows not measured yet keeps the ones in view moving as the wheel
    // says, not jumping as rows above come in taller.
    try h.wheel(100, 100, -1);
    try h.advance(400);
    const y = S.top(&h, 900).?;
    try testing.expectApproxEqAbs(@as(f32, 120), y, 0.5);
    // Ten come in above: the rows in view stay put.
    p.shift = 10;
    p.count += 10;
    try p.list.splice(0, 0, 10);
    v.notify(app);
    try h.settle();
    try testing.expectApproxEqAbs(@as(f32, 120), S.top(&h, 910).?, 0.5);
}

test "a list stays at its end as rows come, and rows keep their own state as they scroll" {
    const testing = std.testing;
    const app_mod = @import("app");
    const element = @import("element");
    const ui = element.ui;
    const Log = struct {
        count: usize = 50,
        list: List = .{},
        const Seen = struct { index: ?usize = null };

        fn row(_: *@This(), cx: *App.RenderCx, r: Row) *element.Element {
            const seen = cx.state(Seen, .none);
            if (seen.index == null) seen.index = r.index;
            // A row that got another's state would show it.
            std.debug.assert(seen.index == r.index);
            return ui.div(cx, .{ .style = .{ .height = .px(20) } });
        }
        pub fn deinit(self: *@This(), app: *App) void {
            self.list.deinit(app);
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            return list(cx, .{ .count = self.count, .row_height = .px(20), .list = &self.list, .stick_to_end = true, .style = .{ .height = .px(100) } }, self, row);
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Log, .{});
    const p = v.get(app).?;
    var h: app_mod.Headless = .init(app, v, .{ 300, 100 });
    defer h.deinit();
    try h.settle();
    try testing.expectEqual(@as(f32, 900), p.list.scroll.offset[1]);
    for (0..5) |_| {
        p.count += 7;
        v.notify(app);
        try h.settle();
    }
    try testing.expectEqual(@as(f32, 85 * 20 - 100), p.list.scroll.offset[1]);
    try testing.expectEqual(@as(u32, 85), p.list.rows.?.end);
    // Scrolled back up, it stays put as rows come.
    p.list.scrollTo(10, .start);
    v.notify(app);
    try h.settle();
    p.count += 7;
    v.notify(app);
    try h.settle();
    try testing.expectEqual(@as(f32, 200), p.list.scroll.offset[1]);
}

test "sticky headers stay at the top of what scrolls, until their section ends" {
    const testing = std.testing;
    const app_mod = @import("app");
    const element = @import("element");
    const ui = element.ui;
    const Sections = struct {
        scroll: element.Scroll = .{},
        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            const body = ui.div(cx, .{ .style = .{ .display = .flex, .flex_direction = .column } });
            for ([_][]const u8{ "first", "second" }) |name| {
                const section = ui.div(cx, .{ .key = .of(name), .style = .{ .display = .flex, .flex_direction = .column } });
                section.add(ui.div(cx, .{ .key = .of("head"), .style = .{ .position = .sticky, .inset = .{ .top = .px(0) }, .height = .px(20) } }));
                for (0..10) |i| section.add(ui.div(cx, .{ .key = .of(i), .style = .{ .height = .px(20) } }));
                body.add(section);
            }
            return ui.div(cx, .{}).children(.{scrollView(cx, .{ .scroll = &self.scroll, .style = .{ .width = .px(200), .height = .px(100) } }, body)});
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Sections, .{});
    const p = v.get(app).?;
    var h: app_mod.Headless = .init(app, v, .{ 300, 300 });
    defer h.deinit();
    try h.settle();
    const S = struct {
        /// Each section's header's top, found through the section.
        fn heads(hh: *app_mod.Headless) [2]f32 {
            var out: [2]f32 = .{ -1, -1 };
            for (hh.window.frame.hits.items) |x| for ([_][]const u8{ "first", "second" }, 0..) |name, i| {
                if (x.el.key == element.Element.Key.of(name)) out[i] = x.el.first.?.bounds.y;
            };
            return out;
        }
    };
    // Sections are 220 tall. At the top, both sit where they are.
    try testing.expectEqual([2]f32{ 0, 220 }, S.heads(&h));
    // Scrolled 100: the first sticks at the top; the second is at 120.
    p.scroll.to(0, 100);
    v.notify(app);
    try h.settle();
    try testing.expectEqual([2]f32{ 0, 120 }, S.heads(&h));
    // At 210 its section has 10 left: it is pushed up with it, and the next comes on.
    p.scroll.to(0, 210);
    v.notify(app);
    try h.settle();
    try testing.expectEqual([2]f32{ -10, 10 }, S.heads(&h));
    // Past it, the second sticks.
    p.scroll.to(0, 300);
    v.notify(app);
    try h.settle();
    try testing.expectEqual(@as(f32, 0), S.heads(&h)[1]);
}

test "markdown: blocks become elements, links send their href, code is colored, and a new source parses again" {
    const testing = std.testing;
    const app_mod = @import("app");
    const element = @import("element");
    const Lesson = struct {
        source: []const u8 = "Read [the guide](docs/guide.md) now.\n\n```zig\nconst x = 1;\n```\n\n- [x] done\n",
        href: [32]u8 = undefined,
        href_len: usize = 0,
        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            return markdown(cx, .{ .source = self.source, .on_link = .on(cx, self, linked, .{}), .style = .{ .width = .px(400) } });
        }
        fn linked(self: *@This(), _: *App.EventCx, l: *MarkdownLink) void {
            @memcpy(self.href[0..l.href.len], l.href);
            self.href_len = l.href.len;
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Lesson, .{});
    var h: app_mod.Headless = .init(app, v, .{ 500, 400 });
    defer h.deinit();
    try h.settle();

    var riches: usize = 0;
    var para: ?*const element.Element = null;
    var colored = false;
    for (h.window.frame.hits.items) |hit| if (hit.el.kind == .rich) {
        riches += 1;
        if (para == null) para = hit.el;
        for (hit.el.data.rich.spans) |sp| colored = colored or (std.mem.eql(u8, sp.text, "const") and sp.color != null);
    };
    // The paragraph, the code, and the item's text.
    try testing.expectEqual(@as(usize, 3), riches);
    try testing.expect(colored);

    const el = para.?;
    const lines = el.lines.?;
    const y = el.bounds.y + lines.lines.items[0].baseline - 4;
    try h.click(el.bounds.x + (lines.caret(5)[0] + lines.caret(14)[0]) / 2, y);
    const p = v.get(app).?;
    try testing.expectEqualStrings("docs/guide.md", p.href[0..p.href_len]);

    p.source = "# Changed";
    v.notify(app);
    try h.settle();
    var heading = false;
    for (h.window.frame.hits.items) |hit| if (hit.el.kind == .rich) {
        heading = heading or std.mem.eql(u8, hit.el.data.rich.spans[0].text, "Changed");
    };
    try testing.expect(heading);
}

test "svg view: fits its width, zooms by its buttons and by Ctrl and the wheel around the pointer, and pans by dragging" {
    const testing = std.testing;
    const app_mod = @import("app");
    const element = @import("element");
    const scene = @import("scene");
    const ui = element.ui;
    const doc: scene.Svg = .{ .size = .{ 400, 200 }, .view = .{ 0, 0, 400, 200 }, .parts = &.{.{ .d = "M0 0h400v200h-400z", .fill = .black }} };
    const Diagram = struct {
        doc: *const scene.Svg,

        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            return ui.div(cx, .{ .style = .{ .width = .px(200) } }).child(svgView(cx, .{ .doc = self.doc, .min_zoom = 0 }));
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Diagram, .{ .doc = &doc });
    var h: app_mod.Headless = .init(app, v, .{ 300, 300 });
    defer h.deinit();
    try h.settle();
    const S = struct {
        fn canvas(hh: *app_mod.Headless) scene.Bounds {
            for (hh.window.frame.hits.items) |x| if (x.el.computed.background.len == 1 and x.el.computed.background[0] == .svg) return x.el.bounds;
            unreachable;
        }
        fn pan(hh: *app_mod.Headless) *element.Scroll {
            for (hh.window.frame.hits.items) |x| if (x.el.scroll) |s| return s;
            unreachable;
        }
        fn button(hh: *app_mod.Headless, label: []const u8) [2]f32 {
            for (hh.window.frame.hits.items) |x| if (x.el.a11y) |a| if (a.label) |l| if (std.mem.eql(u8, l, label)) return .{ x.el.bounds.x + x.el.bounds.w / 2, x.el.bounds.y + x.el.bounds.h / 2 };
            unreachable;
        }
    };
    // Fitted: half its size, as tall as that.
    try testing.expectApproxEqAbs(@as(f32, 200), S.canvas(&h).w, 0.01);
    try testing.expectApproxEqAbs(@as(f32, 100), S.canvas(&h).h, 0.01);

    const in = S.button(&h, "Zoom in");
    try h.click(in[0], in[1]);
    try testing.expectApproxEqAbs(@as(f32, 250), S.canvas(&h).w, 0.01);
    // The box keeps the height it had fitted; the middle stays in the middle.
    const pan = S.pan(&h);
    try testing.expectApproxEqAbs(@as(f32, 100), pan.client[1], 0.01);
    try testing.expectApproxEqAbs(@as(f32, 25), pan.offset[0], 0.01);

    // Ctrl (Cmd on macOS) and the wheel zoom in around the pointer: what is under it stays there.
    const at = [2]f32{ 150, 80 };
    const primary: @import("core").event.Mods = if (@import("builtin").os.tag == .macos) .{ .super = true } else .{ .ctrl = true };
    const before = (pan.offset[0] + at[0]) / S.canvas(&h).w;
    _ = try h.window.handle(.{ .mouse_wheel = .{ .window = 0, .x = at[0], .y = at[1], .dx = 0, .dy = -240, .mods = primary } }, h.now_ms);
    try h.settle();
    try testing.expect(S.canvas(&h).w > 250);
    try testing.expectApproxEqAbs(before, (pan.offset[0] + at[0]) / S.canvas(&h).w, 1e-3);

    // Dragging pans.
    const from = pan.offset;
    try h.pointer(100, 50, 1, .{}, .{ 80, 40 });
    try testing.expectApproxEqAbs(from[0] + 20, pan.offset[0], 0.01);
    try testing.expectApproxEqAbs(@min(from[1] + 10, pan.max[1]), pan.offset[1], 0.01);

    // Another image starts fitted.
    var other = doc;
    other.size = doc.size;
    v.get(app).?.doc = &other;
    v.notify(app);
    try h.settle();
    try testing.expectApproxEqAbs(@as(f32, 200), S.canvas(&h).w, 0.01);
}

test "a toast's timer goes with it, and an action bound in a render outlives it" {
    const testing = std.testing;
    const app_mod = @import("app");
    const ui = @import("element").ui;
    const Page = struct {
        pushed: bool = false,
        sum: u32 = 0,

        fn add(self: *@This(), n: u32) void {
            self.sum += n;
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *@import("element").Element {
            if (!self.pushed) toast(cx, .{ .text = "Moved", .ms = 5000, .action = .{ .text = "Undo", .on_click = .on(cx, self, add, .{@as(u32, 7)}) } });
            self.pushed = true;
            return ui.div(cx, .{ .style = .{ .height = .pct(100) } }).child(toaster(cx, .{}));
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Page, .{});
    var h: app_mod.Headless = .init(app, v, .{ 800, 500 });
    defer h.deinit();
    try h.settle();
    // Rendered again a few times: what the first render bound is gone by now.
    for (0..4) |_| {
        v.notify(app);
        try h.settle();
    }
    try testing.expectEqual(@as(usize, 1), app.timers.items.len);
    try h.press("tab enter");
    try testing.expectEqual(@as(u32, 7), v.get(app).?.sum);
    try testing.expectEqual(@as(usize, 0), app.timers.items.len);
    // Those that others push out take their timers with them.
    for (0..@import("toast.zig").max_shown * 2) |_| toast(app, .{ .text = "Saved" });
    try testing.expectEqual(@as(usize, @import("toast.zig").max_shown), app.timers.items.len);
}

test "a press that closes a menu, or drags out of a dialog, leaves the dialog open" {
    const testing = std.testing;
    const app_mod = @import("app");
    const element = @import("element");
    const ui = element.ui;
    const Page = struct {
        menu_open: bool = false,
        closed: u32 = 0,
        page: element.Scroll = .{},

        fn toggle(self: *@This(), cx: *App.EventCx) void {
            self.menu_open = !self.menu_open;
            cx.notify();
        }
        fn close(self: *@This()) void {
            self.closed += 1;
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            return ui.div(cx, .{ .style = .{ .height = .pct(100) } }).children(.{
                ui.div(cx, .{ .key = .of("page"), .scroll = &self.page, .style = .{ .height = .px(300), .overflow_y = .auto } }).child(ui.div(cx, .{ .style = .{ .height = .px(2000) } })),
                modal(cx, .{ .title = "Set up", .on_close = .on0(cx, self, close) }, .{
                    ui.div(cx, .{ .style = .{ .width = .px(200), .height = .px(60) } }).children(.{
                        if (self.menu_open) ui.div(cx, .{ .overlay = .{ .anchor = .parent }, .style = .{ .width = .px(50), .height = .px(20) }, .on_dismiss = .on0(cx, self, toggle) }) else null,
                    }),
                }),
            });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Page, .{});
    const p = v.get(app).?;
    var h: app_mod.Headless = .init(app, v, .{ 800, 500 });
    defer h.deinit();
    p.menu_open = true;
    try h.settle();
    try h.click(5, 495);
    try testing.expect(!p.menu_open);
    try testing.expectEqual(@as(u32, 0), p.closed);
    // Pressed in the dialog, let go on the backdrop.
    try h.pointer(400, 250, 1, .{}, .{ 5, 495 });
    try testing.expectEqual(@as(u32, 0), p.closed);
    // Keys scroll nothing behind it, with the pointer there and nothing focused.
    h.window.input.focus(.none);
    try h.settle();
    try h.press("pagedown");
    try h.advance(500);
    try testing.expectEqual(@as(f32, 0), p.page.offset[1]);
    try h.click(5, 495);
    try testing.expectEqual(@as(u32, 1), p.closed);
}

test "values are the same by content" {
    const testing = std.testing;
    var a = "notes".*;
    var b = "notes".*;
    try testing.expect(state.same(@as([]const u8, &a), &b));
    const Doc = struct { path: []const u8, line: ?u32 = null };
    try testing.expect(state.same(Doc{ .path = &a }, .{ .path = &b }));
    try testing.expect(!state.same(Doc{ .path = &a }, .{ .path = &b, .line = 1 }));
    const Key = @import("element").Element.Key;
    try testing.expectEqual(Key.of(Doc{ .path = &a }), Key.of(Doc{ .path = &b }));
    try testing.expect(Key.of(Doc{ .path = &a }) != Key.of(Doc{ .path = "note" }));
}

const Browser = struct {
    page: usize = 5,
    secret: @import("text").Field = .{},
    enters: u32 = 0,

    pub fn deinit(self: *Browser, app: *App) void {
        self.secret.deinit(app);
    }

    fn typed(self: *Browser, _: *App.EventCx, e: *@import("element").KeyEvent) void {
        if (e.code == .enter) self.enters += 1;
    }

    pub fn render(self: *Browser, cx: *App.RenderCx) *@import("element").Element {
        const ui = @import("element").ui;
        return ui.div(cx, .{}).children(.{
            kit.pager(cx, .{ .pages = 10, .bind = &self.page }),
            kit.pager(cx, .{ .pages = 1 }),
            kit.textField(cx, .{ .secret = true, .focus = .of("pin"), .on_key_down = .on(cx, self, typed, .{}) }, &self.secret),
            kit.scrollView(cx, .{}, "one string"),
            kit.tooltip(cx, .{ .text = "Tip" }, if (self.page > 5) ui.text(cx, .{}, "late") else null),
        });
    }
};

test "a pager steps and jumps; a field passes keys on and hides a secret" {
    const testing = std.testing;
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Browser, .{});
    const b = v.get(app).?;
    var h: @import("app").Headless = .init(app, v, .{ 600, 300 });
    defer h.deinit();
    try h.settle();
    const press = struct {
        fn f(hl: *@import("app").Headless, label: []const u8) !void {
            for (hl.window.frame.hits.items) |hit| if (hit.el.a11y) |a| if (a.label) |l| if (std.mem.eql(u8, l, label)) {
                const r = hit.el.bounds;
                return hl.click(r.x + r.w / 2, r.y + r.h / 2);
            };
            return error.NoSuchButton;
        }
    }.f;
    try press(&h, "Next page");
    try testing.expectEqual(@as(usize, 6), b.page);
    try press(&h, "Page 10");
    try testing.expectEqual(@as(usize, 10), b.page);
    try testing.expectError(error.NoSuchButton, press(&h, "Page 6"));
    h.window.input.focus(.of("pin"));
    try h.settle();
    try h.press("enter");
    try testing.expectEqual(@as(u32, 1), b.enters);
    try testing.expect(b.secret.secret);
}

test "a color picker: drag, keys, hue, typed hex, and a grey keeps its hue; a well opens one" {
    const testing = std.testing;
    const Headless = @import("app").Headless;
    const element = @import("element");
    const ui = element.ui;
    const Color = @import("core").Color;
    const Paints = struct {
        fill: Color = .hex("#4080c0"),
        line: Color = .hex("#ff0000"),
        changes: u32 = 0,

        fn changed(self: *@This()) void {
            self.changes += 1;
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            return ui.div(cx, .{ .style = .{ .display = .flex, .gap = .px(20), .padding = .px(10) } }).children(.{
                kit.colorPicker(cx, .{ .key = .of("fill"), .bind = &self.fill, .on_change = .on0(cx, self, changed) }),
                kit.colorWell(cx, .{ .key = .of("line"), .bind = &self.line, .alpha = true, .label = "Line" }, null),
            });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Paints, .{});
    const p = v.get(app).?;
    var h: Headless = .init(app, v, .{ 700, 500 });
    defer h.deinit();
    try h.settle();
    const named = struct {
        fn f(hh: *Headless, label: []const u8) ?*const element.Element {
            for (hh.window.frame.hits.items) |x| if (x.el.a11y) |a| if (a.label) |l| if (std.mem.eql(u8, l, label)) return x.el;
            return null;
        }
        fn area(hh: *Headless) @import("scene").Bounds {
            for (hh.window.frame.hits.items) |x| if (x.el.class.len > 0) if (x.el.class[0].name) |n| if (std.mem.eql(u8, n, "kit-color-area")) return x.el.bounds;
            unreachable;
        }
    };
    var buf: [9]u8 = undefined;

    // The top right corner is the hue itself; dragged out past the bottom left, black.
    const a = named.area(&h);
    try h.pointer(a.x + 5, a.y + 5, 1, .{}, .{ a.x + a.w + 40, a.y - 40 });
    try testing.expectEqualStrings("#0080ff", p.fill.hexText(&buf));
    try h.pointer(a.x + a.w - 5, a.y + 5, 1, .{}, .{ a.x - 40, a.y + a.h + 40 });
    try testing.expectEqualStrings("#000000", p.fill.hexText(&buf));
    // Black and grey have no hue, but the picker still does.
    try h.press("shift-up shift-up shift-up shift-up shift-up");
    try testing.expectEqualStrings("#808080", p.fill.hexText(&buf));
    try h.press("shift-right shift-right shift-right shift-right shift-right shift-right shift-right shift-right shift-right shift-right");
    try testing.expectEqualStrings("#004080", p.fill.hexText(&buf));
    try testing.expect(p.changes > 10);

    // Typed without its `#`; what makes no color changes nothing.
    for (h.window.frame.hits.items) |x| if (x.el.kind == .input) {
        const b = x.el.bounds;
        try h.click(b.x + 5, b.y + b.h / 2);
        break;
    };
    try h.press("primary-a");
    try h.textInput("fefa3");
    try testing.expectEqualStrings("#004080", p.fill.hexText(&buf));
    try h.textInput("d");
    try testing.expectEqualStrings("#fefa3d", p.fill.hexText(&buf));
    // One set by the app moves it.
    p.fill = .hex("#00ff00");
    v.notify(app);
    try h.settle();
    const hue = named.f(&h, "Hue").?;
    try testing.expectApproxEqAbs(@as(f32, 120), hue.a11y.?.range.?.value, 0.5);

    try testing.expect(named.f(&h, "Opacity") == null);
    const well = named.f(&h, "Line").?.bounds;
    try h.click(well.x + 5, well.y + 5);
    const see = named.f(&h, "Opacity").?.bounds;
    try h.click(see.x + 2, see.y + 2);
    h.window.input.focus(named.f(&h, "Opacity").?.focus);
    try h.press("home");
    try testing.expectEqualStrings("#ff000000", p.line.hexText(&buf));
    try h.press("escape");
    try testing.expect(named.f(&h, "Opacity") == null);
}

test "a list's rows are as tall as they say, whatever is in them" {
    const testing = std.testing;
    const app_mod = @import("app");
    const element = @import("element");
    const ui = element.ui;
    const Names = struct {
        list: List = .{},

        fn row(_: *@This(), cx: *App.RenderCx, r: Row) *element.Element {
            return ui.div(cx, .{}).child(ui.text(cx, .{}, ui.fmt(cx, "{d}", .{r.index})));
        }
        pub fn deinit(self: *@This(), app: *App) void {
            self.list.deinit(app);
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            return list(cx, .{ .count = 1000, .row_height = .px(40), .list = &self.list, .style = .{ .height = .px(300) } }, self, row);
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Names, .{});
    var h: app_mod.Headless = .init(app, v, .{ 400, 300 });
    defer h.deinit();
    try h.settle();
    v.get(app).?.list.scrollTo(500, .start);
    v.notify(app);
    try h.settle();
    const shown = try h.dumpAlloc(testing.allocator);
    defer testing.allocator.free(shown);
    // The window's root is the list's own view.
    const at = std.mem.indexOf(u8, shown, "text \"500\" 0 0 ").?;
    try testing.expect(std.mem.indexOf(u8, shown[0..at], "400x40") != null);
}

test "markdown nested thousands deep shows" {
    const testing = std.testing;
    const app_mod = @import("app");
    const element = @import("element");
    const Nested = struct {
        const quotes: [5000]u8 = @splat('>');
        pub fn render(_: *@This(), cx: *App.RenderCx) *element.Element {
            return kit.markdown(cx, .{ .source = &quotes ++ " end" });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    var h: app_mod.Headless = .init(app, try app.view(Nested, .{}), .{ 4000, 300 });
    defer h.deinit();
    try h.settle();
    const shown = try h.dumpAlloc(testing.allocator);
    defer testing.allocator.free(shown);
    try testing.expect(std.mem.indexOf(u8, shown, "end") != null);
}

test "a click counts when what the press changed moves the button from under it" {
    const testing = std.testing;
    const element = @import("element");
    const ui = element.ui;
    const Page = struct {
        email: @import("text").Field = .{},
        form: kit.Form = .{},
        sent: u32 = 0,

        fn send(self: *@This()) void {
            self.sent += 1;
        }

        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            return ui.col(cx, .{ .style = .{ .align_items = .start } }).children(.{
                kit.textField(cx, .{ .label = "Email", .form = &self.form, .rules = &.{.email}, .focus = .of("email") }, &self.email),
                kit.button(cx, .{ .text = "Send", .focus = .of("send"), .on_click = self.form.submit(cx, .on(cx, self, send, .{})) }),
            });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Page, .{});
    const p = v.get(app).?;
    defer p.email.deinit(testing.allocator);
    var h: @import("app").Headless = .init(app, v, .{ 400, 300 });
    defer h.deinit();
    try h.settle();
    const email: element.Element.Key = .of("email");
    const send: element.Element.Key = .of("send");
    const sendAt = struct {
        fn f(hh: *@import("app").Headless) ![2]f32 {
            const b = (try hh.access()).find(.button, "Send").?.bounds;
            return .{ b.x + b.w / 2, b.y + 2 };
        }
    }.f;

    // Leaving the field shows its message, above the button. The click still finds the button,
    // and the form goes back to what is wrong.
    try h.act(.text_input, "Email", .focus);
    try h.textInput("ada");
    const at = try sendAt(&h);
    try h.hold(at[0], at[1]);
    try testing.expect((try sendAt(&h))[1] > at[1] + 4);
    try testing.expectEqual(send, h.window.input.focused);
    try h.release(at[0], at[1]);
    try testing.expectEqual(email, h.window.input.focused);

    // Let go of elsewhere, it is no click.
    h.window.input.focus(.none);
    const now = try sendAt(&h);
    try h.hold(now[0], now[1]);
    try h.move(now[0], now[1] - 30);
    try h.release(now[0], now[1] - 30);
    try testing.expectEqual(send, h.window.input.focused);
    try testing.expectEqual(0, p.sent);
}

test "the fields for dates, times and numbers follow a change of the locale" {
    const testing = std.testing;
    const app_mod = @import("app");
    const element = @import("element");
    const core = @import("core");
    const Fields = struct {
        day: ?core.Date = .{ .year = 2026, .month = 12, .day = 24 },
        at: ?core.Time = .{ .hour = 18, .minute = 30 },
        margin: f32 = 2.5,

        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            return element.ui.col(cx, .{}).children(.{
                kit.dateField(cx, .{ .label = "Day", .bind = &self.day }),
                kit.timeField(cx, .{ .label = "Time", .bind = &self.at }),
                kit.numberField(cx, f32, .{ .label = "Margin", .bind = &self.margin }),
            });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Fields, .{});
    var h: app_mod.Headless = .init(app, view, .{ 300, 300 });
    defer h.deinit();
    try h.settle();
    app.locale.order = .mdy;
    app.locale.setCountry("US");
    app.locale.hour24 = false;
    app.locale.decimal = ',';
    view.notify(app);
    try h.settle();
    const tree = try h.accessText(testing.allocator);
    defer testing.allocator.free(tree);
    for ([_][]const u8{ "12/24/2026", "6:30 PM", "2,5" }) |text| try testing.expect(std.mem.find(u8, tree, text) != null);
}

test "corners and spacing change while the app runs" {
    const testing = std.testing;
    const app_mod = @import("app");
    const element = @import("element");
    const style = @import("style");
    const Size = enum(u16) { radius };
    const S = struct {
        const look: Look = .make(blk: {
            var p: Look.Palette = .dark;
            p.radius = .token(.from(Size.radius));
            break :blk p;
        });
    };
    const Page = struct {
        rows: kit.Table = .{},

        fn cell(_: *@This(), cx: *App.RenderCx, c: kit.Cell) *element.Element {
            return element.ui.text(cx, .{}, element.ui.fmt(cx, "row {d}", .{c.row}));
        }
        pub fn deinit(self: *@This(), app: *App) void {
            self.rows.deinit(app);
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            return element.ui.col(cx, .{}).children(.{
                button(cx, .{ .text = "Save" }),
                kit.table(cx, .{ .count = 100, .table = &self.rows, .columns = &.{.{ .text = "N" }}, .style = .{ .height = .px(200) } }, self, .{ .cell = cell }),
            });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    use(app, &S.look);
    var theme: style.Theme = .{ .lengths = &.{6} };
    app.setTheme(&theme);
    var h: app_mod.Headless = .init(app, try app.view(Page, .{}), .{ 400, 300 });
    defer h.deinit();
    for ([_]struct { f32, f32, f32, f32 }{ .{ 6, 1, 32, 32 }, .{ 0, 0.75, 24, 24 }, .{ 12, 1.25, 40, 40 } }) |t| {
        theme = .{ .lengths = &.{t[0]}, .density = t[1] };
        app.setTheme(&theme);
        try h.settle();
        var tops: [2]f32 = undefined;
        for (h.window.frame.hits.items) |hit| {
            if (hit.el.kind == .text or hit.el.computed.cursor != .pointer) continue;
            try testing.expectEqual(t[2], hit.bounds.h);
            try testing.expectEqual(t[0], hit.el.computed.radius[0].px);
            break;
        } else return error.NoButton;
        const shown = try h.dumpAlloc(testing.allocator);
        defer testing.allocator.free(shown);
        for (&tops, [_][]const u8{ "text \"row 1\" ", "text \"row 2\" " }) |*top, name| {
            var words = std.mem.tokenizeScalar(u8, shown[std.mem.find(u8, shown, name).? + name.len ..], ' ');
            _ = words.next();
            top.* = try std.fmt.parseFloat(f32, words.next().?);
        }
        try testing.expectEqual(t[3], tops[1] - tops[0]);
    }
}
