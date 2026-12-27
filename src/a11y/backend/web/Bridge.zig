//! Shows the app to screen readers as elements of the page, over the canvas: see `tree.js`. A page
//! cannot tell whether one runs, so they are always there. After a frame only what changed is told.

const std = @import("std");
const input = @import("input");
const Tree = @import("../../Tree.zig");
const readers = @import("../../Readers.zig");
const Place = readers.Place;
const Source = readers.Source;
const meaning = @import("meaning.zig");
const Node = Tree.Node;

const Bridge = @This();
const Allocator = std.mem.Allocator;

const page = struct {
    /// Makes an element for `id`, in nothing yet.
    extern "zui" fn tree_add(id: u64) void;
    /// None when `value` is null.
    extern "zui" fn tree_set(id: u64, attribute: meaning.Attribute, value: ?[*]const u8, len: usize) void;
    /// Where it is in its parent.
    extern "zui" fn tree_box(id: u64, x: f32, y: f32, w: f32, h: f32) void;
    /// How far what is in it is scrolled, and can be: its children are where they are at the start.
    extern "zui" fn tree_scroll(id: u64, x: f32, y: f32, most_x: f32, most_y: f32) void;
    /// What is in it: a piece of text before each child and one after them, as far as `ends` goes.
    extern "zui" fn tree_fill(id: u64, children: [*]const u64, count: usize, text: [*]const u8, ends: [*]const u32, pieces: usize) void;
    extern "zui" fn tree_focus(id: u64) void;
    extern "zui" fn tree_drop(id: u64) void;
    extern "zui" fn tree_say(text: [*]const u8, len: usize, now: bool) void;
};

gpa: Allocator,
window_: ?*Window = null,
requests: std.ArrayList(Request) = .empty,

pub const Window = struct {
    id: u32,
    tree: Tree,
    /// To be filled before `changed`.
    next: Tree,
    active: bool = false,
    fresh: bool = true,
};

pub const Request = struct { window: u32, node: u64, what: input.Act };

/// The app's own, for what the page asks.
var current: ?*Bridge = null;

pub fn open(gpa: Allocator, _: []const u8, _: Source) error{OutOfMemory}!Bridge {
    return .{ .gpa = gpa };
}

pub fn deinit(self: *Bridge) void {
    if (self.window_) |w| self.closed(w.id);
    self.requests.deinit(self.gpa);
    current = null;
}

pub fn opened(self: *Bridge, id: u32, _: ?*anyopaque) error{OutOfMemory}!void {
    _ = try self.window(id);
}

pub fn on(_: *const Bridge) bool {
    return true;
}

pub fn window(self: *Bridge, id: u32) error{OutOfMemory}!*Window {
    current = self;
    if (self.window_) |w| return w;
    const w = try self.gpa.create(Window);
    w.* = .{ .id = id, .tree = .init(self.gpa), .next = .init(self.gpa) };
    self.window_ = w;
    return w;
}

pub fn closed(self: *Bridge, _: u32) void {
    const w = self.window_ orelse return;
    w.tree.deinit();
    w.next.deinit();
    self.gpa.destroy(w);
    self.window_ = null;
}

/// Puts `next` in place of the window's tree and tells the page what is different.
pub fn changed(self: *Bridge, w: *Window, _: Place, active: bool) error{OutOfMemory}!void {
    std.mem.swap(Tree, &w.tree, &w.next);
    const old = &w.next;
    const new = &w.tree;
    const fresh = w.fresh;
    w.active = active;
    w.fresh = false;
    var arena: std.heap.ArenaAllocator = .init(self.gpa);
    defer arena.deinit();
    const a = arena.allocator();

    const refill = try a.alloc(?meaning.Look, new.nodes.items.len);
    @memset(refill, null);
    for (new.nodes.items, refill) |*n, *fill| {
        if (n.role == .text_run) continue;
        const was = old.get(n.id);
        if (was == null and n.role != .window) page.tree_add(n.id);
        const roll = scrolled(n);
        if (!near(roll, if (was) |o| scrolled(o) else @splat(0))) page.tree_scroll(n.id, roll[0], roll[1], roll[2], roll[3]);
        if (n.role == .window) {
            fill.* = .{};
        } else {
            const box = within(new.get(n.parent).?, n);
            const before: ?[4]f32 = if (was) |o| if (old.get(o.parent)) |p| within(p, o) else null else null;
            if (before == null or !near(before.?, box)) page.tree_box(n.id, box[0], box[1], box[2], box[3]);
            if (was == null or !meaning.same(old, was.?, new, n)) {
                const l = try meaning.look(a, new, n);
                const o: meaning.Look = if (was) |o| try meaning.look(a, old, o) else .{};
                for (std.enums.values(meaning.Attribute)) |at| {
                    const to = l.attributes.get(at);
                    const from = o.attributes.get(at);
                    if (to == null and from == null) continue;
                    if (to != null and from != null and std.mem.eql(u8, to.?, from.?)) continue;
                    page.tree_set(n.id, at, if (to) |s| s.ptr else null, if (to) |s| s.len else 0);
                }
                if (!std.mem.eql(u8, l.text, o.text) or !std.mem.eql(u32, l.ends, o.ends)) fill.* = l;
            }
        }
        if (was) |o| if (std.mem.eql(u64, try meaning.parts(a, old, o), try meaning.parts(a, new, n))) {
            if (n.role == .window) fill.* = null;
            continue;
        };
        if (fill.* == null) fill.* = try meaning.look(a, new, n);
    }
    // From the inside out, so that what is new comes into the page whole.
    var i = new.nodes.items.len;
    while (i > 0) {
        i -= 1;
        const l = refill[i] orelse continue;
        const n = &new.nodes.items[i];
        const kids = try meaning.parts(a, new, n);
        page.tree_fill(n.id, kids.ptr, kids.len, l.text.ptr, l.ends.ptr, l.ends.len);
    }
    if (fresh or old.focus != new.focus or old.get(new.focus) == null) page.tree_focus(new.focus);
    for (old.nodes.items) |*n| if (n.role != .text_run and new.get(n.id) == null) page.tree_drop(n.id);
    if (!fresh) for (new.nodes.items) |*n| {
        // The browser says those itself.
        if (n.live == .off or n.is(.alert)) continue;
        const words = try new.said(a, n);
        if (words.len == 0) continue;
        if (old.get(n.id)) |was| if (std.mem.eql(u8, words, try old.said(a, was))) continue;
        page.tree_say(words.ptr, words.len, n.live == .assertive);
    };
}

/// Where a node is in what it is in, as if that were at its start.
fn within(parent: *const Node, n: *const Node) [4]f32 {
    const s = scrolled(parent);
    return .{ n.bounds.x - parent.bounds.x + s[0], n.bounds.y - parent.bounds.y + s[1], n.bounds.w, n.bounds.h };
}

/// Elements get no larger than this in every browser; what scrolls further is drawn together.
const longest = 16_000_000;

/// How far it is scrolled, then how far it can be.
fn scrolled(n: *const Node) [4]f32 {
    const s = n.scroll orelse return @splat(0);
    var out: [4]f32 = .{ s.at[0], s.at[1], s.max[0], s.max[1] };
    for (0..2) |i| if (s.max[i] > longest) {
        out[i] *= longest / s.max[i];
        out[i + 2] = longest;
    };
    return out;
}

fn near(a: [4]f32, b: [4]f32) bool {
    for (a, b) |x, y| if (@abs(x - y) > 0.05) return false;
    return true;
}

/// The oldest thing a reader asked for that is not done yet; `done` with it after.
pub fn take(self: *Bridge) ?Request {
    return if (self.requests.items.len == 0) null else self.requests.orderedRemove(0);
}

pub fn done(_: *Bridge, _: Request) void {}

pub fn serve(_: *Bridge) void {}

export fn zui_scroll(id: u64, x: f32, y: f32) void {
    const self = current orelse return;
    const w = self.window_ orelse return;
    self.requests.append(self.gpa, .{
        .window = w.id,
        .node = if (id == Tree.window_id) input.Input.viewport_gid else id,
        .what = .{ .scroll = .{ x, y } },
    }) catch {};
}

export fn zui_act(id: u64, what: enum(u32) { click, focus, show }) void {
    const self = current orelse return;
    const w = self.window_ orelse return;
    const n = w.tree.get(id) orelse return;
    const link = n.link;
    self.requests.append(self.gpa, .{
        .window = w.id,
        .node = if (link) |l| l[0] else n.stands_for orelse id,
        .what = switch (what) {
            // A click in an input puts the caret there.
            .click => if (link) |l| .{ .link = l[1] } else if (n.can.click) .click else if (n.can.focus) .focus else return,
            .focus => .focus,
            .show => .show,
        },
    }) catch {};
}
