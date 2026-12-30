//! Keys to what they do: bound actions and sequences, what the focused box does with them, and controls clicked by them.

const std = @import("std");
const core = @import("core");
const element = @import("element");
const Keymap = @import("Keymap.zig");
const editing = @import("editing.zig");
const Input = @import("Input.zig");
const ev = core.event;
const Frame = element.Frame;
const Keystroke = Keymap.Keystroke;

const ContextPath = Input.ContextPath;
const GroupItems = @import("focus.zig").GroupItems;
const bubble = Input.bubble;
const capture = Input.capture;
const dismissTop = @import("dismissing.zig").dismissTop;
const topOf = @import("dismissing.zig").topOf;
const isEscape = @import("dismissing.zig").isEscape;
const groupOf = @import("focus.zig").groupOf;
const inputOf = @import("fields.zig").inputOf;
const lineAction = @import("fields.zig").lineAction;
const modalOf = @import("dismissing.zig").modalOf;
const orderOf = @import("focus.zig").orderOf;
const types = @import("focus.zig").types;
const within = @import("dismissing.zig").within;

/// The keys of a sequence in progress, for a hint of what can follow.
pub fn pendingKeys(self: *const Input) []const Keystroke {
    return self.pending[0..self.pending_len];
}

/// Runs the action's handler nearest the focused element (or the root), bubbling up. A
/// focused input takes the editing actions first.
pub fn dispatch(self: *Input, frame: *const Frame, action: element.Action) bool {
    return dispatchFrom(self, frame, self.focusTarget(frame) orelse return false, action);
}

/// Runs the action's handler nearest the box at hit `at`, bubbling up, as if focus were there.
pub fn dispatchFrom(self: *Input, frame: *const Frame, at: u32, action: element.Action) bool {
    var i = at;
    if (inputOf(frame, i)) |el| {
        // An edit that cannot allocate is dropped, as a frame that cannot is.
        const out = (lineAction(el, self.gpa, action) catch return true) orelse
            editing.apply(el.data.input.field, self.gpa, action, self.clipboard, .of(el.data.input)) catch return true;
        if (out.handled) {
            self.edited(el, out);
            return true;
        }
    }
    while (i != Frame.no_parent) : (i = frame.hits.items[i].parent) if (handlerOn(frame, i, action)) |h| {
        h.call(action);
        return true;
    };
    return self.textAction(frame, action);
}

fn handlerOn(frame: *const Frame, at: u32, action: element.Action) ?element.ActionHandler {
    const el = frame.hits.items[at].el;
    if (el.disabled) return null;
    for (el.eventsOf().actions) |h| if (h.id == action.id) return h;
    return null;
}

/// Whether what Escape is bound to belongs to what is under the topmost overlay, which it closes
/// first.
fn isUnderOverlay(self: *Input, frame: *const Frame, action: element.Action) bool {
    const top = topOf(frame) orelse return false;
    var i = self.focusTarget(frame) orelse return true;
    while (i != Frame.no_parent) : (i = frame.hits.items[i].parent) if (handlerOn(frame, i, action) != null) return !within(frame, i, top);
    return true;
}

/// Whether the key did something; `heard` when a handler only looked at it.
pub fn keyDown(self: *Input, frame: *Frame, k: ev.Key, now_ms: i64, heard: *bool) bool {
    const target = self.focusTarget(frame) orelse return self.textKey(frame, k) or dismissTop(frame, k);
    var ke: element.KeyEvent = .{ .code = k.code, .mods = k.mods, .repeat = k.repeat };
    heard.* = capture(frame, target, "on_key_down_capture", &ke);
    if (!ke.propagate) return true;
    var i = target;
    while (i != Frame.no_parent) : (i = frame.hits.items[i].parent) {
        const el = frame.hits.items[i].el;
        if (el.disabled) continue;
        if (el.eventsOf().on_key_down) |h| {
            h.call(&ke);
            heard.* = true;
            if (!ke.propagate) return true;
        }
    }

    if (controlKey(self, frame, target, k)) return true;
    // A key that types goes to the focused input as text, not to the app's bindings.
    if (inputOf(frame, target) != null and types(k)) {
        clearPending(self);
        return false;
    }
    // AltGr is no modifier of a binding's: what it types is not the key bound alone.
    if (k.typed and !k.mods.alt) return false;
    if (inputOf(frame, target) == null and self.pending_len == 0 and self.textKey(frame, k)) return true;
    var buf: ContextPath = undefined;
    if (keystroke(self, frame, contextPath(frame, target, &buf), Keystroke.of(k), now_ms)) return true;
    if (dismissTop(frame, k)) return true;
    if (!heard.* and inputOf(frame, target) == null and (self.extendText(frame, k, now_ms) catch false)) return true;
    return self.scrollKey(frame, k, now_ms);
}

/// What a focused box offers, kept apart from the frame it came from: its key contexts and
/// the action types handled from it up. A command palette keeps the one from before it took
/// focus, to show the shortcuts and the commands that work there.
pub const Scope = struct {
    names: [16][2]u16 = undefined,
    names_len: u8 = 0,
    bytes: [512]u8 = undefined,
    bytes_len: u16 = 0,
    actions: [128]element.ActionId = undefined,
    actions_len: u8 = 0,
    /// It is an input, which takes the editing actions.
    input: bool = false,
    /// Text is selected, which can be copied.
    selected: bool = false,

    pub fn of(frame: *const Frame, at: u32) Scope {
        var s: Scope = .{ .input = inputOf(frame, at) != null };
        var buf: ContextPath = undefined;
        for (contextPath(frame, at, &buf)) |name| {
            if (s.names_len == s.names.len or s.bytes_len + name.len > s.bytes.len) break;
            @memcpy(s.bytes[s.bytes_len..][0..name.len], name);
            s.names[s.names_len] = .{ s.bytes_len, @intCast(name.len) };
            s.names_len += 1;
            s.bytes_len += @intCast(name.len);
        }
        var i = at;
        while (i != Frame.no_parent) : (i = frame.hits.items[i].parent) {
            const el = frame.hits.items[i].el;
            if (el.disabled) continue;
            for (el.eventsOf().actions) |h| {
                if (s.handles(h.id) or s.actions_len == s.actions.len) continue;
                s.actions[s.actions_len] = h.id;
                s.actions_len += 1;
            }
        }
        return s;
    }

    /// Its key contexts from the root down, as the keymap matches them.
    pub fn path(self: *const Scope, buf: *[16][]const u8) []const []const u8 {
        for (self.names[0..self.names_len], 0..) |n, i| buf[i] = self.bytes[n[0]..][0..n[1]];
        return buf[0..self.names_len];
    }

    /// Whether an action of type `id` would reach a handler.
    pub fn handles(self: *const Scope, id: element.ActionId) bool {
        if (self.input and editing.isOne(id)) return true;
        if (self.selected and (id == element.ActionId.of(editing.Copy) or id == element.ActionId.of(editing.SelectAll))) return true;
        return std.mem.indexOfScalar(element.ActionId, self.actions[0..self.actions_len], id) != null;
    }
};

/// Notes the focused box and its ancestors in `frame`, for `focus_within`; whether they
/// changed. The window calls it before views render, while the last frame's boxes are still
/// theirs, and again once a frame is laid out, for a box that just came.
pub fn notePath(self: *Input, frame: *const Frame) error{OutOfMemory}!bool {
    self.scratch.clearRetainingCapacity();
    if (self.focused != .none) {
        for (frame.hits.items, 0..) |h, at| if (h.el.focusKey() == self.focused) {
            var i: u32 = @intCast(at);
            while (i != Frame.no_parent) : (i = frame.hits.items[i].parent) try self.scratch.append(self.gpa, frame.hits.items[i].el.gid);
            break;
        };
    }
    if (std.mem.eql(u64, self.scratch.items, self.focus_path.items)) return false;
    std.mem.swap(std.ArrayList(u64), &self.scratch, &self.focus_path);
    self.states_version +%= 1;
    return true;
}

/// Notes what the focused box offers, once a frame is laid out.
pub fn keepScope(self: *Input, frame: *const Frame) void {
    self.scope = if (self.focusTarget(frame)) |i| .of(frame, i) else .{};
    self.scope.selected = self.text_selection.area != 0;
}

/// The key contexts from the root down to the box at hit `at`, as the keymap matches them.
pub fn contextPath(frame: *const Frame, at: u32, buf: *ContextPath) []const []const u8 {
    var n: usize = 0;
    var i = at;
    // Inside a modal, the contexts end at it: what is bound behind it does not reach through.
    const trap = modalOf(frame);
    const in_modal = if (trap) |m| within(frame, at, m) else false;
    while (i != Frame.no_parent) : (i = if (in_modal and i == trap.?) Frame.no_parent else frame.hits.items[i].parent) {
        const el = frame.hits.items[i].el;
        if (el.kind == .input and el.data.input.multiline and n < buf.len) {
            buf[n] = editing.area_context;
            n += 1;
        }
        if (el.kind == .input and n < buf.len) {
            buf[n] = editing.context;
            n += 1;
        }
        if (el.eventsOf().key_context) |name| if (n < buf.len) {
            buf[n] = name;
            n += 1;
        };
    }
    std.mem.reverse([]const u8, buf[0..n]);
    return buf[0..n];
}

/// What a key does to the focused control by its role: Enter or Space clicks it, and arrows,
/// Home and End move to another item of its group (picking it in a tab list or radio group).
fn controlKey(self: *Input, frame: *Frame, target: u32, k: ev.Key) bool {
    if (@as(u8, @bitCast(k.mods)) != 0) return false;
    const el = frame.hits.items[target].el;
    // An input types its keys, whatever its role: an editable combo box's Space is a space.
    if (el.disabled or el.kind == .input) return false;
    const role = el.role();
    if (k.code == .enter or k.code == ev.KeyCode.char(' ')) {
        if (!role.activatedBy(if (k.code == .enter) .enter else .space)) return false;
        // Held down, it clicks once.
        if (!k.repeat) activate(frame, target);
        return true;
    }
    const g = role.itemsIn() orelse return false;
    const box = groupOf(frame, target, g) orelse return false;
    const axis = if (frame.hits.items[box].el.role() == .menu_bar) .horizontal else g.axis;
    const Step = enum { prev, next, first, last };
    const step: Step = switch (k.code) {
        .left => if (axis != .vertical) .prev else return false,
        .right => if (axis != .vertical) .next else return false,
        .up => if (axis != .horizontal) .prev else return false,
        .down => if (axis != .horizontal) .next else return false,
        .home => .first,
        .end => .last,
        else => return false,
    };
    const here = el.order;
    var first: ?u32 = null;
    var last: ?u32 = null;
    var before: ?u32 = null;
    var after: ?u32 = null;
    var items: GroupItems = .{ .frame = frame, .box = box, .group = g };
    while (items.next()) |j| {
        const o = orderOf(frame, j);
        if (first == null or o < orderOf(frame, first.?)) first = j;
        if (last == null or o > orderOf(frame, last.?)) last = j;
        if (o < here and (before == null or o > orderOf(frame, before.?))) before = j;
        if (o > here and (after == null or o < orderOf(frame, after.?))) after = j;
    }
    // Past an end it goes around.
    const to = switch (step) {
        .prev => before orelse last,
        .next => after orelse first,
        .first => first,
        .last => last,
    } orelse return false;
    const next = frame.hits.items[to].el;
    if (self.focused != next.focusKey() or !self.focus_visible) self.states_version +%= 1;
    self.focused = next.focusKey();
    self.focus_visible = true;
    _ = frame.scrollIntoView(to, .center_if_needed, null, 0);
    if (g.select) activate(frame, to);
    return true;
}

/// Clicks the box at hit `i`, as a key that activates it does.
pub fn activate(frame: *const Frame, i: u32) void {
    const b = frame.hits.items[i].el.bounds;
    var me: element.MouseEvent = .{ .x = b.x + b.w / 2, .y = b.y + b.h / 2 };
    _ = bubble(frame, i, "on_click", &me);
}

fn keystroke(self: *Input, frame: *Frame, path: []const []const u8, ks: Keystroke, now_ms: i64) bool {
    if (self.pending_len == Keymap.max_keys) clearPending(self);
    var seq: [Keymap.max_keys]Keystroke = undefined;
    @memcpy(seq[0..self.pending_len], self.pending[0..self.pending_len]);
    seq[self.pending_len] = ks;
    const keys = seq[0 .. self.pending_len + 1];
    const m = self.keymap.match(keys, path);
    if (m.longer) {
        self.pending = seq;
        self.pending_len = @intCast(keys.len);
        self.pending_action = if (m.exact) |b| b.action else null;
        self.pending_deadline = now_ms + self.sequence_timeout_ms;
        return true;
    }
    if (m.exact) |b| {
        const sequence = self.pending_len > 0;
        clearPending(self);
        if (!sequence and isEscape(ks.code, ks.mods) and isUnderOverlay(self, frame, b.action)) return false;
        // One key bound to what nothing here handles does what it does unbound.
        if (dispatch(self, frame, b.action) or sequence) return true;
    }
    if (self.pending_len > 0) {
        // The sequence went nowhere: its keys do what they do alone, then this key starts over.
        const a = self.pending_action;
        clearPending(self);
        if (a) |action| _ = dispatch(self, frame, action);
        _ = keystroke(self, frame, path, ks, now_ms);
        return true;
    }
    if (ks.code == .tab and !ks.mods.ctrl and !ks.mods.alt and !ks.mods.super) {
        return self.tab(frame, ks.mods.shift);
    }
    return false;
}

pub fn clearPending(self: *Input) void {
    self.pending_len = 0;
    self.pending_action = null;
}
