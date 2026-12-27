//! What assistive technology does to a box, as if by keyboard: a screen reader's click, its
//! more and less, the text it sets.

const std = @import("std");
const core = @import("core");
const element = @import("element");
const Input = @import("Input.zig");
const editing = @import("editing.zig");
const Element = element.Element;
const Frame = element.Frame;

pub const Act = union(enum) {
    click,
    focus,
    blur,
    /// Scrolls it into view.
    show,
    /// Scrolls what is in it by this much.
    scroll: [2]f32,
    more,
    less,
    /// In place of all of an input's text.
    set_text: []const u8,
    /// An input's selection, from its anchor to its caret, in bytes of the text shown.
    select: [2]u32,
    /// Clicks a link of the paragraph.
    link: u32,
};

/// Does `what` to the box with global id `gid`; false when it is gone or does not take it.
pub fn act(self: *Input, frame: *Frame, gid: u64, what: Act, now_ms: i64) Input.Error!bool {
    if (what == .scroll) {
        const s = Input.scrollAt(frame, gid) orelse return false;
        _ = s.wake(now_ms);
        return s.by(what.scroll[0], what.scroll[1]);
    }
    const i = Input.hitOf(frame, gid) orelse return false;
    const el = frame.hits.items[i].el;
    if (el.leaving) return false;
    if (what == .show) return frame.scrollIntoView(i, .nearest, null, now_ms);
    if (off(frame, i)) return false;
    switch (what) {
        .show, .scroll => unreachable,
        .blur => {
            if (self.focused != el.focusKey()) return false;
            self.blur();
        },
        .focus => return self.focusOn(frame, i),
        .click => {
            _ = self.focusOn(frame, i);
            Input.activate(frame, i);
        },
        .more, .less => {
            if (el.focusKey() == .none) return false;
            _ = self.focusOn(frame, i);
            const across = el.role() == .separator and el.bounds.w < el.bounds.h;
            const code: core.event.KeyCode = if (what == .more) (if (across) .right else if (el.role() == .separator) .down else .up) else (if (across) .left else if (el.role() == .separator) .up else .down);
            const k: core.event.Key = .{ .window = 0, .code = code, .mods = .{}, .repeat = false };
            _ = try self.handle(frame, .{ .key_down = k }, now_ms);
            _ = try self.handle(frame, .{ .key_up = k }, now_ms);
        },
        .set_text => |s| {
            if (el.kind != .input or el.data.input.read_only) return false;
            const f = el.data.input.field;
            const v = f.version;
            f.selectAll();
            if (s.len == 0) try f.delete(self.gpa, .all, false) else try editing.insertText(f, self.gpa, s, .other, .of(el.data.input));
            self.edited(el, .{ .handled = true, .changed = f.version != v });
        },
        .select => |r| {
            if (el.kind != .input) return false;
            const f = el.data.input.field;
            f.select(f.valueIndex(r[0]), f.valueIndex(r[1]));
            self.edited(el, .{ .handled = true });
        },
        .link => |link| {
            const b = el.bounds;
            var e: element.LinkEvent = .{ .link = link, .x = b.x + b.w / 2, .y = b.y + b.h / 2 };
            _ = Input.bubble(frame, i, "on_link", &e);
        },
    }
    return true;
}

/// Whether it or a box around it is disabled.
fn off(frame: *const Frame, at: u32) bool {
    var i = at;
    while (i != Frame.no_parent) : (i = frame.hits.items[i].parent) if (frame.hits.items[i].el.disabled) return true;
    return false;
}
