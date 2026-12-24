//! Text selection in a window, as a browser's: a press on selectable text starts one, a drag
//! extends it by characters, words (after a double click) or paragraphs (a triple click),
//! Shift with a press extends it, and the primary modifier with C copies it and with A selects
//! all of its area. Text is selectable where `user_select` is on (it is unless a box turns it
//! off); a press on a box that turns it off leaves the selection as it is, so a button can act
//! on it. A selection stays within its area: the outermost box above the press text can be
//! selected in. Positions are a text box's global id and a byte offset in its laid-out text, so
//! they hold while views render again.

const std = @import("std");
const text = @import("text");
const scene = @import("scene");
const Element = @import("Element.zig");
const Frame = @import("Frame.zig");

/// The key context selection keys are bound in.
pub const context = "TextSelection";

pub const Pos = struct {
    gid: u64 = 0,
    index: u32 = 0,

    fn eql(a: Pos, b: Pos) bool {
        return a.gid == b.gid and a.index == b.index;
    }
};

/// What a window keeps of its selection between frames.
pub const State = struct {
    /// The area's global id; 0 for none.
    area: u64 = 0,
    anchor: Pos = .{},
    focus: Pos = .{},
    /// The word or paragraph pressed, which a drag keeps selected.
    unit: [2]Pos = .{ .{}, .{} },
    granularity: text.Selection.Granularity = .char,
    dragging: bool = false,
    /// Where the keyboard moves the focus up and down near, in the window.
    goal_x: ?f32 = null,

    /// Whether any text is selected.
    pub fn active(self: *const State) bool {
        return self.area != 0 and !self.anchor.eql(self.focus);
    }

    pub fn clear(self: *State) void {
        self.* = .{};
    }
};

/// Whether `el` is text the pointer can select, given where it painted in `frame`.
pub fn selectable(frame: *const Frame, el: *const Element) ?[3]f32 {
    if (!(el.kind == .text or el.kind == .rich) or !el.computed.user_select or el.lines == null) return null;
    if (el.hit >= frame.hits.items.len or frame.hits.items[el.hit].el != el) return null;
    return frame.hits.items[el.hit].text_at;
}

/// The hit entry of the area a press on hit `i` selects in; null where text cannot be selected.
pub fn areaAt(frame: *const Frame, i: u32) ?u32 {
    if (!frame.hits.items[i].el.computed.user_select) return null;
    var area = i;
    while (true) {
        const p = frame.hits.items[area].parent;
        if (p == Frame.no_parent or !frame.hits.items[p].el.computed.user_select) return area;
        area = p;
    }
}

/// This frame's selectable text in an area, in tree order, as `text.Selection` items.
pub const Items = struct {
    sel: text.Selection = .{},
    gids: std.ArrayList(u64) = .empty,

    pub fn deinit(self: *Items, gpa: std.mem.Allocator) void {
        self.sel.deinit(gpa);
        self.gids.deinit(gpa);
    }

    /// Collects the text in `area` (an entry in `frame`'s hit list).
    pub fn collect(self: *Items, gpa: std.mem.Allocator, frame: *const Frame, area: *const Element) !void {
        self.sel.begin();
        self.gids.clearRetainingCapacity();
        try self.walk(gpa, frame, area);
    }

    fn walk(self: *Items, gpa: std.mem.Allocator, frame: *const Frame, el: *const Element) !void {
        if (el.computed.display == .none) return;
        if (selectable(frame, el)) |at| {
            if (frame.hits.items[el.hit].inverse.invert()) |t| {
                try self.sel.addItem(gpa, .{ .layout = el.lines.?, .origin = .{ at[0], at[1] }, .transform = t, .width = at[2], .@"align" = alignOf(el) });
                try self.gids.append(gpa, el.gid);
            }
        }
        var it = el.iterator();
        while (it.next()) |c| try self.walk(gpa, frame, c);
    }

    /// Moves the state's focus from the keyboard; false when the text it was in is gone.
    pub fn extend(self: *Items, s: *State, by: text.Field.Unit, forward: bool) bool {
        if (!self.load(s)) return false;
        self.sel.extend(by, forward);
        self.store(s);
        return true;
    }

    /// As `extend`, by a line down or up.
    pub fn extendLine(self: *Items, s: *State, down: bool) bool {
        if (!self.load(s)) return false;
        const goal = self.sel.extendLine(down, s.goal_x);
        self.store(s);
        s.goal_x = goal;
        return true;
    }

    fn itemOf(self: *const Items, gid: u64) ?u32 {
        for (self.gids.items, 0..) |g, i| if (g == gid) return @intCast(i);
        return null;
    }

    fn toItem(self: *const Items, p: Pos) ?text.Selection.Pos {
        return .{ .item = self.itemOf(p.gid) orelse return null, .index = p.index };
    }

    fn toPos(self: *const Items, p: text.Selection.Pos) Pos {
        if (self.gids.items.len == 0) return .{};
        return .{ .gid = self.gids.items[@min(p.item, self.gids.items.len - 1)], .index = p.index };
    }

    /// Gives `sel` the state's positions; false when the boxes they were in are gone.
    pub fn load(self: *Items, s: *const State) bool {
        self.sel.anchor = self.toItem(s.anchor) orelse return false;
        self.sel.focus = self.toItem(s.focus) orelse return false;
        self.sel.unit = .{ self.toItem(s.unit[0]) orelse self.sel.anchor, self.toItem(s.unit[1]) orelse self.sel.focus };
        self.sel.granularity = s.granularity;
        self.sel.dragging = s.dragging;
        return true;
    }

    /// Keeps `sel`'s positions in the state.
    pub fn store(self: *const Items, s: *State) void {
        s.anchor = self.toPos(self.sel.anchor);
        s.focus = self.toPos(self.sel.focus);
        s.unit = .{ self.toPos(self.sel.unit[0]), self.toPos(self.sel.unit[1]) };
        s.granularity = self.sel.granularity;
        s.dragging = self.sel.dragging;
        s.goal_x = null;
    }
};

pub fn alignOf(el: *const Element) f32 {
    return switch (el.computed.text_align) {
        .center => 0.5,
        .right, .end => 1,
        else => 0,
    };
}

/// The part of a text box a selection covers, in bytes of its laid-out text, the end clamped
/// when painted; `continues` when the selection goes on past it.
pub const Range = struct { start: u32, end: u32, continues: bool };

/// What paints a selection: each text box's part of it, by global id.
pub const Highlight = struct {
    parts: std.AutoHashMapUnmanaged(u64, Range) = .empty,

    pub fn of(self: *const Highlight, el: *const Element) ?Range {
        return self.parts.get(el.gid);
    }
};

/// The selection's parts in this frame's tree, laid out but not yet painted; null when nothing
/// is selected or its boxes are gone.
pub fn highlight(s: *const State, arena: std.mem.Allocator, root: *const Element) !?*const Highlight {
    if (!s.active()) return null;
    const area = find(root, s.area) orelse return null;
    const h = try arena.create(Highlight);
    h.* = .{};
    var walk: Walk = .{ .s = s, .h = h, .arena = arena };
    try walk.visit(area);
    if (walk.state != .done) return null;
    return h;
}

fn find(el: *const Element, gid: u64) ?*const Element {
    if (el.gid == gid) return el;
    var it = el.iterator();
    while (it.next()) |c| if (find(c, gid)) |f| return f;
    return null;
}

const Walk = struct {
    s: *const State,
    h: *Highlight,
    arena: std.mem.Allocator,
    state: enum { before, inside, done } = .before,
    /// The end not met yet.
    last: Pos = .{},

    fn visit(self: *Walk, el: *const Element) !void {
        if (self.state == .done or el.computed.display == .none) return;
        if ((el.kind == .text or el.kind == .rich) and el.computed.user_select) try self.part(el);
        var it = el.iterator();
        while (it.next()) |c| try self.visit(c);
    }

    fn part(self: *Walk, el: *const Element) !void {
        const a = self.s.anchor;
        const f = self.s.focus;
        const all = std.math.maxInt(u32);
        switch (self.state) {
            .before => {
                if (el.gid == a.gid and el.gid == f.gid) {
                    try self.h.parts.put(self.arena, el.gid, .{ .start = @min(a.index, f.index), .end = @max(a.index, f.index), .continues = false });
                    self.state = .done;
                } else if (el.gid == a.gid or el.gid == f.gid) {
                    const first = if (el.gid == a.gid) a else f;
                    self.last = if (el.gid == a.gid) f else a;
                    try self.h.parts.put(self.arena, el.gid, .{ .start = first.index, .end = all, .continues = true });
                    self.state = .inside;
                }
            },
            .inside => if (el.gid == self.last.gid) {
                try self.h.parts.put(self.arena, el.gid, .{ .start = 0, .end = self.last.index, .continues = false });
                self.state = .done;
            } else {
                try self.h.parts.put(self.arena, el.gid, .{ .start = 0, .end = all, .continues = true });
            },
            .done => {},
        }
    }
};
