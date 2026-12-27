//! Displays the menus set with `App.setMenus`, or custom menus, in the window. On macOS it displays
//! nothing, because the app's menus are in the system menu bar. Actions are dispatched from the
//! element that was focused before the menu opened. Items without a handler are disabled.
//!
//!   kit.menuBar(cx, .{})

const std = @import("std");
const builtin = @import("builtin");
const style = @import("style");
const element = @import("element");
const app_mod = @import("app");
const kit = @import("root.zig");
const menu = @import("menu.zig");
const popup_mod = @import("popup.zig");

const App = app_mod.App;
const Menu = app_mod.Menu;
const ui = element.ui;
const Element = element.Element;
const MouseEvent = element.MouseEvent;
const KeyEvent = element.KeyEvent;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;

pub const Options = struct {
    /// Custom menus to display instead of the app's menus, on all platforms.
    menus: ?[]const Menu = null,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

const Bar = struct {
    popup: popup_mod.Popup = .{ .bar = true },
    /// The menu that is open, or was last.
    at: usize = 0,
    /// A press opened or closed it, whose click is still to come.
    by_press: bool = false,

    fn titleKey(self: *const Bar, i: usize) Element.Key {
        return self.popup.itemKey(0xfffe, i);
    }

    fn open(self: *Bar, cx: *EventCx, i: usize, first: usize) void {
        self.at = i;
        // On from the menu beside it, what had focus before stays noted.
        if (self.popup.open) {
            self.popup.depth = 0;
            cx.focus(self.popup.itemKey(0, first));
            cx.notify();
        } else self.popup.show(cx, first);
    }

    fn pressed(self: *Bar, cx: *EventCx, e: *MouseEvent, i: usize, first: usize) void {
        if (e.button != .left) return;
        e.stop();
        self.by_press = true;
        if (self.popup.open and self.at == i) return self.popup.close(cx, true);
        // The press closed the one beside already, as it is outside its list.
        const from_open = self.popup.out_ms == cx.now();
        const restore = if (from_open) self.popup.restore else cx.window.?.input.focused_before;
        self.open(cx, i, first);
        self.popup.restore = restore;
    }

    fn clicked(self: *Bar, cx: *EventCx, e: *MouseEvent, i: usize, first: usize) void {
        e.stop();
        if (self.by_press) self.by_press = false else self.open(cx, i, first);
    }

    fn entered(self: *Bar, cx: *EventCx, i: usize, first: usize) void {
        if (self.popup.open and self.at != i) self.open(cx, i, first);
    }

    /// Keys on a title, and those its open menu has no use for.
    fn keys(self: *Bar, cx: *EventCx, e: *KeyEvent, i: usize, ends: [2]usize, beside: [2]usize, firsts: [2]usize) void {
        self.by_press = false;
        if (@as(u8, @bitCast(e.mods)) != 0) return;
        switch (e.code) {
            .left, .right => {
                if (!self.popup.open) return;
                const n = @intFromBool(e.code == .right);
                self.open(cx, beside[n], firsts[n]);
            },
            .down, .up => {
                if (self.popup.open) return;
                self.open(cx, i, ends[@intFromBool(e.code == .up)]);
            },
            else => return,
        }
        e.stop();
    }
};

pub fn menuBar(cx: *RenderCx, opts: Options) *Element {
    const l = kit.look(cx);
    const bar = cx.state(Bar, opts.key);
    const native = opts.menus == null and builtin.os.tag == .macos;
    const menus = if (native) &.{} else opts.menus orelse cx.app.menus.bar;
    if (menus.len == 0) return ui.div(cx, .{ .style = .{ .display = .none } });
    const box = ui.div(cx, .{ .key = opts.key, .class = kit.state.classes(cx, &.{&l.menu_bar}, opts.class), .style = opts.style, .a11y = .{ .role = .menu_bar } });
    for (menus, 0..) |m, i| {
        const items = convert(cx, m.items);
        const open = bar.popup.open and bar.at == i;
        const ends = menu.firstLast(items);
        const before = (i + menus.len - 1) % menus.len;
        const after = (i + 1) % menus.len;
        const title = ui.div(cx, .{
            .focus = bar.titleKey(i),
            .class = &.{ &l.menu_title, if (open) &l.menu_title_open else &none },
            .a11y = .{ .role = .menu_item, .label = m.text, .expanded = open },
            .on_mouse_down = .on(cx, bar, Bar.pressed, .{ i, ends[0] }),
            .on_click = .on(cx, bar, Bar.clicked, .{ i, ends[0] }),
            .on_mouse_enter = .on(cx, bar, Bar.entered, .{ i, ends[0] }),
            .on_key_down = .on(cx, bar, Bar.keys, .{ i, ends, [2]usize{ before, after }, [2]usize{ menu.firstLast(convert(cx, menus[before].items))[0], menu.firstLast(convert(cx, menus[after].items))[0] } }),
        }).child(m.text);
        if (open) title.add(menu.list(cx, &bar.popup, items, 0, .{ .side = .bottom, .alignment = .start, .gap = .px(4), .margin = .px(8), .past_window = true }));
        box.add(title);
    }
    return box;
}

const none: style.Style = .{};

fn convert(cx: *RenderCx, items: []const Menu.Item) []const menu.Item {
    const out = cx.build.arena.alloc(menu.Item, items.len) catch {
        cx.build.failed = true;
        return &.{};
    };
    for (items, out) |it, *o| o.* = .{
        .text = it.text,
        .action = it.action,
        .checked = it.checked,
        .disabled = it.disabled,
        .submenu = convert(cx, it.submenu),
        .kind = if (it.kind == .separator) .separator else .item,
    };
    return out;
}
