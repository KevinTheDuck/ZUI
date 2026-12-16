//! Components built on `ui`: controls and menus with their roles, keys, states and a look an app can
//! theme. Each returns its `*Element`, takes `class` and `style` on top of its look, and keeps
//! its value where the app says (see `State`):
//!
//!   kit.button(cx, .{ .text = "Save", .variant = .primary, .on_click = .on0(cx, self, save) })
//!   kit.checkbox(cx, .{ .text = "Wrap lines", .bind = &self.wrap })
//!   kit.segmented(cx, Range, .{ .signal = &self.range, .label = "Range" })

const std = @import("std");
const App = @import("app").App;
const Signal = @import("reactive").Signal;

pub const Look = @import("Look.zig");
pub const state = @import("state.zig");
pub const Change = state.Change;

const button_mod = @import("button.zig");
const check_mod = @import("check.zig");
const choice_mod = @import("choice.zig");
const menu_mod = @import("menu.zig");
const select_mod = @import("select.zig");

pub const ButtonOptions = button_mod.Options;
pub const button = button_mod.button;
pub const CheckOptions = check_mod.Options;
pub const checkbox = check_mod.checkbox;
pub const toggleSwitch = check_mod.toggleSwitch;
pub const ChoiceOptions = choice_mod.Options;
pub const Option = choice_mod.Option;
pub const radioGroup = choice_mod.radioGroup;
pub const segmented = choice_mod.segmented;
pub const MenuItem = menu_mod.Item;
pub const MenuButtonOptions = menu_mod.ButtonOptions;
pub const ContextMenuOptions = menu_mod.ContextOptions;
pub const menuButton = menu_mod.menuButton;
pub const contextMenu = menu_mod.contextMenu;
pub const SelectOptions = select_mod.Options;
pub const select = select_mod.select;

const Installed = struct { look: Signal(*const Look) = .init(&Look.dark) };

/// Makes `to` the look of the kit's components; views showing them render again.
pub fn use(app: *App, to: *const Look) void {
    const in = app.global(Installed) catch return;
    in.look.set(app, to);
}

/// The app's look, as `use` set it.
pub fn look(cx: *App.RenderCx) *const Look {
    const in = cx.app.global(Installed) catch return &Look.dark;
    return in.look.get(cx);
}

test {
    _ = Look;
    _ = state;
    _ = button_mod;
    _ = check_mod;
    _ = choice_mod;
    _ = menu_mod;
    _ = select_mod;
    _ = @import("popup.zig");
}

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
    try testing.expect(std.mem.indexOf(u8, dump, "[switch off]") != null);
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
    try testing.expect((try app.global(Installed)).look.peek() == &Look.light);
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
