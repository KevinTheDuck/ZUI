//! Selecting text outside inputs: by dragging and by keys, scrolling at the edges, and what it says when copied.

const std = @import("std");
const core = @import("core");
const element = @import("element");
const Keymap = @import("Keymap.zig");
const editing = @import("editing.zig");
const Input = @import("Input.zig");
const ev = core.event;
const Frame = element.Frame;
const Keystroke = Keymap.Keystroke;
const text_select = element.selecting;

const Error = Input.Error;
const bubble = Input.bubble;
const hitOf = Input.hitOf;
const userScrolls = @import("scrolling.zig").userScrolls;

/// A left press on `hit` outside inputs: on selectable text it starts a selection, or with
/// Shift extends the one there; elsewhere the selection stays.
pub fn pressText(self: *Input, frame: *const Frame, hit: u32, b: ev.Button) Error!void {
    const area = frame.hits.items[text_select.areaAt(frame, hit) orelse return].el;
    const s = &self.text_selection;
    try self.text_items.collect(self.gpa, frame, area);
    const extend = b.mods.shift and s.area == area.gid and self.text_items.load(s);
    self.text_items.sel.press(.{ b.x, b.y }, b.clicks, extend);
    s.area = area.gid;
    self.text_items.store(s);
    self.text_pressed = true;
}

/// Moves the selection's focus with a drag; whether it changed.
pub fn dragText(self: *Input, frame: *const Frame, x: f32, y: f32) Error!bool {
    const s = &self.text_selection;
    const area = hitOf(frame, s.area) orelse return false;
    try self.text_items.collect(self.gpa, frame, frame.hits.items[area].el);
    if (!self.text_items.load(s)) return false;
    const before = s.focus;
    self.text_items.sel.drag(.{ x, y });
    self.text_items.store(s);
    return s.focus.gid != before.gid or s.focus.index != before.index;
}

/// How often a selection dragged past its scroll box scrolls it, and how fast: per second, this
/// many times how far past it the pointer is.
pub const text_scroll_step_ms = 16;

const text_scroll_rate = 10;

/// Scrolls the box around the selection's start toward a pointer dragged past its edges, and
/// extends the selection there; whether it scrolled.
pub fn scrollText(self: *Input, frame: *Frame, p: [2]f32, now_ms: i64) Error!bool {
    const s = &self.text_selection;
    const selecting = if (self.pressed == .left) self.selecting else null;
    var start = if (selecting) |q| hitOf(frame, q.gid) else if (s.dragging) hitOf(frame, s.anchor.gid) else null;
    // An input that does not scroll keeps its caret in view by itself.
    if (selecting != null) if (start) |at| if (!Frame.isScroller(frame.hits.items[at].el.computed)) {
        start = null;
    };
    var i = start orelse {
        self.text_scrolled_ms = 0;
        return false;
    };
    const el, const box = while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        const h = frame.hits.items[i];
        const c = h.el.computed;
        if (Frame.isScroller(c) and (userScrolls(c.overflow_x) or userScrolls(c.overflow_y))) {
            const t = h.inverse.invert() orelse break .{ h.el, h.bounds };
            break .{ h.el, t.mapBounds(h.bounds) };
        }
    } else .{ null, frame.viewportBounds() };
    const past: [2]f32 = .{ beyond(p[0], box.x, box.w), beyond(p[1], box.y, box.h) };
    if (past[0] == 0 and past[1] == 0) {
        self.text_scrolled_ms = 0;
        return false;
    }
    const dt: f32 = if (self.text_scrolled_ms == 0) text_scroll_step_ms else @floatFromInt(std.math.clamp(now_ms - self.text_scrolled_ms, 0, 100));
    self.text_scrolled_ms = @max(now_ms, 1);
    const d: [2]f32 = .{ past[0] * text_scroll_rate * dt / 1000, past[1] * text_scroll_rate * dt / 1000 };
    const target = if (el) |e| frame.scrollOf(e) else &frame.viewport;
    const c = if (el) |e| e.computed else null;
    const moved = target.by(if (c == null or userScrolls(c.?.overflow_x)) d[0] else 0, if (c == null or userScrolls(c.?.overflow_y)) d[1] else 0);
    if (moved) if (selecting) |q| self.dragSelect(frame, q, p[0], p[1]) else {
        _ = try dragText(self, frame, p[0], p[1]);
    };
    return moved;
}

/// How far `v` is outside `[at, at + len]`: negative before it, positive after.
fn beyond(v: f32, at: f32, len: f32) f32 {
    if (v < at) return v - at;
    if (v > at + len) return v - (at + len);
    return 0;
}

/// Ends the selection, telling the box told of it.
pub fn clearText(self: *Input, frame: *const Frame) Error!void {
    if (self.text_selection.area == 0) return;
    self.text_selection.clear();
    try tellSelect(self, frame);
}

/// The selected text, owned by the caller; empty when nothing is selected.
pub fn selectedText(self: *Input, frame: *const Frame, gpa: std.mem.Allocator) Error![]u8 {
    if (!try loadText(self, frame)) return gpa.alloc(u8, 0);
    return self.text_items.sel.text(gpa);
}

/// Clears the text selection from code, as after acting on it.
pub fn clearSelection(self: *Input) void {
    self.text_selection.clear();
    self.text_told = 0;
    self.states_version +%= 1;
}

/// Gathers the selection's text from the frame; false when nothing is selected there.
fn loadText(self: *Input, frame: *const Frame) Error!bool {
    const s = &self.text_selection;
    if (!s.active()) return false;
    const area = hitOf(frame, s.area) orelse return false;
    try self.text_items.collect(self.gpa, frame, frame.hits.items[area].el);
    return self.text_items.load(s);
}

/// Tells `on_select` of the selection: from the text box it starts in, or, cleared, from the
/// one told last.
pub fn tellSelect(self: *Input, frame: *const Frame) Error!void {
    if (try loadText(self, frame)) {
        const txt = try self.text_items.sel.text(self.gpa);
        defer self.gpa.free(txt);
        self.putPrimary(txt);
        var e: element.SelectEvent = .{ .text = txt, .bounds = try self.text_items.sel.bounds(self.gpa) };
        // The text may have shrunk under it, to an empty selection.
        const r = self.text_items.sel.range() orelse return;
        const from = self.text_items.gids.items[r[0].item];
        self.text_told = from;
        if (hitOf(frame, from)) |i| _ = bubble(frame, i, "on_select", &e);
    } else if (self.text_told != 0) {
        const told = self.text_told;
        self.text_told = 0;
        var e: element.SelectEvent = .{ .text = "", .bounds = null };
        if (hitOf(frame, told)) |i| _ = bubble(frame, i, "on_select", &e);
    }
}

/// The selection's keys, outside inputs: copy, and select all of its area.
pub fn textKey(self: *Input, frame: *const Frame, k: ev.Key) bool {
    const s = &self.text_selection;
    if (s.area == 0) return false;
    const b = self.keymap.match(&.{Keystroke.of(k)}, &.{text_select.context}).exact orelse return false;
    return textAction(self, frame, b.action);
}

pub fn textAction(self: *Input, frame: *const Frame, action: element.Action) bool {
    const s = &self.text_selection;
    if (s.area == 0) return false;
    if (action.as(editing.Copy) != null) {
        const txt = selectedText(self, frame, self.gpa) catch return true;
        defer self.gpa.free(txt);
        if (txt.len > 0) if (self.clipboard) |cb| cb.set(cb.ctx, self.gpa, txt) catch {};
        return txt.len > 0;
    }
    if (action.as(editing.SelectAll) != null) {
        const area = hitOf(frame, s.area) orelse return false;
        self.text_items.collect(self.gpa, frame, frame.hits.items[area].el) catch return false;
        self.text_items.sel.selectAll();
        self.text_items.store(s);
        s.dragging = false;
        tellSelect(self, frame) catch {};
        return true;
    }
    return false;
}

/// The keys that move the end of the selection, once nothing else took them.
pub fn extendText(self: *Input, frame: *Frame, k: ev.Key, now_ms: i64) Error!bool {
    const s = &self.text_selection;
    const area = hitOf(frame, if (s.area == 0) return false else s.area) orelse return false;
    const b = self.keymap.match(&.{Keystroke.of(k)}, &.{text_select.context}).exact orelse return false;
    const across = b.action.as(editing.Move);
    const line = b.action.as(editing.MoveVertically);
    if (across == null and (line == null or line.?.page)) return false;
    try self.text_items.collect(self.gpa, frame, frame.hits.items[area].el);
    const items = &self.text_items;
    if (!(if (across) |m| items.extend(s, m.by, m.forward) else items.extendLine(s, line.?.down))) return false;
    if (items.sel.focusCaret()) |at| if (hitOf(frame, s.focus.gid)) |i| {
        _ = frame.scrollToShow(i, at, .nearest, null, now_ms);
    };
    try tellSelect(self, frame);
    return true;
}
