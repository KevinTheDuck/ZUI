//! Pointer and caret in text inputs: placing the caret, selecting by dragging, the primary selection.

const std = @import("std");
const core = @import("core");
const element = @import("element");
const editing = @import("editing.zig");
const scene = @import("scene");
const text = @import("text");
const Input = @import("Input.zig");
const ev = core.event;
const Frame = element.Frame;
const Element = element.Element;

const Error = Input.Error;
const blink_for_ms = Input.blink_for_ms;
const blink_ms = Input.blink_ms;
const hitOf = Input.hitOf;

/// A drag selecting in an input, by characters, words or lines, from what it started on.
pub const Selecting = struct {
    gid: u64,
    by: enum { char, word, line },
    from: [2]u32,

    fn around(self: Selecting, f: *const text.Field, i: u32) [2]u32 {
        return switch (self.by) {
            .char => .{ i, i },
            .word => f.wordAt(i),
            .line => f.lineAt(i),
        };
    }
};

/// The focused input and whether its caret shows at `now_ms`, for the frame drawn then.
pub fn caretAt(self: *Input, now_ms: i64) Frame.Caret {
    if (self.caret_gid == 0) return .{};
    self.caret_drawn = caretOn(self, now_ms);
    return .{ .gid = self.caret_gid, .on = self.caret_drawn };
}

pub fn caretOn(self: *const Input, now_ms: i64) bool {
    const t = now_ms - self.caret_since;
    return !self.away and (t >= blink_for_ms or @mod(@divFloor(t, blink_ms), 2) == 0);
}

/// The focused input's caret in window coordinates, by the last paint, for the IME.
pub fn caretRect(self: *const Input, frame: *const Frame) ?scene.Bounds {
    if (self.caret_gid == 0) return null;
    const i = hitOf(frame, self.caret_gid) orelse return null;
    const hit = frame.hits.items[i];
    const at = element.TextInput.caretRect(hit.el);
    return (hit.inverse.invert() orelse return at).mapBounds(at);
}

/// The input that has focus, if one does.
pub fn typedIn(self: *const Input, frame: *const Frame) ?*const Element {
    const el = frame.hits.items[hitOf(frame, self.caret_gid) orelse return null].el;
    return if (el.kind == .input) el else null;
}

/// The input at hit `i`, if it is one that takes edits.
pub fn inputOf(frame: *const Frame, i: u32) ?*const Element {
    const el = frame.hits.items[i].el;
    return if (el.kind == .input and !el.disabled and !el.leaving) el else null;
}

/// The actions that go by laid-out lines: Up and Down, Left and Right in text that runs from
/// right to left, and in a text area Home, End and
/// deleting to them. Null for the rest.
pub fn lineAction(el: *const Element, gpa: std.mem.Allocator, action: element.Action) error{OutOfMemory}!?editing.Outcome {
    const f = el.data.input.field;
    const TI = element.TextInput;
    if (action.as(editing.MoveVertically)) |m| {
        const x = f.view.goal_x orelse TI.caretX(el, f.head);
        const rows = if (m.page) TI.pageRows(el) else 1;
        f.moveTo(TI.rowIndex(el, f.head, x, if (m.down) rows else -rows), m.select);
        f.view.goal_x = x;
        return .{ .handled = true };
    }
    if (action.as(editing.Move)) |m| if (m.by == .char or m.by == .word) {
        // Left and right are where they are seen, whichever way the text there runs.
        if (m.by == .char and (m.select or f.anchor == f.head)) if (TI.besideIndex(el, f.head, m.forward)) |to| {
            f.moveTo(to, m.select);
            return .{ .handled = true };
        };
        if (!TI.rtlAt(el, f.head)) return null;
        f.move(m.by, !m.forward, m.select);
        return .{ .handled = true };
    };
    if (!el.data.input.multiline) return null;
    if (action.as(editing.Move)) |m| if (m.by == .line) {
        f.moveTo(TI.rowEdge(el, f.head, m.forward), m.select);
        return .{ .handled = true };
    };
    if (action.as(editing.Delete)) |d| if (d.by == .line and !el.data.input.read_only) {
        const v = f.version;
        try f.deleteTo(gpa, TI.rowEdge(el, f.head, d.forward));
        return .{ .handled = true, .changed = f.version != v };
    };
    return null;
}

/// After an edit or caret move in `el`: the caret shows steadily, and its handlers hear of it.
pub fn edited(self: *Input, el: *const Element, out: editing.Outcome) void {
    self.caret_since = self.now_ms;
    self.selected = true;
    // An input sized by its content is laid out again.
    if (out.changed) self.states_version +%= 1;
    const f = el.data.input.field;
    if (out.changed) if (el.eventsOf().on_change) |h| {
        var e: element.ChangeEvent = .{ .text = f.text() };
        h.call(&e);
    };
    if (out.submit) if (el.eventsOf().on_submit) |h| {
        var e: element.SubmitEvent = .{ .text = f.text() };
        h.call(&e);
    };
}

/// A press in an input puts the caret there, or selects the word on a double click and on a
/// triple the line, everything where there is one; Shift extends the selection. On `line` of its
/// gutter it selects that.
pub fn pressInput(self: *Input, hit: Frame.Hit, b: ev.Button, line: ?usize) void {
    const el = hit.el;
    const f = el.data.input.field;
    self.caret_since = self.now_ms;
    if (line) |n| {
        const r = element.TextInput.lineRange(el, n);
        self.selecting = .{ .gid = el.gid, .by = .line, .from = if (b.mods.shift) .{ f.anchor, f.anchor } else r };
        return selectTo(f, self.selecting.?, r);
    }
    const p = hit.local(b.x, b.y);
    const i = element.TextInput.indexAt(el, p[0], p[1]);
    self.selecting = .{ .gid = el.gid, .by = .char, .from = .{ i, i } };
    const s = &self.selecting.?;
    if (b.clicks < 2) return f.moveTo(i, b.mods.shift);
    s.by = if (b.clicks == 2) .word else .line;
    s.from = s.around(f, i);
    f.select(s.from[0], s.from[1]);
}

/// Gives other apps what was just selected in the focused input to paste with a middle click.
pub fn setPrimary(self: *Input, frame: *const Frame) void {
    if (!self.selected) return;
    self.selected = false;
    const i = hitOf(frame, self.caret_gid) orelse return;
    const f = (inputOf(frame, i) orelse return).data.input.field;
    if (!f.secret) putPrimary(self, f.selected());
}

pub fn putPrimary(self: *Input, s: []const u8) void {
    const cb = self.clipboard orelse return;
    if (s.len > 0) if (cb.set_primary) |set| set(cb.ctx, self.gpa, s) catch {};
}

/// A middle click in an input puts the caret there and pastes what was last selected.
pub fn pastePrimary(self: *Input, frame: *const Frame, hit: u32, b: ev.Button) Error!void {
    const el = inputOf(frame, hit) orelse return;
    const cb = self.clipboard orelse return;
    const get = cb.get_primary orelse return;
    if (el.data.input.read_only or frame.regionAt(hit, b.x, b.y) != null) return;
    const got = get(cb.ctx, self.gpa) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        error.Clipboard => return,
    };
    defer self.gpa.free(got);
    if (got.len == 0) return;
    const f = el.data.input.field;
    const p = frame.hits.items[hit].local(b.x, b.y);
    f.moveTo(element.TextInput.indexAt(el, p[0], p[1]), false);
    const v = f.version;
    try editing.insertText(f, self.gpa, got, .other, .of(el.data.input));
    edited(self, el, .{ .handled = true, .changed = f.version != v });
}

/// Selects from what `s` started on to `to`, whichever way.
fn selectTo(f: *text.Field, s: Selecting, to: [2]u32) void {
    if (to[0] < s.from[0]) f.select(s.from[1], to[0]) else f.select(s.from[0], @max(s.from[1], to[1]));
}

pub fn dragSelect(self: *Input, frame: *const Frame, s: Selecting, x: f32, y: f32) void {
    const at = hitOf(frame, s.gid) orelse return;
    const el = frame.hits.items[at].el;
    if (el.kind != .input) return;
    const f = el.data.input.field;
    var p = frame.hits.items[at].local(x, y);
    // Past an area's edge it goes on by scrolling.
    if (Frame.isScroller(el.computed)) p = element.TextInput.within(el, p);
    const i = element.TextInput.indexAt(el, p[0], p[1]);
    if (s.by == .char) f.moveTo(i, true) else selectTo(f, s, s.around(f, i));
    self.caret_since = self.now_ms;
}

/// The byte offset of the `n`th codepoint of `s`, or its end for a negative `n`.
pub fn codepointsToBytes(s: []const u8, n: i32) u32 {
    if (n < 0) return @intCast(s.len);
    var i: usize = 0;
    var k: i32 = 0;
    while (k < n and i < s.len) : (k += 1) i += core.utf8.at(s, i).len;
    return @intCast(i);
}
