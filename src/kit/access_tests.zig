//! What components are to a screen reader, and what it can do to them.

const std = @import("std");
const App = @import("app").App;
const Headless = @import("app").Headless;
const text = @import("text");
const element = @import("element");
const ui = element.ui;
const kit = @import("root.zig");
const testing = std.testing;

const Page = struct {
    const Theme = enum { system, light, dark };
    const Size = enum { small, large };

    name: text.Field = .{},
    notes: text.Field = .{},
    secret: text.Field = .{},
    wrap: bool = true,
    sound: bool = false,
    theme: Theme = .light,
    size: Size = .small,
    volume: f32 = 30,
    count: u8 = 3,
    tab: Size = .large,
    files: kit.List = .{},
    saved: u32 = 0,
    asking: bool = false,
    opened: ?u32 = null,

    pub fn deinit(self: *Page, app: *App) void {
        self.name.deinit(app.gpa);
        self.notes.deinit(app.gpa);
        self.secret.deinit(app.gpa);
        self.files.deinit(app);
    }

    fn save(self: *Page) void {
        self.saved += 1;
    }
    fn ask(self: *Page, cx: *App.EventCx) void {
        self.asking = !self.asking;
        cx.notify();
    }
    fn follow(self: *Page, e: *element.LinkEvent) void {
        self.opened = e.link;
    }
    fn picked(_: *Page) void {}
    fn file(_: *Page, cx: *App.RenderCx, r: kit.Row) *element.Element {
        return ui.text(cx, .{}, ui.fmt(cx, "File {d}", .{r.index + 1}));
    }

    pub fn render(self: *Page, cx: *App.RenderCx) *element.Element {
        return ui.div(cx, .{ .on_link = .on(cx, self, follow, .{}) }).children(.{
            ui.div(cx, .{ .a11y = .{ .role = .heading, .level = 1 } }).child("Settings"),
            kit.textField(cx, .{ .label = "Name", .placeholder = "Yours", .description = "Shown to others" }, &self.name),
            kit.textField(cx, .{ .label = "Notes", .multiline = true }, &self.notes),
            kit.textField(cx, .{ .label = "Password", .secret = true }, &self.secret),
            kit.checkbox(cx, .{ .text = "Wrap", .bind = &self.wrap }),
            kit.toggleSwitch(cx, .{ .text = "Sound", .bind = &self.sound }),
            kit.select(cx, Theme, .{ .label = "Theme", .bind = &self.theme }),
            kit.radioGroup(cx, Size, .{ .label = "Size", .bind = &self.size }),
            kit.slider(cx, .{ .label = "Volume", .bind = &self.volume, .step = 5, .value_text = ui.fmt(cx, "{d:.0} dB", .{self.volume}) }),
            kit.numberField(cx, u8, .{ .label = "Copies", .bind = &self.count }),
            kit.tabs(cx, Size, .{ .label = "Pages", .bind = &self.tab, .tabs = &.{ .{ .value = .small, .text = "First" }, .{ .value = .large, .text = "Second" } } }, "Second page"),
            kit.progress(cx, .{ .label = "Copying", .value = 0.4, .value_text = "2 of 5 files" }),
            ui.rich(cx, .{}, &.{ .{ .text = "Read " }, .{ .text = "the guide", .link = 7 }, .{ .text = " first." } }),
            kit.button(cx, .{ .text = "Save", .variant = .primary, .on_click = .on0(cx, self, save) }),
            kit.button(cx, .{ .text = "Never", .disabled = true, .on_click = .on0(cx, self, save) }),
            kit.button(cx, .{ .text = "Ask", .on_click = .on0(cx, self, ask) }),
            kit.list(cx, .{ .list = &self.files, .label = "Files", .count = 3, .row_height = 20, .on_select = .on0(cx, self, picked) }, self, file),
            if (self.asking) kit.modal(cx, .{ .title = "Leave?", .on_close = .on0(cx, self, ask) }, "Nothing is saved.") else null,
        });
    }
};

test "a screen reader hears each control by role, name, value and state" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Page, .{});
    var h: Headless = .init(app, v, .{ 500, 1200 });
    defer h.deinit();
    try h.settle();
    try expectAccess(&h,
        \\window focused
        \\  heading "Settings"
        \\  label "Name"
        \\  text_input "Name" (Shown to others)
        \\  label "Shown to others"
        \\  label "Notes"
        \\  multiline_text_input "Notes"
        \\  label "Password"
        \\  text_input "Password" secret
        \\  checkbox "Wrap" on
        \\  toggle_switch "Sound" off
        \\  label "Theme"
        \\  combo_box "Theme" = "Light" closed
        \\  radio_group "Size"
        \\    radio "Small" on selected
        \\    radio "Large" off
        \\  slider "Volume" = "30 dB" 30 of 0 to 100
        \\  label "Copies"
        \\  spin_button "Copies" = "3" 3 of 0 to 255
        \\  button "Increase"
        \\  button "Decrease"
        \\  tab_list "Pages"
        \\    tab "First"
        \\    tab "Second" selected
        \\  tab_panel "Second"
        \\    label "Second page"
        \\  progress_indicator "Copying" = "2 of 5 files" 40 of 0 to 100
        \\  label "Read the guide first."
        \\    link "the guide"
        \\  button "Save"
        \\  button "Never" disabled
        \\  button "Ask"
        \\  list_box "Files"
        \\    option "File 1" 1/3
        \\    option "File 2" 2/3
        \\    option "File 3" 3/3
        \\
    );
}

test "a screen reader clicks, types, steps and picks" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Page, .{});
    const p = v.get(app).?;
    var h: Headless = .init(app, v, .{ 500, 1200 });
    defer h.deinit();
    try h.settle();

    try h.clickOn(.button, "Save");
    try testing.expectEqual(@as(u32, 1), p.saved);
    try testing.expectError(error.NotThere, h.clickOn(.button, "Never"));
    try testing.expectError(error.NotThere, h.clickOn(.button, "Nowhere"));
    try h.clickOn(.checkbox, "Wrap");
    try testing.expect(!p.wrap);
    try h.clickOn(.radio, "Large");
    try testing.expectEqual(Page.Size.large, p.size);
    try h.act(.slider, "Volume", .more);
    try testing.expectEqual(@as(f32, 35), p.volume);
    try h.act(.spin_button, "Copies", .less);
    const was = p.count;
    try h.act(.button, "Decrease", .click);
    try testing.expectEqual(was - 1, p.count);
    try h.act(.button, "Increase", .click);
    // All that is seen as the field is it, not only its text.
    try testing.expect((try h.access()).find(.text_input, "Name").?.bounds.h > 25);
    try testing.expectEqual(@as(u8, 2), p.count);
    try h.clickOn(.link, "the guide");
    try testing.expectEqual(@as(?u32, 7), p.opened);
    try h.fill(.text_input, "Name", "Kim");
    try testing.expectEqualStrings("Kim", p.name.text());

    // A select's list comes under the window, and picking from it closes it.
    try h.clickOn(.combo_box, "Theme");
    const list = (try h.access()).find(.list_box, "Theme").?;
    try testing.expectEqual(@import("a11y").Tree.window_id, list.parent);
    try h.clickOn(.option, "Dark");
    try testing.expectEqual(Page.Theme.dark, p.theme);
    try testing.expectEqualStrings("Dark", (try h.access()).find(.combo_box, "Theme").?.value);

    // Focus is on the list while its active row moves.
    try h.act(.list_box, "Files", .focus);
    try h.press("down down");
    const tree = try h.access();
    const files = tree.find(.list_box, "Files").?;
    try testing.expectEqual(tree.focus, files.id);
    try testing.expectEqualStrings("File 2", tree.get(files.active.?).?.name);

    try h.clickOn(.button, "Ask");
    const dialog = (try h.access()).find(.dialog, "Leave?").?;
    try testing.expect(dialog.modal);
}

test "a screen reader has an input's lines, words and caret" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Page, .{});
    const p = v.get(app).?;
    var h: Headless = .init(app, v, .{ 500, 1200 });
    defer h.deinit();
    try h.settle();
    try h.fill(.multiline_text_input, "Notes", "Hé you\nthere");
    p.notes.select(8, 10);
    v.notify(app);
    try h.settle();

    const tree = try h.access();
    const notes = tree.find(.multiline_text_input, "Notes").?;
    try testing.expectEqualStrings("Hé you\nthere", notes.value);
    try testing.expectEqual(@as(usize, 2), notes.children.len);
    const first = tree.get(notes.children[0]).?;
    const run = first.role.text_run;
    try testing.expectEqualStrings("Hé you\n", first.value);
    try testing.expectEqualSlices(u8, &.{ 1, 2, 1, 1, 1, 1, 1 }, run.lengths);
    try testing.expectEqualSlices(u8, &.{ 0, 3 }, run.words);
    // Each character starts where the last one ends, and the newline has no width.
    for (run.at[1..], run.at[0..6], run.widths[0..6]) |x, before, w| try testing.expectApproxEqAbs(before + w, x, 0.01);
    try testing.expectEqual(@as(f32, 0), run.widths[6]);
    // "th" is before the caret: bytes 8 to 10.
    const sel = notes.selection.?;
    try testing.expectEqual(notes.children[1], sel.focus.run);
    try testing.expectEqual([2]u32{ 0, 2 }, .{ sel.anchor.index, sel.focus.index });
    try testing.expectEqual(@as(?u32, 10), tree.byteAt(sel.focus));

    // Before the newline is the end of the first line, not the start of the next.
    p.notes.select(7, 7);
    v.notify(app);
    try h.settle();
    const again = try h.access();
    const caret = again.find(.multiline_text_input, "Notes").?.selection.?.focus;
    try testing.expectEqual(notes.children[0], caret.run);
    try testing.expectEqual(@as(u32, 6), caret.index);

    // A password's characters are dots there too.
    try h.fill(.text_input, "Password", "abc");
    try testing.expectEqualStrings("•••", (try h.access()).find(.text_input, "Password").?.value);
}

fn expectAccess(h: *Headless, expected: []const u8) !void {
    const s = try h.accessText(testing.allocator);
    defer testing.allocator.free(s);
    try testing.expectEqualStrings(expected, s);
}

test "an input without a label is named by its placeholder" {
    const Bare = struct {
        field: text.Field = .{},

        pub fn deinit(self: *@This(), app: *App) void {
            self.field.deinit(app.gpa);
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            return ui.div(cx, .{}).child(ui.input(cx, .{ .placeholder = "Search", .style = .{ .width = .px(100), .height = .px(30) } }, &self.field));
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    var h: Headless = .init(app, try app.view(Bare, .{}), .{ 300, 100 });
    defer h.deinit();
    try h.settle();
    try testing.expect((try h.access()).find(.text_input, "Search") != null);
}

test "a Markdown table is read by row and column, and the links in its cells followed" {
    const Page_ = struct {
        followed: bool = false,

        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            return kit.markdown(cx, .{ .source = "| Name | Size |\n|---|--:|\n| [a.zig](a) | 4 KB |\n| **b** | |\n", .on_link = .on(cx, self, follow, .{}) });
        }
        fn follow(self: *@This(), _: *App.EventCx, _: *kit.MarkdownLink) void {
            self.followed = true;
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Page_, .{});
    var h: Headless = .init(app, v, .{ 500, 400 });
    defer h.deinit();
    try h.settle();
    const s = try h.accessText(testing.allocator);
    defer testing.allocator.free(s);
    try testing.expectEqualStrings(
        \\window focused
        \\  table
        \\    row
        \\      column_header "Name"
        \\      column_header "Size"
        \\    row
        \\      cell "a.zig"
        \\        link "a.zig"
        \\      cell "4 KB"
        \\    row
        \\      cell "b"
        \\      cell
        \\
    , s);
    try h.clickOn(.link, "a.zig");
    try testing.expect(v.get(app).?.followed);
}

const Long = struct {
    side: element.Scroll = .{},
    short: element.Scroll = .{},
    files: kit.List = .{},

    pub fn deinit(self: *Long, app: *App) void {
        self.files.deinit(app);
    }

    fn file(_: *Long, cx: *App.RenderCx, r: kit.Row) *element.Element {
        return ui.text(cx, .{}, ui.fmt(cx, "File {d}", .{r.index + 1}));
    }

    pub fn render(self: *Long, cx: *App.RenderCx) *element.Element {
        return ui.div(cx, .{}).children(.{
            ui.div(cx, .{ .scroll = &self.side, .style = .{ .height = .px(100), .overflow = .auto } }).child(ui.div(cx, .{ .style = .{ .height = .px(400) } }).child("Side")),
            ui.div(cx, .{ .scroll = &self.short, .style = .{ .height = .px(100), .overflow = .auto } }).child("Short"),
            kit.list(cx, .{ .list = &self.files, .label = "Files", .count = 1000, .row_height = 20, .style = .{ .height = .px(200) } }, self, file),
        });
    }
};

test "a reader is told what scrolls and how far, and scrolls it" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const view = try app.view(Long, .{});
    const page = view.get(app).?;
    var h: Headless = .init(app, view, .{ 400, 600 });
    defer h.deinit();
    try h.settle();
    const tree = try h.access();
    const files = tree.find(.list, "Files").?;
    try testing.expectEqual([2]f32{ 0, 0 }, files.scroll.?.at);
    try testing.expectApproxEqAbs(19_800, files.scroll.?.max[1], 20);
    const side = tree.find(.scroll_view, "").?;
    try testing.expectEqual(300, side.scroll.?.max[1]);
    // What all shows of is no place of its own.
    var views: u32 = 0;
    for (tree.nodes.items) |n| views += @intFromBool(n.is(.scroll_view));
    try testing.expectEqual(1, views);

    const ids: [2]u64 = .{ files.id, side.id };
    for (ids) |id| try testing.expect(try h.window.act(id, .{ .scroll = .{ 0, 180 } }, h.now_ms));
    try h.settle();
    try testing.expectEqual(180, page.files.scroll.offset[1]);
    try testing.expectEqual(180, page.side.offset[1]);
    try testing.expectEqual(180, (try h.access()).get(ids[0]).?.scroll.?.at[1]);
    try testing.expect(!try h.window.act(ids[1], .{ .scroll = .{ 0, -0.0 } }, h.now_ms));
}
