//! A drag under way: of a box with `.drag`, or of files or text from another app. A press on
//! such a box becomes a drag once the pointer has moved a little; from then on the boxes under
//! the pointer hear of it instead of the mouse, the innermost one that takes the item is where
//! it would drop, and holding it near the edge of a box that scrolls scrolls it.

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const element = @import("element");
const ev = core.event;
const dragging = element.dragging;
const Element = element.Element;
const Frame = element.Frame;
const Item = dragging.Item;

const Dragging = @This();

/// Whether something is dragged over the window.
active: bool = false,
/// What is, in `memory`; null while something from another app is over the window.
item: ?Item = null,
/// It comes from another app.
external: bool = false,
/// The box pressed, which it came from, by gid.
source: u64 = 0,
press: ?Press = null,
/// The box it would drop on, by gid.
target: u64 = 0,
/// The box under the pointer refused it, and none around that takes it.
refused: bool = false,
at: [2]f32 = .{ 0, 0 },
mods: ev.Mods = .{},
/// The boxes under the pointer when they last heard of it, innermost first.
path: std.ArrayList(u64) = .empty,
scratch: std.ArrayList(u64) = .empty,
/// What is under the pointer moved: tell it again after the next paint.
stale: bool = false,
/// When it last scrolled a box it is held at the edge of, 0 when it is not.
scrolled_ms: i64 = 0,
/// What it gives other apps, in memory of its own.
out: ?ev.DragOut = null,
trip: Trip = .home,
/// The item's copy, kept until the next drag, as views still show it.
memory: ?struct { bytes: []u8, alignment: std.mem.Alignment } = null,
/// Counts the drags that began and ended.
version: u64 = 0,

const Trip = enum {
    /// In the window, or out of it with nothing for other apps.
    home,
    /// Out of the window, and the system's.
    away,
    /// The system's still, over the window: dropped there, it is what it was.
    visiting,
    /// The system does not take it out.
    refused,
};

const Press = struct {
    at: [2]f32,
    /// Where the box was, and from what it is in to the window.
    from: [2]f32,
    around: scene.Transform,
};

/// What a box with only something for other apps carries.
const Nothing = struct {};
const nothing: Nothing = .{};

/// How far the pointer moves before a press is a drag.
const slop = 4;
const scroll_step_ms = 16;
/// How near an edge scrolls, and how fast at the edge, in pixels a second.
const scroll_zone = 32;
const scroll_rate = 900;

pub fn deinit(self: *Dragging, gpa: std.mem.Allocator) void {
    self.free(gpa);
    self.path.deinit(gpa);
    self.scratch.deinit(gpa);
}

fn free(self: *Dragging, gpa: std.mem.Allocator) void {
    if (self.memory) |m| gpa.rawFree(m.bytes, m.alignment, @returnAddress());
    self.memory = null;
    if (self.out) |o| {
        for (o.files) |f| gpa.free(f);
        gpa.free(o.files);
        gpa.free(o.text);
    }
    self.out = null;
}

fn keepOut(self: *Dragging, gpa: std.mem.Allocator, out: ev.DragOut) error{OutOfMemory}!void {
    const files = try gpa.alloc([]const u8, out.files.len);
    var n: usize = 0;
    errdefer {
        for (files[0..n]) |f| gpa.free(f);
        gpa.free(files);
    }
    for (out.files) |f| {
        files[n] = try gpa.dupe(u8, f);
        n += 1;
    }
    self.out = .{ .files = files, .text = try gpa.dupe(u8, out.text) };
}

/// Notes a press that may become a drag; whether it was on a box that can be dragged.
pub fn pressed(self: *Dragging, frame: *const Frame, hit: u32, x: f32, y: f32) bool {
    self.press = null;
    var i = hit;
    while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        const h = frame.hits.items[i];
        if (h.el.disabled or (h.el.eventsOf().drag == null and h.el.eventsOf().drag_out == null)) continue;
        const own = (if (h.el.computed.transform.isIdentity()) scene.Transform.identity else Frame.localTransformOf(h.el)).invert() orelse return false;
        const to_window = h.inverse.invert() orelse return false;
        self.source = h.el.gid;
        self.press = .{ .at = .{ x, y }, .from = .{ h.el.bounds.x, h.el.bounds.y }, .around = to_window.mul(own) };
        return true;
    }
    return false;
}

/// Starts the drag of the box pressed once the pointer is far enough from there.
pub fn begins(self: *Dragging, gpa: std.mem.Allocator, frame: *const Frame, x: f32, y: f32) error{OutOfMemory}!bool {
    const p = self.press orelse return false;
    if (self.active or std.math.hypot(x - p.at[0], y - p.at[1]) < slop) return false;
    const el = if (hitOf(frame, self.source)) |i| frame.hits.items[i].el else null;
    const given = if (el) |e| (if (e.disabled) null else e.eventsOf()) else null;
    if (given == null or given.?.drag == null and given.?.drag_out == null) {
        self.press = null;
        return false;
    }
    const from: Item = given.?.drag orelse .at(&nothing);
    self.free(gpa);
    if (given.?.drag_out) |o| try self.keepOut(gpa, o);
    var copy = from;
    if (from.size > 0) {
        const bytes = gpa.rawAlloc(from.size, from.alignment, @returnAddress()) orelse return error.OutOfMemory;
        @memcpy(bytes[0..from.size], @as([*]const u8, @ptrCast(from.data))[0..from.size]);
        self.memory = .{ .bytes = bytes[0..from.size], .alignment = from.alignment };
        copy.data = bytes;
    }
    self.start(copy, false);
    return true;
}

/// Something from another app came over the window.
pub fn enter(self: *Dragging) void {
    if (self.active) return;
    self.source = 0;
    self.press = null;
    self.start(null, true);
}

fn start(self: *Dragging, item: ?Item, external: bool) void {
    self.item = item;
    self.external = external;
    self.active = true;
    self.trip = .home;
    self.target = 0;
    self.refused = false;
    self.scrolled_ms = 0;
    self.path.clearRetainingCapacity();
    self.version +%= 1;
}

/// Whether it is to go out to other apps now: it left the window, and has something for them.
pub fn leaves(self: *Dragging, frame: *const Frame) bool {
    const size = frame.viewport_size;
    const in = self.at[0] >= 0 and self.at[1] >= 0 and self.at[0] < size[0] and self.at[1] < size[1];
    if (in or self.trip != .home or self.out == null or frame.hitTest(self.at[0], self.at[1]) != null) return false;
    self.gone(frame);
    return true;
}

/// Whether the system has it: the mouse says nothing of it then.
pub fn isOut(self: *const Dragging) bool {
    return self.trip == .away or self.trip == .visiting;
}

/// It is out of the window, or left it again.
pub fn gone(self: *Dragging, frame: *const Frame) void {
    self.trip = .away;
    for (self.path.items) |gid| _ = self.tellLeft(frame, gid);
    self.path.clearRetainingCapacity();
    self.target = 0;
    self.refused = false;
    self.scrolled_ms = 0;
}

/// Whether box `el` takes what is dragged.
pub fn takes(self: *const Dragging, el: *const Element) bool {
    return self.active and !el.disabled and !el.leaving and (self.external or el.gid != self.source) and self.handlerOf(el) != null;
}

/// What the window's own boxes may take; null for what only other apps do, or give.
pub fn carried(self: *const Dragging) ?Item {
    const i = self.item orelse return null;
    return if (i.id == Item.Id.of(Nothing)) null else i;
}

fn handlerOf(self: *const Dragging, el: *const Element) ?dragging.DropHandler {
    for (el.eventsOf().drops) |d| {
        if (if (self.carried()) |i| d.id == i.id else d.id == Item.Id.of(dragging.Files) or d.id == Item.Id.of(dragging.DroppedText)) return d;
    }
    return null;
}

/// Tells the boxes under the pointer, and the ones it left, and finds where it would drop;
/// whether that changed or a handler ran.
pub fn over(self: *Dragging, gpa: std.mem.Allocator, frame: *const Frame) error{OutOfMemory}!bool {
    self.stale = false;
    const was = .{ self.target, self.refused };
    self.target = 0;
    self.refused = false;
    self.scratch.clearRetainingCapacity();
    var ran = false;
    var e = self.event();
    var i = frame.hitTest(self.at[0], self.at[1]) orelse Frame.no_parent;
    while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        const h = frame.hits.items[i];
        try self.scratch.append(gpa, h.el.gid);
        // It does not drop into itself.
        if (!self.external and h.el.gid == self.source) self.target = 0;
        if (h.el.disabled) continue;
        e.refused = false;
        if (e.propagate) if (h.el.eventsOf().on_drag_over) |f| {
            localize(&e, h);
            f.call(&e);
            ran = true;
        };
        if (self.target != 0 or !self.takes(h.el)) continue;
        if (e.refused) self.refused = true else self.target = h.el.gid;
    }
    if (self.target != 0) self.refused = false;
    std.mem.swap(std.ArrayList(u64), &self.scratch, &self.path);
    for (self.scratch.items) |gid| if (std.mem.indexOfScalar(u64, self.path.items, gid) == null) {
        ran = self.tellLeft(frame, gid) or ran;
    };
    return ran or was[0] != self.target or was[1] != self.refused;
}

/// After a paint: whether what is under a still pointer is no longer what heard of it.
pub fn moved(self: *const Dragging, frame: *const Frame) bool {
    if (!self.active or self.trip == .away) return false;
    if (self.stale) return true;
    const now = if (frame.hitTest(self.at[0], self.at[1])) |i| frame.hits.items[i].el.gid else 0;
    return now != if (self.path.items.len > 0) self.path.items[0] else 0;
}

/// Drops it where it is, or cancels it, and ends the drag; whether something took it.
pub fn finish(self: *Dragging, frame: *const Frame, drop: bool) bool {
    return self.finishWith(frame, drop, false);
}

/// As `finish`, of one another app may have taken.
pub fn finishWith(self: *Dragging, frame: *const Frame, drop: bool, taken: bool) bool {
    if (!self.active) return false;
    var dropped = taken;
    if (drop and self.target != 0) if (hitOf(frame, self.target)) |i| if (self.item) |item| {
        const h = frame.hits.items[i];
        if (self.handlerOf(h.el)) |f| {
            var e = self.event();
            localize(&e, h);
            f.f(f.ctx, &.{ .item = item, .x = e.x, .y = e.y, .local = e.local, .size = e.size, .mods = e.mods });
            dropped = true;
        }
    };
    for (self.path.items) |gid| _ = self.tellLeft(frame, gid);
    if (!self.external) if (hitOf(frame, self.source)) |i| if (frame.hits.items[i].el.eventsOf().on_drag_end) |f| {
        var e: dragging.DragEndEvent = .{ .dropped = dropped };
        f.call(&e);
    };
    self.active = false;
    self.trip = .home;
    self.item = null;
    self.press = null;
    self.source = 0;
    self.target = 0;
    self.refused = false;
    self.scrolled_ms = 0;
    self.path.clearRetainingCapacity();
    self.version +%= 1;
    return dropped;
}

fn tellLeft(self: *const Dragging, frame: *const Frame, gid: u64) bool {
    const h = frame.hits.items[hitOf(frame, gid) orelse return false];
    if (h.el.disabled) return false;
    const f = h.el.eventsOf().on_drag_leave orelse return false;
    var e = self.event();
    localize(&e, h);
    f.call(&e);
    return true;
}

fn event(self: *const Dragging) dragging.DragEvent {
    return .{ .item = self.item, .x = self.at[0], .y = self.at[1], .mods = self.mods };
}

fn localize(e: *dragging.DragEvent, h: Frame.Hit) void {
    const p = h.local(e.x, e.y);
    e.local = .{ p[0] - h.bounds.x, p[1] - h.bounds.y };
    e.size = .{ h.bounds.w, h.bounds.h };
}

fn hitOf(frame: *const Frame, gid: u64) ?u32 {
    for (frame.hits.items, 0..) |h, i| if (h.el.gid == gid and !h.el.leaving) return @intCast(i);
    return null;
}

/// The copy of the box that goes with the pointer.
pub fn ghost(self: *const Dragging, scale: f32) ?Frame.Ghost {
    if (!self.active or self.external or self.trip == .away) return null;
    const p = self.press orelse return null;
    // In whole device pixels, as text is sharp at.
    const dx = @round((self.at[0] - p.at[0]) * scale) / scale;
    const dy = @round((self.at[1] - p.at[1]) * scale) / scale;
    return .{ .gid = self.source, .from = p.from, .transform = scene.Transform.translate(dx, dy).mul(p.around) };
}

/// Scrolls the innermost box that can go on, of those whose edge the pointer is held near;
/// whether one did. It goes faster the nearer the edge.
pub fn scroll(self: *Dragging, frame: *Frame, now_ms: i64) bool {
    if (!self.active) return false;
    const dt: f32 = if (self.scrolled_ms == 0) scroll_step_ms else @floatFromInt(std.math.clamp(now_ms - self.scrolled_ms, 0, 100));
    self.scrolled_ms = 0;
    const size = frame.viewport_size;
    // Dragged out of the window, it is at the window's edge.
    const p: [2]f32 = .{ std.math.clamp(self.at[0], 0, @max(0, size[0] - 1)), std.math.clamp(self.at[1], 0, @max(0, size[1] - 1)) };
    var i = frame.hitTest(p[0], p[1]) orelse Frame.no_parent;
    const done = while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        const h = frame.hits.items[i];
        const c = h.el.computed;
        if (!Frame.isScroller(c)) continue;
        const box = (h.inverse.invert() orelse continue).mapBounds(h.bounds);
        const d = self.pull(box, p, dt);
        if (frame.scrollOf(h.el).by(if (c.overflow_x == .auto or c.overflow_x == .scroll) d[0] else 0, if (c.overflow_y == .auto or c.overflow_y == .scroll) d[1] else 0)) break true;
    } else blk: {
        const d = self.pull(frame.viewportBounds(), p, dt);
        break :blk frame.viewport.by(d[0], d[1]);
    };
    if (done) {
        self.scrolled_ms = @max(now_ms, 1);
        self.stale = true;
    }
    return done;
}

/// How far the pointer at `p` scrolls a box in `dt` milliseconds. Toward an edge it was picked
/// up by, only once it has moved there.
fn pull(self: *const Dragging, box: scene.Bounds, p: [2]f32, dt: f32) [2]f32 {
    var d: [2]f32 = .{ 0, 0 };
    const starts: [2]f32 = .{ box.x, box.y };
    const lens: [2]f32 = .{ box.w, box.h };
    for (&d, p, starts, lens, 0..) |*out, at, from, len, axis| {
        const zone = @min(scroll_zone, len / 4);
        if (zone <= 0) continue;
        const before = from + zone - at;
        const after = at - (from + len - zone);
        const depth = if (before > 0) -before else if (after > 0) after else continue;
        if (self.press) |pr| if ((self.at[axis] - pr.at[axis]) * depth <= 0) continue;
        out.* = std.math.clamp(depth / zone, -1, 1) * scroll_rate * dt / 1000;
    }
    return d;
}

pub fn deadline(self: *const Dragging) ?i64 {
    return if (self.active and self.scrolled_ms != 0) self.scrolled_ms + scroll_step_ms else null;
}
