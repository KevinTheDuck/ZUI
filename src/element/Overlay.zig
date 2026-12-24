//! A box in the window's top layer: it paints after the whole tree, outside its ancestors'
//! clips, transforms and opacity, and takes the pointer first. Menus, popovers and tooltips
//! sit beside their parent box; a context menu at a point; modals and toasts where their own
//! `position: fixed` insets put them. Set with `.overlay` on a builder's options.

const std = @import("std");
const scene = @import("scene");
const style = @import("style");
const text = @import("text");

const Overlay = @This();

/// What the box is placed against.
anchor: Anchor = .parent,
/// Which side of the anchor the box goes on.
side: Side = .bottom,
/// How the box lines up along that side: its start with the anchor's start, centered on it,
/// or end with end.
@"align": Align = .start,
/// Space between the anchor and the box.
gap: f32 = 0,
/// Keeps the box in the window: on the opposite side when only that one has room, lined up
/// by the anchor's other edge when that fits and this one does not, then slid along to stay
/// `margin` from the edges.
fit: bool = true,
/// Whether fitting may line the box up by the anchor's other edge; when off it only slides
/// along, as Floating UI's `shift` alone.
flip_align: bool = true,
margin: f32 = 0,
/// Lets the box leave the window when it does not fit there as asked, as the system's menus do,
/// where the platform has popup windows. Not for boxes placed against the window.
past_window: bool = false,

pub const Anchor = union(enum) {
    /// The parent element's border box.
    parent,
    /// A point in window coordinates: where a context menu opened.
    point: [2]f32,
    /// The pointer, which it follows and does not get in the way of: what `side` and `gap` put
    /// beside it, as a preview of what is dragged.
    pointer,
    /// The caret of an input's field, as what completes a word being typed.
    caret: *const text.Field,
    /// The window, by the box's own insets, as `position: fixed` places it.
    window,
};

pub const Side = enum { top, bottom, left, right };
pub const Align = enum { start, center, end };

/// Overlays are laid out against the window, as a fixed box is.
pub const base: style.Style = .{ .name = "overlay", .position = .fixed };
pub const at_pointer: style.Style = .{ .name = "overlay", .position = .fixed, .pointer_events = false };

/// Where a box of `size` goes against `anchor`, in a window of `viewport`. One that may leave it
/// does when it would have to move to stay, to where it fits in `screen`.
pub fn position(self: Overlay, anchor: scene.Bounds, size: [2]f32, viewport: [2]f32, screen: ?scene.Bounds) [2]f32 {
    const in_window = self.positionIn(anchor, size, .{ .x = 0, .y = 0, .w = viewport[0], .h = viewport[1] });
    if (!self.fit or !self.past_window) return in_window;
    const area = screen orelse return in_window;
    var asked = self;
    asked.fit = false;
    if (std.meta.eql(in_window, asked.positionIn(anchor, size, area))) return in_window;
    return self.positionIn(anchor, size, area);
}

fn positionIn(self: Overlay, anchor: scene.Bounds, size: [2]f32, area: scene.Bounds) [2]f32 {
    const vertical = self.side == .top or self.side == .bottom;
    const main: u1 = if (vertical) 1 else 0;
    const cross: u1 = 1 - main;
    const a_pos: [2]f32 = .{ anchor.x, anchor.y };
    const a_size: [2]f32 = .{ anchor.w, anchor.h };

    const before = a_pos[main] - self.gap - size[main];
    const after = a_pos[main] + a_size[main] + self.gap;
    const wants_after = self.side == .bottom or self.side == .right;
    var at: [2]f32 = undefined;
    at[main] = if (wants_after) after else before;
    at[cross] = switch (self.@"align") {
        .start => a_pos[cross],
        .center => a_pos[cross] + (a_size[cross] - size[cross]) / 2,
        .end => a_pos[cross] + a_size[cross] - size[cross],
    };
    if (!self.fit) return at;

    const lo: [2]f32 = .{ area.x + self.margin, area.y + self.margin };
    const hi: [2]f32 = .{ area.x + area.w - self.margin, area.y + area.h - self.margin };
    const room_after = hi[main] - after;
    const room_before = before + size[main] - lo[main];
    const fits_after = room_after >= size[main];
    const fits_before = room_before >= size[main];
    // As Floating UI's `flip` with its best-fit fallback: the asked-for side when it fits,
    // else the other when that one does, else whichever has more room.
    const use_after = if (wants_after)
        fits_after or (!fits_before and room_after >= room_before)
    else
        !fits_before and (fits_after or room_after > room_before);
    at[main] = if (use_after) after else before;
    const end_aligned = a_pos[cross] + a_size[cross] - size[cross];
    if (self.flip_align) switch (self.@"align") {
        .start => if (at[cross] + size[cross] > hi[cross] and end_aligned >= lo[cross]) {
            at[cross] = end_aligned;
        },
        .end => if (at[cross] < lo[cross] and a_pos[cross] + size[cross] <= hi[cross]) {
            at[cross] = a_pos[cross];
        },
        .center => {},
    };
    for ([_]u1{ main, cross }) |axis| at[axis] = @max(lo[axis], @min(at[axis], hi[axis] - size[axis]));
    return at;
}

const testing = std.testing;

fn box(x: f32, y: f32, w: f32, h: f32) scene.Bounds {
    return .{ .x = x, .y = y, .w = w, .h = h };
}

test "a box goes below its anchor, start-aligned, by default" {
    const o: Overlay = .{ .gap = 4 };
    try testing.expectEqual([2]f32{ 100, 134 }, o.position(box(100, 100, 80, 30), .{ 120, 60 }, .{ 800, 600 }, null));
}

test "sides and alignments" {
    const a = box(100, 100, 80, 30);
    const s: [2]f32 = .{ 40, 20 };
    const v: [2]f32 = .{ 800, 600 };
    try testing.expectEqual([2]f32{ 120, 78 }, (Overlay{ .side = .top, .@"align" = .center, .gap = 2 }).position(a, s, v, null));
    try testing.expectEqual([2]f32{ 140, 130 }, (Overlay{ .side = .bottom, .@"align" = .end }).position(a, s, v, null));
    try testing.expectEqual([2]f32{ 180, 105 }, (Overlay{ .side = .right, .@"align" = .center }).position(a, s, v, null));
    try testing.expectEqual([2]f32{ 60, 110 }, (Overlay{ .side = .left, .@"align" = .end }).position(a, s, v, null));
}

test "a box with no room below flips above, and slides in from the window's edge" {
    const o: Overlay = .{ .gap = 4, .margin = 8 };
    // Near the bottom right: above the anchor, lined up with its right edge.
    try testing.expectEqual([2]f32{ 660, 436 }, o.position(box(700, 500, 80, 30), .{ 120, 60 }, .{ 800, 600 }, null));
    // Without fit it stays where it was asked to be.
    const loose: Overlay = .{ .gap = 4, .fit = false };
    try testing.expectEqual([2]f32{ 700, 534 }, loose.position(box(700, 500, 80, 30), .{ 120, 60 }, .{ 800, 600 }, null));
}

test "a box wider than either alignment allows slides to stay in the window" {
    const o: Overlay = .{ .margin = 8 };
    try testing.expectEqual([2]f32{ 8, 40 }, o.position(box(20, 10, 30, 30), .{ 300, 50 }, .{ 200, 600 }, null));
}

test "with room on neither side, the box takes the roomier one and stays in the window" {
    const o: Overlay = .{};
    // 100 tall in a 120 tall window, anchor at 70: 20 below, 70 above.
    try testing.expectEqual([2]f32{ 0, 0 }, o.position(box(0, 70, 10, 30), .{ 50, 100 }, .{ 400, 120 }, null));
    // Asked for above, anchor at 10: 10 above, 80 below.
    const up: Overlay = .{ .side = .top };
    try testing.expectEqual([2]f32{ 0, 20 }, up.position(box(0, 10, 10, 10), .{ 50, 100 }, .{ 400, 120 }, null));
}

test "without flipping its alignment a box slides in from the window's edge" {
    const a = box(700, 100, 75, 28);
    const o: Overlay = .{ .gap = 4, .margin = 8, .flip_align = false };
    try testing.expectEqual([2]f32{ 612, 132 }, o.position(a, .{ 180, 97 }, .{ 800, 600 }, null));
    const flipping: Overlay = .{ .gap = 4, .margin = 8 };
    try testing.expectEqual([2]f32{ 595, 132 }, flipping.position(a, .{ 180, 97 }, .{ 800, 600 }, null));
}

test "a point anchor places a context menu at the pointer, flipping at the window's edges" {
    const at: Overlay = .{ .anchor = .{ .point = .{ 790, 590 } } };
    const p = box(790, 590, 0, 0);
    try testing.expectEqual([2]f32{ 670, 530 }, at.position(p, .{ 120, 60 }, .{ 800, 600 }, null));
}

test "a box that may leave the window does when it does not fit as asked, within the screen" {
    const o: Overlay = .{ .gap = 4, .margin = 8, .past_window = true };
    const v: [2]f32 = .{ 800, 600 };
    const screen = box(-100, -200, 1000, 900);
    const s: [2]f32 = .{ 120, 60 };
    // It fits: in the window.
    try testing.expectEqual([2]f32{ 100, 134 }, o.position(box(100, 100, 80, 30), s, v, screen));
    // Past the bottom and the right edge, as asked.
    try testing.expectEqual([2]f32{ 700, 594 }, o.position(box(700, 560, 80, 30), s, v, screen));
    // The screen's own edges: above the anchor, and lined up with its right edge.
    try testing.expectEqual([2]f32{ 700, 576 }, o.position(box(700, 640, 80, 30), s, v, screen));
    try testing.expectEqual([2]f32{ 750, 134 }, o.position(box(790, 100, 80, 30), s, v, screen));
    // Without popup windows it stays in.
    try testing.expectEqual([2]f32{ 660, 496 }, o.position(box(700, 560, 80, 30), s, v, null));
}
