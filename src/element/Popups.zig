//! Overlays that leave the window. One with `.past_window` that does not fit where it was asked
//! to go is painted into a scene of its own, which the platform shows in a popup window. It is
//! still in the window's coordinates, past its edges: input, focus and what is in it work as
//! in the window.

const std = @import("std");
const scene = @import("scene");
const Element = @import("Element.zig");
const Frame = @import("Frame.zig");
const in_motion = @import("in_motion.zig");
const paint_tree = @import("paint_tree.zig");

const Popups = @This();

/// The first `len` are shown; the rest keep their memory for the next.
items: std.ArrayList(Popup) = .empty,
len: usize = 0,

/// The screen around the window, in the window's logical pixels.
pub const Screen = struct {
    /// Where popups may go. Larger than the screen where the system does not say where the
    /// window is, until a popup it moved tells an edge.
    area: scene.Bounds,
    /// How large one may be.
    size: [2]f32,
};

pub const Popup = struct {
    /// The overlay, by gid.
    gid: u64 = 0,
    /// The popup it belongs to, an index before its own; null for the window.
    parent: ?u32 = null,
    /// The overlay's box, and with it its shadow: what the popup window covers.
    box: scene.Bounds = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    bounds: scene.Bounds = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
    /// False for one the pointer goes through, as a tooltip.
    takes_pointer: bool = true,
    scene: scene.Scene = .{},
};

pub fn deinit(self: *Popups, gpa: std.mem.Allocator) void {
    for (self.items.items) |*p| p.scene.deinit(gpa);
    self.items.deinit(gpa);
}

pub fn shown(self: *const Popups) []Popup {
    return self.items.items[0..self.len];
}

/// Whether a point is on a popup's box, which covers the window.
pub fn covers(self: *const Popups, x: f32, y: f32) bool {
    for (self.shown()) |p| {
        const b = p.box;
        if (x >= b.x and y >= b.y and x < b.x + b.w and y < b.y + b.h) return true;
    }
    return false;
}

/// The popup for overlay `el` in this frame, its scene cleared; null when it is painted in the
/// window. `parent` is the hit entry it hangs off.
pub fn open(frame: *Frame, el: *const Element, parent: u32, env: *const Frame.Env, window: *const scene.Scene) error{OutOfMemory}!?*Popup {
    const screen = env.screen orelse return null;
    const o = el.overlay.?;
    if (o.anchor == .window or o.anchor == .pointer) return null;
    const self = &frame.popups;
    const from = self.enclosing(frame, parent);
    const b = el.bounds;
    const inside = b.x >= 0 and b.y >= 0 and b.x + b.w <= env.viewport[0] and b.y + b.h <= env.viewport[1];
    // What is in a popup would be behind it in the window.
    if (from == null and (!o.past_window or inside)) return null;

    var bounds = paint_tree.subtreeBounds(el, env.scale);
    if (frame.animations.movesTransform(el.gid, env.now_ms) or frame.transitions.movesTransform(el.gid, env.now_ms) or !el.computed.transform.isIdentity())
        bounds = in_motion.transformReach(frame, el, paint_tree.localTransformOf(el), bounds, env.viewport, env.now_ms);
    bounds = aligned(bounds.intersect(screen.area), env.scale);
    if (bounds.isEmpty()) return null;

    if (self.len == self.items.items.len) try self.items.append(env.gpa, .{});
    const p = &self.items.items[self.len];
    self.len += 1;
    p.* = .{ .gid = el.gid, .parent = from, .box = b, .bounds = bounds, .takes_pointer = el.computed.pointer_events, .scene = p.scene };
    p.scene.clear();
    p.scene.scale = env.scale;
    p.scene.reduced_effects = window.reduced_effects;
    p.scene.view = .{ .x = 0, .y = 0, .w = bounds.w, .h = bounds.h };
    return p;
}

/// The popup hit entry `from` is in.
fn enclosing(self: *const Popups, frame: *const Frame, from: u32) ?u32 {
    var i = from;
    while (i < frame.hits.items.len) : (i = frame.hits.items[i].parent) {
        const el = frame.hits.items[i].el;
        if (el.overlay == null) continue;
        for (self.shown(), 0..) |p, n| if (p.gid == el.gid) return @intCast(n);
    }
    return null;
}

/// `b` grown to whole logical and device pixels, so a popup window has its place exactly and
/// its text is as sharp as the window's.
fn aligned(b: scene.Bounds, scale: f32) scene.Bounds {
    const x = edge(b.x, scale, -1);
    const y = edge(b.y, scale, -1);
    return .{ .x = x, .y = y, .w = edge(b.x + b.w, scale, 1) - x, .h = edge(b.y + b.h, scale, 1) - y };
}

fn edge(v: f32, scale: f32, dir: f32) f32 {
    const first = if (dir < 0) @floor(v) else @ceil(v);
    for (0..8) |i| {
        const at = first + dir * @as(f32, @floatFromInt(i));
        if (@abs(at * scale - @round(at * scale)) < 0.01) return at;
    }
    return first;
}

test "a popup's edges are on whole pixels, the logical ones and the screen's" {
    const b = aligned(.{ .x = 10.4, .y = -3.2, .w = 20, .h = 9 }, 1.5);
    try std.testing.expectEqual(scene.Bounds{ .x = 10, .y = -4, .w = 22, .h = 10 }, b);
    try std.testing.expectEqual(@as(f32, 12), edge(9.1, 1.25, 1));
    // A scale with no such pixel near takes the next logical one.
    try std.testing.expectEqual(@as(f32, 10), edge(9.1, 1.0123, 1));
}
