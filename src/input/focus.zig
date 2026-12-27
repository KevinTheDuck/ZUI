//! Where focus is and goes: by press, by key, by Tab in order, and in groups of controls.

const core = @import("core");
const element = @import("element");
const Input = @import("Input.zig");
const ev = core.event;
const Frame = element.Frame;
const Element = element.Element;

const hitOf = Input.hitOf;
const hitOfKey = Input.hitOfKey;
const modalOf = @import("dismissing.zig").modalOf;
const within = @import("dismissing.zig").within;

pub fn focus(self: *Input, name: Element.Key) void {
    if (self.focused != name) self.states_version +%= 1;
    self.focused = name;
    self.reveal = true;
    self.keyboard_away = .none;
}

/// Gives focus back to `name`, whose on-screen keyboard stays away until a finger is on it.
pub fn refocus(self: *Input, name: Element.Key) void {
    if (self.focused == name) return;
    focus(self, name);
    self.keyboard_away = name;
}

pub fn blur(self: *Input) void {
    if (self.focused != .none or self.focus_visible) self.states_version +%= 1;
    self.focused = .none;
    self.focus_visible = false;
}

/// Gives the box at hit `i` focus, shown as focus from the keyboard is, and brings it in view;
/// false when it takes none.
pub fn focusOn(self: *Input, frame: *Frame, i: u32) bool {
    const key = frame.hits.items[i].el.focusKey();
    if (key == .none) return false;
    if (self.focused != key or !self.focus_visible) self.states_version +%= 1;
    self.focused = key;
    self.focus_visible = true;
    self.keyboard_away = .none;
    _ = frame.scrollIntoView(i, .center_if_needed, null, 0);
    return true;
}

/// Tells the box that lost focus, then the one that has it once it is painted; whether a
/// handler ran.
pub fn tellFocus(self: *Input, frame: *const Frame) bool {
    var ran = false;
    const caret_gid = if (self.focused == .none) 0 else if (focusedHit(frame, self.focused)) |el|
        (if (el.kind == .input and !el.disabled) el.gid else 0)
    else if (hitOf(frame, self.caret_gid) != null)
        // Focus is on its way to a box not painted yet.
        self.caret_gid
    else
        0;
    if (caret_gid != self.caret_gid) {
        // What an IME was composing in the input left goes with it.
        if (self.caret_gid != 0) if (hitOf(frame, self.caret_gid)) |i| if (frame.hits.items[i].el.kind == .input) {
            frame.hits.items[i].el.data.input.field.composing.clearRetainingCapacity();
        };
        self.caret_gid = caret_gid;
        self.caret_since = self.now_ms;
        ran = true;
    }
    if (self.focus_told != .none and self.focus_told != self.focused) {
        if (focusedIndex(frame, self.focus_told)) |i| {
            var e: element.FocusEvent = .{};
            if (frame.hits.items[i].el.eventsOf().on_blur) |h| {
                h.call(&e);
                ran = true;
            }
            ran = bubbleFocus(frame, i, "on_focus_out", &e) or ran;
        }
        self.focus_told = .none;
    }
    if (self.focused != .none and self.focus_told != self.focused) {
        const i = focusedIndex(frame, self.focused) orelse return ran;
        self.focus_told = self.focused;
        var e: element.FocusEvent = .{ .visible = self.focus_visible };
        if (frame.hits.items[i].el.eventsOf().on_focus) |h| {
            h.call(&e);
            ran = true;
        }
        ran = bubbleFocus(frame, i, "on_focus_in", &e) or ran;
    }
    return ran;
}

fn focusedIndex(frame: *const Frame, key: Element.Key) ?u32 {
    for (frame.hits.items, 0..) |h, i| if (h.el.focusKey() == key) return @intCast(i);
    return null;
}

/// Whether focus is on another box in the parent of the one with focus key `key`: a button
/// beside an input in the box drawn around both.
pub fn focusBeside(self: *const Input, frame: *const Frame, key: Element.Key) bool {
    if (self.focused == .none or self.focused == key) return false;
    const box = frame.hits.items[focusedIndex(frame, key) orelse return false].parent;
    const at = focusedIndex(frame, self.focused) orelse return false;
    return box != Frame.no_parent and at != box and within(frame, at, box);
}

/// Whether focus is in the box `el`, or on its way to a box not painted yet: a popup of its own.
pub fn focusIn(self: *const Input, frame: *const Frame, el: *const Element) bool {
    if (self.focused == .none) return false;
    const at = focusedIndex(frame, self.focused) orelse return true;
    for (frame.hits.items, 0..) |h, i| if (h.el == el) return within(frame, at, @intCast(i));
    return false;
}

/// Calls `field` on hit `start` and the boxes around it, as focus events bubble.
fn bubbleFocus(frame: *const Frame, start: u32, comptime field: []const u8, e: *element.FocusEvent) bool {
    var ran = false;
    var i = start;
    while (i != Frame.no_parent) : (i = frame.hits.items[i].parent) {
        const el = frame.hits.items[i].el;
        if (el.disabled) continue;
        if (@field(el.eventsOf(), field)) |h| {
            h.call(e);
            ran = true;
        }
    }
    return ran;
}

fn focusedHit(frame: *const Frame, key: Element.Key) ?*const Element {
    for (frame.hits.items) |h| if (h.el.focusKey() == key) return h.el;
    return null;
}

/// A press focuses the nearest focusable box around it, or takes focus away.
pub fn focusAt(self: *Input, frame: *const Frame, hit: ?u32) void {
    var i = hit orelse Frame.no_parent;
    while (i != Frame.no_parent) : (i = frame.hits.items[i].parent) {
        const el = frame.hits.items[i].el;
        const fk = el.focusKey();
        if (fk != .none and !el.disabled) {
            // Inputs show focus however it came, as `:focus-visible` matches them.
            const visible = el.kind == .input;
            if (self.focused != fk or self.focus_visible != visible) self.states_version +%= 1;
            self.focused = fk;
            self.focus_visible = visible;
            self.keyboard_away = .none;
            return;
        }
    }
    blur(self);
}

/// The focused box, or the root when nothing is focused.
pub fn focusTarget(self: *const Input, frame: *const Frame) ?u32 {
    return hitOfKey(frame, self.focused);
}

/// The nearest box around hit `i` that groups items like it.
pub fn groupOf(frame: *const Frame, i: u32, g: element.A11y.Role.Group) ?u32 {
    var p = frame.hits.items[i].parent;
    while (p != Frame.no_parent) : (p = frame.hits.items[p].parent) {
        if (g.holds(frame.hits.items[p].el.role())) return p;
    }
    return null;
}

/// The enabled items of the group at hit `box`, as painted: `orderOf` puts them in tree order.
pub const GroupItems = struct {
    frame: *const Frame,
    box: u32,
    group: element.A11y.Role.Group,
    at: u32 = 0,

    pub fn next(self: *GroupItems) ?u32 {
        const hits = self.frame.hits.items;
        while (self.at < hits.len) {
            const j = self.at;
            self.at += 1;
            const el = hits[j].el;
            if (el.disabled or el.focusKey() == .none) continue;
            const g = el.role().itemsIn() orelse continue;
            if (g.roles.ptr == self.group.roles.ptr and groupOf(self.frame, j, g) == self.box) return j;
        }
        return null;
    }
};

pub fn orderOf(frame: *const Frame, i: u32) u32 {
    return frame.hits.items[i].el.order;
}

/// Whether Tab stops at hit `i`: once in a group of items, at the one last focused, else the
/// one picked, else the first.
fn tabStop(self: *const Input, frame: *const Frame, i: u32) bool {
    const g = frame.hits.items[i].el.role().itemsIn() orelse return true;
    const box = groupOf(frame, i, g) orelse return true;
    var first: ?u32 = null;
    var picked: ?u32 = null;
    var items: GroupItems = .{ .frame = frame, .box = box, .group = g };
    while (items.next()) |j| {
        const el = frame.hits.items[j].el;
        if (self.focused != .none and el.focusKey() == self.focused) return j == i;
        const on = el.selected or (if (el.a11y) |a| a.toggled == .on else false);
        if (on and (picked == null or el.order < orderOf(frame, picked.?))) picked = j;
        if (first == null or el.order < orderOf(frame, first.?)) first = j;
    }
    return i == (picked orelse first orelse return true);
}

/// Whether the key types a character: a printable key with no modifier but Shift, or one
/// that AltGr or Option makes another character of.
pub fn types(k: ev.Key) bool {
    if (k.typed) return true;
    if (k.mods.ctrl or k.mods.alt or k.mods.super) return false;
    const c = @backingInt(k.code);
    return c >= 0x20 and c < 0x7f or c >= 0xa0 and c < 0x40000000;
}

/// Moves focus to the next focusable box in tab order (or the previous), wrapping around,
/// and scrolls it into view as Blink does for focus. False when it left the window.
pub fn tab(self: *Input, frame: *Frame, back: bool) bool {
    const trap = modalOf(frame);
    var best: ?*const Element = null;
    var first: ?*const Element = null;
    var best_i: u32 = 0;
    var first_i: u32 = 0;
    var cur_order: ?u32 = null;
    if (self.focused != .none) {
        for (frame.hits.items) |h| if (h.el.focusKey() == self.focused) {
            cur_order = h.el.order;
        };
    }
    for (frame.hits.items, 0..) |h, i| {
        const el = h.el;
        if (el.focusKey() == .none or el.disabled) continue;
        if (trap) |t| if (!within(frame, @intCast(i), t)) continue;
        // A dialog takes focus as it opens, not by Tab, as `tabindex="-1"` does.
        if (el.role() == .dialog or el.role() == .alert_dialog) continue;
        if (el.focusKey() != self.focused and !tabStop(self, frame, @intCast(i))) continue;
        // The first in the direction of travel, for wrapping around.
        if (first == null or (if (back) el.order > first.?.order else el.order < first.?.order)) {
            first = el;
            first_i = @intCast(i);
        }
        const c = cur_order orelse continue;
        const ahead = if (back) el.order < c else el.order > c;
        if (ahead and (best == null or (if (back) el.order > best.?.order else el.order < best.?.order))) {
            best = el;
            best_i = @intCast(i);
        }
    }
    if (self.tab_leaves and trap == null and best == null and (cur_order != null or first == null)) {
        if (self.focused != .none) self.states_version +%= 1;
        self.focused = .none;
        return false;
    }
    if (best orelse first) |el| {
        const fk = el.focusKey();
        if (self.focused != fk or !self.focus_visible) self.states_version +%= 1;
        self.focused = fk;
        self.focus_visible = true;
        _ = frame.scrollIntoView(if (best != null) best_i else first_i, .center_if_needed, null, 0);
    }
    return true;
}

/// How a box asked for by key comes into view.
pub const Reveal = struct {
    alignment: Frame.Align = .nearest,
    /// Scrolls there smoothly rather than at once.
    smooth: bool = false,
};

/// Scrolls the focused box into view, after `focus` moved focus from code; whether anything
/// moved. The window calls it once the frame that has the box is laid out.
pub fn revealFocus(self: *Input, frame: *Frame, now_ms: i64) bool {
    var moved = false;
    if (self.reveal) {
        self.reveal = false;
        if (self.focused != .none) for (frame.hits.items, 0..) |h, i| if (h.el.focusKey() == self.focused) {
            moved = frame.scrollIntoView(@intCast(i), .center_if_needed, null, 0);
            break;
        };
    }
    if (self.reveal_key != .none) {
        const key = self.reveal_key;
        self.reveal_key = .none;
        for (frame.hits.items, 0..) |h, i| if (h.el.key == key or h.el.focusKey() == key) {
            const how = self.reveal_how;
            moved = frame.scrollIntoView(@intCast(i), how.alignment, if (how.smooth and self.smooth_scroll) .keyboard else null, now_ms) or moved;
            break;
        };
    }
    return moved;
}

const std = @import("std");
const Keymap = @import("Keymap.zig");
const testing = std.testing;
const text = @import("text");
const press = Input.press;
const Scroller = Input.Scroller;

test "tabbing scrolls the focused box into view as Blink does" {
    const gpa = testing.allocator;
    var keymap: Keymap = .init(gpa);
    defer keymap.deinit();
    var input: Input = .init(gpa, &keymap);
    defer input.deinit();
    var h: Scroller = .{ .arena = .init(gpa), .fonts = try text.Fonts.init(gpa), .frame = .init(gpa), .focusable = true };
    defer h.deinit();
    try h.render(&input);

    // Shown rows stay put, a partly hidden one comes to the nearest edge, and a hidden one
    // is centered.
    const want = [_]f32{ 0, 0, 20, 90 };
    for (want, 0..) |off, i| {
        _ = try input.handle(&h.frame, press(.tab, .{}), 0);
        try testing.expectEqual(Element.Key.of(i), input.focused);
        try testing.expectEqual(off, h.offset());
        try h.render(&input);
    }
    // Centering stays within the content.
    h.scroll().to(0, 300);
    try h.render(&input);
    _ = try input.handle(&h.frame, press(.tab, .{ .shift = true }), 0);
    try testing.expectEqual(Element.Key.of(2), input.focused);
    try testing.expectEqual(@as(f32, 50), h.offset());

    // Focus from code is revealed once a frame has the box.
    input.focus(.of(9));
    try h.render(&input);
    try testing.expect(input.revealFocus(&h.frame, 0));
    try testing.expectEqual(@as(f32, 300), h.offset());
}
