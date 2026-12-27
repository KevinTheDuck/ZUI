//! A window's accessibility tree, taken from its elements after a frame. An element with a role
//! is a node under the nearest one around it that is; text is a `label`, or the name of the
//! button, link or other control it is in. What takes focus has a node whatever its role, so
//! that focus is always on one. Overlays come last, under the window itself.
//!
//! `dump` writes it as text, for tests: `button "Save" disabled`.

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const text = @import("text");
const element = @import("element");
const A11y = element.A11y;
const Element = element.Element;
const Frame = element.Frame;
const boundaries = text.boundaries;

const Tree = @This();

arena: std.heap.ArenaAllocator,
/// The window's node first, then each before what is in it.
nodes: std.ArrayList(Node) = .empty,
by_id: std.AutoHashMapUnmanaged(u64, u32) = .empty,
/// The node that has focus: the window's when nothing in it does.
focus: u64 = window_id,

pub const window_id: u64 = 1;

pub const Role = union(enum) {
    window,
    /// A line of an input's text.
    text_run: Run,
    element: A11y.Role,
};

pub const Run = struct {
    /// Where it starts in the text shown, and how many bytes each of its characters is.
    start: u32,
    lengths: []const u8,
    /// The characters words start at.
    words: []const u8,
    /// How far along the line each character is, and how wide; empty where that is not known.
    at: []const f32 = &.{},
    widths: []const f32 = &.{},
    rtl: bool = false,
};

pub const Node = struct {
    id: u64,
    role: Role,
    parent: u64 = 0,
    children: []const u64 = &.{},
    name: []const u8 = "",
    value: []const u8 = "",
    description: []const u8 = "",
    placeholder: []const u8 = "",
    /// In window coordinates.
    bounds: scene.Bounds = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    /// How far what is in it is scrolled, and can be; null where it cannot.
    scroll: ?Scrolled = null,
    toggled: ?A11y.Toggled = null,
    selected: ?bool = null,
    expanded: ?bool = null,
    sorted: ?A11y.Sorted = null,
    range: ?A11y.Range = null,
    disabled: bool = false,
    read_only: bool = false,
    required: bool = false,
    invalid: bool = false,
    /// Its text shows as dots.
    secret: bool = false,
    modal: bool = false,
    live: A11y.Live = .off,
    level: u8 = 0,
    /// Where it is in its set, from 1, and how many there are, for lists that build what shows.
    position: u32 = 0,
    count: u32 = 0,
    /// The option its input goes through while it keeps focus.
    active: ?u64 = null,
    /// An input's caret and the other end of its selection.
    selection: ?Selection = null,
    /// A link in a paragraph: the box it is in, and what its `on_link` hears.
    link: ?struct { u64, u32 } = null,
    /// The node asked in its place, for one that has no element of its own.
    stands_for: ?u64 = null,
    can: Can = .{},

    pub fn is(self: Node, role: A11y.Role) bool {
        return self.role == .element and self.role.element == role;
    }
};

pub const Scrolled = struct { at: [2]f32, max: [2]f32 };

/// What can be done to it.
pub const Can = packed struct(u8) {
    click: bool = false,
    focus: bool = false,
    /// More or less of its range.
    step: bool = false,
    set_text: bool = false,
    _: u4 = 0,
};

/// A place in an input's text: before character `index` of line `run`.
pub const Place = struct { run: u64, index: u32 };
pub const Selection = struct { anchor: Place, focus: Place };

pub fn init(gpa: std.mem.Allocator) Tree {
    return .{ .arena = .init(gpa) };
}

pub fn deinit(self: *Tree) void {
    self.arena.deinit();
}

pub const Source = struct {
    frame: *const Frame,
    title: []const u8 = "",
    /// The focus key that has focus.
    focus: Element.Key = .none,
};

/// Takes the tree of the frame last painted, in place of what was there.
pub fn update(self: *Tree, from: Source) error{OutOfMemory}!void {
    _ = self.arena.reset(.retain_capacity);
    self.nodes = .empty;
    self.by_id = .empty;
    self.focus = window_id;
    const a = self.arena.allocator();
    const size = from.frame.viewport_size;
    try self.nodes.append(a, .{ .id = window_id, .role = .window, .name = try a.dupe(u8, from.title), .bounds = .{ .x = 0, .y = 0, .w = size[0], .h = size[1] }, .scroll = scrolled(&from.frame.viewport) });
    var b: Builder = .{ .tree = self, .a = a, .from = from };
    if (from.frame.last_root) |root| {
        var kids: std.ArrayList(u64) = .empty;
        try b.walk(root, .{ .kids = &kids, .parent = window_id });
        try kids.appendSlice(a, b.overlays.items);
        self.nodes.items[0].children = kids.items;
    }
    for (self.nodes.items, 0..) |n, i| try self.by_id.put(a, n.id, @intCast(i));
    if (b.active) |at| if (self.by_id.get(self.focus)) |i| if (i != 0) {
        self.nodes.items[i].active = at;
    };
}

pub fn get(self: *const Tree, id: u64) ?*const Node {
    return &self.nodes.items[self.by_id.get(id) orelse return null];
}

/// The first node with the role and name, in reading order.
pub fn find(self: *const Tree, role: A11y.Role, name: []const u8) ?*const Node {
    for (self.nodes.items) |*n| if (n.is(role) and std.mem.eql(u8, n.name, name)) return n;
    return null;
}

/// The node a reader is to be on: the option that is gone through where the input keeps focus.
pub fn reading(self: *const Tree) u64 {
    const n = self.get(self.focus) orelse return window_id;
    const at = n.active orelse return n.id;
    return if (self.get(at) != null) at else n.id;
}

/// What a live node says: its name, else the names of what is in it.
pub fn said(self: *const Tree, a: std.mem.Allocator, n: *const Node) error{OutOfMemory}![]const u8 {
    if (n.name.len > 0) return n.name;
    var out: std.ArrayList(u8) = .empty;
    for (n.children) |id| {
        const c = self.get(id) orelse continue;
        // What can be done about it is not what it says.
        if (c.role == .text_run or c.can.click) continue;
        const s = try self.said(a, c);
        if (s.len == 0) continue;
        if (out.items.len > 0) try out.append(a, ' ');
        try out.appendSlice(a, s);
    }
    return out.items;
}

/// For tests, a tree of these nodes, each naming its parent; the first is the window.
pub fn of(nodes: []const Node) !Tree {
    var t: Tree = .init(std.testing.allocator);
    errdefer t.deinit();
    const a = t.arena.allocator();
    for (nodes) |n| {
        var kids: std.ArrayList(u64) = .empty;
        for (nodes) |c| if (c.parent == n.id) try kids.append(a, c.id);
        var own = n;
        own.children = kids.items;
        try t.nodes.append(a, own);
        try t.by_id.put(a, n.id, @intCast(t.nodes.items.len - 1));
    }
    return t;
}

/// The byte of the text shown that a place in an input is before.
pub fn byteAt(self: *const Tree, p: Place) ?u32 {
    const n = self.get(p.run) orelse return null;
    if (n.role != .text_run) return null;
    var at = n.role.text_run.start;
    for (n.role.text_run.lengths[0..@min(p.index, n.role.text_run.lengths.len)]) |len| at += len;
    return at;
}

const Within = struct {
    kids: *std.ArrayList(u64),
    parent: u64,
    /// Its text is the name or value of what it is in.
    named: bool = false,
    disabled: bool = false,
    /// The bounds of what is seen as the input in it.
    input_box: ?scene.Bounds = null,
};

fn scrolled(s: *const element.Scroll) ?Scrolled {
    return if (s.max[0] > 0 or s.max[1] > 0) .{ .at = s.offset, .max = s.max } else null;
}

const Builder = struct {
    tree: *Tree,
    a: std.mem.Allocator,
    from: Source,
    overlays: std.ArrayList(u64) = .empty,
    active: ?u64 = null,

    fn walk(b: *Builder, el: *const Element, in: Within) error{OutOfMemory}!void {
        if (el.kind == .none or el.leaving or el.computed.display == .none) return;
        const scroll = b.scrollOf(el);
        // What scrolls is a place of its own, but in what has a name for all that is in it.
        const role: A11y.Role = if (el.role() == .generic and scroll != null and !in.named) .scroll_view else el.role();
        const hidden = el.computed.visibility != .visible;
        const focusable = el.focusKey() != .none;
        var inside = in;
        inside.disabled = in.disabled or el.disabled;
        if (el.a11y) |x| if (x.input_box) {
            inside.input_box = b.boundsOf(el);
        };
        if (hidden or (role == .generic and !focusable and (el.kind != .text and el.kind != .rich or in.named)))
            return b.children(el, inside);

        const at = b.tree.nodes.items.len;
        const info: A11y = if (el.a11y) |p| p.* else .{};
        var n: Node = .{
            .id = el.gid,
            .role = .{ .element = if (role != .generic) role else if (el.kind == .text or el.kind == .rich) .label else .group },
            .parent = in.parent,
            .bounds = b.boundsOf(el),
            .scroll = scroll,
            .name = try b.a.dupe(u8, info.label orelse ""),
            .description = try b.a.dupe(u8, info.description orelse ""),
            .value = try b.a.dupe(u8, info.value_text orelse ""),
            .toggled = info.toggled,
            .expanded = info.expanded,
            .range = info.range,
            .sorted = info.sorted,
            .disabled = inside.disabled,
            .read_only = info.read_only,
            .required = info.required,
            .invalid = info.invalid,
            .modal = info.modal,
            .live = info.live,
            .level = info.level,
            .position = info.position,
            .count = info.count,
            .can = .{
                .focus = focusable and !inside.disabled,
                .click = !inside.disabled and (el.eventsOf().on_click != null or
                    // A header that takes no focus only names its column.
                    (role != .column_header or focusable) and (role.activatedBy(.enter) or role.activatedBy(.space))),
                .step = !inside.disabled and info.range != null and role != .progress_indicator,
            },
        };
        const picks = switch (role) {
            .option, .tab, .radio, .tree_item, .row => true,
            else => false,
        };
        if (picks) {
            n.selected = el.selected or info.toggled == .on;
            // An option's `toggled` says which one is picked or gone through; it has no box to tick.
            if (role != .radio) n.toggled = null;
            if (info.active) b.active = el.gid;
        }
        const named = role.namedByContent();
        if (named or n.is(.label)) {
            const content = try b.textIn(el);
            if (n.name.len == 0) n.name = content else if (role == .combo_box and el.kind != .input and n.value.len == 0) n.value = content;
        }
        if (focusable and el.focusKey() == b.from.focus) b.tree.focus = el.gid;
        try b.tree.nodes.append(b.a, n);
        if (el.overlay != null) {
            b.tree.nodes.items[at].parent = window_id;
            try b.overlays.append(b.a, el.gid);
        } else try in.kids.append(b.a, el.gid);

        var kids: std.ArrayList(u64) = .empty;
        inside = .{ .kids = &kids, .parent = el.gid, .named = named or el.kind == .text or el.kind == .rich, .disabled = inside.disabled };
        if (el.kind == .input) {
            try b.input(el, at, &kids);
            if (in.input_box) |r| b.tree.nodes.items[at].bounds = r;
        }
        if (el.kind == .rich) try b.links(el, at, &kids);
        if (info.columns > 0) try b.rowsOf(el, info.columns, inside) else try b.children(el, inside);
        b.tree.nodes.items[at].children = kids.items;
    }

    /// The cells in `el`, a node for each row of them.
    fn rowsOf(b: *Builder, el: *const Element, columns: u32, in: Within) error{OutOfMemory}!void {
        var it = el.iterator();
        var next = it.next();
        while (next != null) {
            const at = b.tree.nodes.items.len;
            const id = Element.idOf(el.gid, .of("row"), 0) +% in.kids.items.len;
            try b.tree.nodes.append(b.a, .{ .id = id, .role = .{ .element = .row }, .parent = in.parent, .disabled = in.disabled });
            var cells: std.ArrayList(u64) = .empty;
            var bounds: ?scene.Bounds = null;
            while (next) |c| : (next = it.next()) {
                if (cells.items.len >= columns) break;
                const before = cells.items.len;
                try b.walk(c, .{ .kids = &cells, .parent = id, .named = in.named, .disabled = in.disabled });
                if (cells.items.len == before) continue;
                const o = b.boundsOf(c);
                bounds = if (bounds) |r| r.unite(o) else o;
            }
            const n = &b.tree.nodes.items[at];
            n.bounds = bounds orelse continue;
            n.children = cells.items;
            n.stands_for = cells.items[0];
            try in.kids.append(b.a, id);
        }
    }

    fn children(b: *Builder, el: *const Element, in: Within) error{OutOfMemory}!void {
        var it = el.iterator();
        while (it.next()) |c| try b.walk(c, in);
    }

    fn scrollOf(b: *Builder, el: *const Element) ?Scrolled {
        if (el.kind == .input or !Frame.isScroller(el.computed)) return null;
        return scrolled(el.scroll orelse &(b.from.frame.scrolls.getPtr(el.gid) orelse return null).scroll);
    }

    /// The border box where it paints; before its transforms if it has not painted.
    fn boundsOf(b: *Builder, el: *const Element) scene.Bounds {
        const hits = b.from.frame.hits.items;
        if (el.hit >= hits.len or hits[el.hit].el != el) return el.bounds;
        const t = hits[el.hit].inverse.invert() orelse return el.bounds;
        return t.mapBounds(el.bounds);
    }

    /// All the text in a box, a space between boxes.
    fn textIn(b: *Builder, el: *const Element) error{OutOfMemory}![]const u8 {
        var out: std.ArrayList(u8) = .empty;
        try b.gather(el, &out, true);
        return out.items;
    }

    /// `whole` is the box asked about, whose own label is not its text.
    fn gather(b: *Builder, el: *const Element, out: *std.ArrayList(u8), whole: bool) error{OutOfMemory}!void {
        if (el.leaving or el.computed.display == .none or (el.overlay != null and !whole)) return;
        if (el.computed.visibility == .visible) {
            const label: ?[]const u8 = if (whole) null else if (el.a11y) |p| p.label else null;
            if (out.items.len > 0 and (el.kind == .text or el.kind == .rich or label != null)) try out.append(b.a, ' ');
            if (label) |s| return out.appendSlice(b.a, s);
            if (el.kind == .text) try out.appendSlice(b.a, el.data.text);
            if (el.kind == .rich) for (el.data.rich.spans) |s| try out.appendSlice(b.a, s.text);
        }
        var it = el.iterator();
        while (it.next()) |c| try b.gather(c, out, false);
    }

    fn links(b: *Builder, el: *const Element, at: usize, kids: *std.ArrayList(u64)) error{OutOfMemory}!void {
        for (el.data.rich.spans, 0..) |s, i| {
            const link = s.link orelse continue;
            const id = Element.idOf(el.gid, .of("link"), 0) +% i;
            const host = b.tree.nodes.items[at];
            var n: Node = .{ .id = id, .role = .{ .element = .link }, .parent = el.gid, .name = try b.a.dupe(u8, s.text), .bounds = host.bounds, .disabled = host.disabled, .link = .{ el.gid, link }, .can = .{ .click = !host.disabled } };
            if (try element.rich_text.boundsOf(el, b.a, i)) |r| {
                n.bounds = r;
                const hits = b.from.frame.hits.items;
                if (el.hit < hits.len and hits[el.hit].el == el) if (hits[el.hit].inverse.invert()) |t| {
                    n.bounds = t.mapBounds(r);
                };
            }
            try b.tree.nodes.append(b.a, n);
            try kids.append(b.a, id);
        }
    }

    /// The lines of an input's text: all, or of a long one those around the caret.
    const most_lines = 400;

    fn input(b: *Builder, el: *const Element, at: usize, kids: *std.ArrayList(u64)) error{OutOfMemory}!void {
        const data = el.data.input;
        const f = data.field;
        const n = &b.tree.nodes.items[at];
        const size = n.bounds;
        n.placeholder = try b.a.dupe(u8, data.placeholder);
        if (n.name.len == 0) n.name = n.placeholder;
        n.read_only = n.read_only or data.read_only;
        n.secret = f.secret;
        n.can.set_text = !n.read_only and !n.disabled;
        if (f.lineCount() <= most_lines) n.value = try b.a.dupe(u8, try f.display(b.a));
        const caret = [2]u32{ f.displayIndex(f.anchor), f.displayCaret() };
        var places: [2]Place = undefined;
        const lines = element.TextInput.painted(el) orelse {
            const id = lineId(el, 0);
            try b.tree.nodes.append(b.a, .{ .id = id, .role = .{ .text_run = .{ .start = 0, .lengths = &.{}, .words = &.{} } }, .parent = el.gid, .bounds = size });
            try kids.append(b.a, id);
            b.tree.nodes.items[at].selection = .{ .anchor = .{ .run = id, .index = 0 }, .focus = .{ .run = id, .index = 0 } };
            return;
        };
        const shown = lines.text.items;
        const rows = lines.rows();
        const here = lines.rowAt(caret[1]);
        const first = if (rows <= most_lines) 0 else @min(here -| most_lines / 2, rows - most_lines);
        const last = @min(rows, first + most_lines);
        // An end of the selection past the lines given is at the nearest of them.
        const ends = [2]usize{ std.math.clamp(lines.rowAt(caret[0]), first, last - 1), here };
        for (first..last) |row| {
            const l = lines.line(row);
            var end = l.text_end;
            if (end < shown.len and shown[end] == '\n') end += 1;
            var lengths: std.ArrayList(u8) = .empty;
            var words: std.ArrayList(u8) = .empty;
            var xs: std.ArrayList(f32) = .empty;
            var widths: std.ArrayList(f32) = .empty;
            const top = f.view.origin[1] + l.top;
            const seen = top + l.height > size.y and top < size.y + size.h;
            var i = l.text_start;
            var x = if (seen) lines.caret(i)[0] else 0;
            const left = x;
            var before = true;
            while (i < end) {
                const next = @min(boundaries.nextChar(shown, i), end, i + 255);
                const space = boundaries.wordClass(boundaries.codepointAt(shown, i).cp) == .space;
                if (before and !space and lengths.items.len <= 255) try words.append(b.a, @intCast(lengths.items.len));
                before = space;
                for (0..2) |k| {
                    if (caret[k] >= i and caret[k] < next and ends[k] == row) places[k] = .{ .run = lineId(el, row), .index = @intCast(lengths.items.len) };
                }
                try lengths.append(b.a, @intCast(next - i));
                if (seen) {
                    const to = if (next < end or shown[i] != '\n') lines.caret(@min(next, l.text_end))[0] else x;
                    try xs.append(b.a, @abs(x - left));
                    try widths.append(b.a, @abs(to - x));
                    x = to;
                }
                i = next;
            }
            for (0..2) |k| {
                if (ends[k] == row and (caret[k] >= end or caret[k] < l.text_start)) places[k] = .{ .run = lineId(el, row), .index = if (caret[k] < l.text_start) 0 else @intCast(lengths.items.len) };
            }
            try b.tree.nodes.append(b.a, .{
                .id = lineId(el, row),
                .role = .{ .text_run = .{ .start = l.text_start, .lengths = lengths.items, .words = words.items, .at = xs.items, .widths = widths.items, .rtl = l.rtl } },
                .parent = el.gid,
                .value = try b.a.dupe(u8, shown[l.text_start..end]),
                .bounds = .{ .x = f.view.origin[0] + if (seen) @min(left, x) else 0, .y = top, .w = l.width, .h = l.height },
            });
            try kids.append(b.a, lineId(el, row));
        }
        b.tree.nodes.items[at].selection = .{ .anchor = places[0], .focus = places[1] };
    }

    fn lineId(el: *const Element, row: usize) u64 {
        return Element.idOf(el.gid, .of("line"), 0) +% row;
    }
};

/// Writes the tree as text, a node a line under what it is in.
pub fn dump(self: *const Tree, w: *std.Io.Writer) std.Io.Writer.Error!void {
    try self.dumpNode(window_id, 0, w);
}

fn dumpNode(self: *const Tree, id: u64, depth: usize, w: *std.Io.Writer) std.Io.Writer.Error!void {
    const n = self.get(id) orelse return;
    if (n.role == .text_run) return;
    try w.splatByteAll(' ', depth * 2);
    try w.writeAll(if (n.role == .window) "window" else @tagName(n.role.element));
    if (n.name.len > 0) try w.print(" \"{s}\"", .{n.name});
    if (n.value.len > 0) try w.print(" = \"{s}\"", .{n.value});
    if (n.range) |r| try w.print(" {d} of {d} to {d}", .{ r.value, r.min, r.max });
    if (n.toggled) |t| try w.print(" {t}", .{t});
    if (n.selected == true) try w.writeAll(" selected");
    if (n.expanded) |e| try w.writeAll(if (e) " open" else " closed");
    if (n.sorted) |d| try w.print(" sorted {t}", .{d});
    if (n.count > 0) try w.print(" {d}/{d}", .{ n.position, n.count });
    inline for (.{ "disabled", "read_only", "required", "invalid", "secret", "modal" }) |f| if (@field(n, f)) try w.writeAll(" " ++ f);
    if (n.live != .off) try w.print(" {t}", .{n.live});
    if (n.description.len > 0) try w.print(" ({s})", .{n.description});
    if (id == self.focus) try w.writeAll(" focused");
    if (self.get(self.focus)) |f| if (f.active == id) try w.writeAll(" active");
    try w.writeAll("\n");
    for (n.children) |c| try self.dumpNode(c, depth + 1, w);
}
