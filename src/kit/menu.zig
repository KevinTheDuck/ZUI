//! Menus opened by a button (`menuButton`) or by right-clicking an area (`contextMenu`). Submenus
//! can be nested up to four levels.
//!
//!   kit.menuButton(cx, .{ .button = .{ .text = "Sort" }, .items = &.{
//!       .{ .text = "Newest", .on_click = .on(cx, self, sort, .{.newest}) },
//!       .{ .text = "Rename", .action = .of(Rename{}) },
//!       .separator,
//!       .{ .text = "More", .submenu = &.{ .{ .text = "By size", ... } } },
//!   } })

const std = @import("std");
const scene = @import("scene");
const style = @import("style");
const element = @import("element");
const App = @import("app").App;
const Look = @import("Look.zig");
const kit = @import("root.zig");
const state = @import("state.zig");
const popup_mod = @import("popup.zig");
const Input = @import("input").Input;

const ui = element.ui;
const Element = element.Element;
const Handler = element.Handler;
const MouseEvent = element.MouseEvent;
const KeyEvent = element.KeyEvent;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;
const Popup = popup_mod.Popup;

pub const Item = struct {
    text: []const u8 = "",
    icon: ?*const scene.Icon = null,
    /// The shortcut displayed at the end of the item, such as "Ctrl+S". Defaults to the key bound
    /// to `action`.
    shortcut: []const u8 = "",
    on_click: ?Handler(MouseEvent) = null,
    /// The action to dispatch, starting from the element that contains the menu.
    action: ?element.Action = null,
    /// Makes the item checkable and sets its state.
    checked: ?bool = null,
    danger: bool = false,
    disabled: bool = false,
    submenu: []const Item = &.{},
    kind: Kind = .item,

    pub const Kind = enum { item, separator, heading };
    pub const separator: Item = .{ .kind = .separator };

    /// A label for the items that follow.
    pub fn heading(text: []const u8) Item {
        return .{ .kind = .heading, .text = text };
    }

    fn focusable(it: Item) bool {
        return it.kind == .item and !it.disabled;
    }
};

pub const ButtonOptions = struct {
    /// The button that opens the menu. Its `on_click` is ignored.
    button: kit.ButtonOptions = .{},
    items: []const Item,
    side: element.Overlay.Side = .bottom,
    alignment: element.Overlay.Align = .start,
};

pub fn menuButton(cx: *RenderCx, opts: ButtonOptions) *Element {
    const p = cx.state(Popup, opts.button.key);
    var b = opts.button;
    if (b.focus == .none) b.focus = p.buttonKey();
    p.button = b.focus;
    const ends = firstLast(opts.items);
    b.expanded = p.open;
    b.on_click = .on(cx, p, popup_mod.toggle, .{ends[0]});
    b.on_key_down = .on(cx, p, popup_mod.buttonKeys, .{ ends[0], ends[1] });
    const el = kit.button(cx, b);
    if (p.open) el.add(list(cx, p, opts.items, 0, .{ .side = opts.side, .alignment = opts.alignment, .gap = .px(4), .margin = .px(8), .past_window = true }));
    return el;
}

pub const ContextOptions = struct {
    items: []const Item,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// A container that opens a menu when it is right-clicked. Add content as with `ui.div`.
pub fn contextMenu(cx: *RenderCx, opts: ContextOptions) *Element {
    const p = cx.state(Popup, opts.key);
    p.button = .none;
    const region = ui.div(cx, .{ .key = opts.key, .class = opts.class, .style = opts.style, .on_context_menu = .on(cx, p, openAt, .{firstLast(opts.items)[0]}) });
    if (p.open) if (p.at) |at| region.add(list(cx, p, opts.items, 0, .{ .anchor = .{ .point = at }, .margin = .px(8), .past_window = true }));
    return region;
}

fn openAt(p: *Popup, cx: *EventCx, e: *MouseEvent, first: usize) void {
    p.at = .{ e.x, e.y };
    p.show(cx, first);
    e.stop();
}

/// The indices of the first and last items focus can go to.
pub fn firstLast(items: []const Item) [2]usize {
    var out: [2]usize = .{ 0, 0 };
    var seen = false;
    for (items, 0..) |it, i| if (it.focusable()) {
        if (!seen) out[0] = i;
        out[1] = i;
        seen = true;
    };
    return out;
}

pub fn list(cx: *RenderCx, p: *Popup, items: []const Item, depth: u8, overlay: element.Overlay) *Element {
    const l = kit.look(cx);
    // In a small window it can open past the edge.
    const room = cx.build.arena.create(style.Style) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
    room.* = .{ .max_height = .px(@max(360, cx.windowSize()[1] - 16)) };
    const box = ui.div(cx, .{
        .overlay = overlay,
        .class = &.{ room, &l.menu },
        .a11y = .{ .role = .menu },
        .on_dismiss = .on(cx, p, popup_mod.dismissed, .{depth}),
        .on_key_down = .on(cx, p, menuKeys, .{depth}),
        // Its clicks stay in it, not reaching the button or region it is in.
        .on_click = .on0(cx, p, stop),
        .on_context_menu = .on0(cx, p, stop),
    });
    const lead = for (items) |it| {
        if (it.icon != null or it.checked != null) break true;
    } else false;
    for (items, 0..) |it, i| switch (it.kind) {
        .separator => box.add(ui.div(cx, .{ .class = &.{&l.menu_separator}, .a11y = .{ .role = .separator } })),
        .heading => box.add(ui.div(cx, .{ .class = &.{&l.menu_heading} }).child(it.text)),
        .item => box.add(item(cx, l, p, it, depth, @intCast(i), lead)),
    };
    return box;
}

fn item(cx: *RenderCx, l: *const Look, p: *Popup, it: Item, depth: u8, i: u16, lead: bool) *Element {
    const has_sub = it.submenu.len > 0 and depth + 1 < popup_mod.max_depth;
    const open = has_sub and p.subOpen(depth, i);
    const parts = [_]*const style.Style{ &l.menu_item, if (it.danger) &l.menu_item_danger else &none, if (open) &l.menu_item_open else &none };
    // One with nothing to pick keeps focus on the item that opens it.
    const first = firstLast(it.submenu)[0];
    const enter: ?usize = if (has_sub and it.submenu[first].focusable()) first else null;
    const keys = if (has_sub) null else shortcutOf(cx, it);
    const row = ui.div(cx, .{
        .focus = p.itemKey(depth, i),
        .class = &parts,
        .disabled = it.disabled or (p.bar and !has_sub and it.action != null and !handled(cx, it.action.?)),
        .a11y = .{
            .role = if (it.checked != null) .menu_item_checkbox else .menu_item,
            // Not its keys too.
            .label = if (keys != null) it.text else null,
            .toggled = if (it.checked) |c| (if (c) .on else .off) else null,
            .expanded = if (has_sub) open else null,
        },
        .on_click = if (has_sub) .on(cx, p, openSub, .{ depth, i, enter }) else .on(cx, p, picked, .{ it.on_click, it.action, p.itemKey(depth, i) }),
        .on_mouse_enter = .on(cx, p, hovered, .{ depth, i, has_sub }),
        .on_key_down = if (has_sub) .on(cx, p, subKeys, .{ depth, i, enter }) else null,
    });
    if (lead) {
        const slot = ui.div(cx, .{ .class = &.{&l.menu_lead} });
        if (it.checked orelse false) slot.add(ui.icon(cx, .{}, l.check_icon, .px(14))) else if (it.icon) |ic| slot.add(ui.icon(cx, .{}, ic, .px(16)));
        row.add(slot);
    }
    row.add(ui.div(cx, .{ .style = .{ .flex_grow = 1 } }).child(it.text));
    if (has_sub) {
        row.add(ui.div(cx, .{ .class = &.{&l.menu_end} }).child(ui.icon(cx, .{}, l.right_icon, .px(14))));
        if (open) row.add(list(cx, p, it.submenu, depth + 1, .{ .side = .right, .gap = .px(6), .margin = .px(8), .past_window = true }));
    } else if (keys) |s| row.add(ui.div(cx, .{ .class = &.{&l.menu_end} }).child(s));
    return row;
}

fn handled(cx: *RenderCx, action: element.Action) bool {
    const around = cx.app.global(popup_mod.Around) catch return true;
    return around.scope.handles(action.id);
}

fn shortcutOf(cx: *RenderCx, it: Item) ?[]const u8 {
    if (it.shortcut.len > 0) return it.shortcut;
    const around = cx.app.global(popup_mod.Around) catch return null;
    var path: [16][]const u8 = undefined;
    const b = cx.app.keymap.bindingFor(it.action orelse return null, around.scope.path(&path)) orelse return null;
    return ui.fmt(cx, "{f}", .{b.*});
}

/// The menu closes first, so what the item does finds focus where it was and may move it.
fn picked(p: *Popup, cx: *EventCx, e: *MouseEvent, on_click: ?Handler(MouseEvent), action: ?element.Action, key: Element.Key) void {
    e.stop();
    p.close(cx, true);
    if (on_click) |h| h.call(e);
    const w = cx.window orelse return;
    const a = action orelse return;
    const at = Input.hitOfKey(&w.frame, if (p.bar) p.restore else key) orelse return;
    if (w.input.dispatchFrom(&w.frame, at, a)) w.dirty = true;
}

const none: style.Style = .{};

fn stop(_: *Popup, e: *MouseEvent) void {
    e.stop();
}

fn openSub(p: *Popup, cx: *EventCx, e: *MouseEvent, depth: u8, i: u16, first: ?usize) void {
    p.openSub(cx, depth, i, first);
    e.stop();
}

/// The pointer moves focus with it, and opens the submenu of the item it is over, closing
/// any other.
fn hovered(p: *Popup, cx: *EventCx, depth: u8, i: u16, has_sub: bool) void {
    cx.focus(p.itemKey(depth, i));
    if (has_sub) {
        if (!p.subOpen(depth, i)) p.openSub(cx, depth, i, null);
    } else p.closeFrom(cx, depth);
}

/// Right opens an item's submenu, with focus on its first item.
fn subKeys(p: *Popup, cx: *EventCx, e: *KeyEvent, depth: u8, i: u16, first: ?usize) void {
    if (e.code != .right or @as(u8, @bitCast(e.mods)) != 0) return;
    p.openSub(cx, depth, i, first);
    e.stop();
}

/// Left closes a submenu, with focus back on its item; Tab leaves the menu.
fn menuKeys(p: *Popup, cx: *EventCx, e: *KeyEvent, depth: u8) void {
    if (@as(u8, @bitCast(e.mods)) != 0) return;
    switch (e.code) {
        .left => if (depth > 0) {
            p.closeFrom(cx, depth - 1);
            cx.focus(p.itemKey(depth - 1, p.path[depth - 1]));
            e.stop();
        },
        .right => if (!p.bar) e.stop(),
        .tab => popup_mod.tabOut(p, cx, e),
        else => {},
    }
}
