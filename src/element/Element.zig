//! A box in a frame's element tree: plain data in the frame arena, built by `ui` and read by
//! `Frame`, which fills in its global id, computed style and bounds.

const std = @import("std");
const style_mod = @import("style");
const layout = @import("layout");
const scene = @import("scene");
const text_mod = @import("text");
const events = @import("events.zig");
const Scroll = @import("Scroll.zig");

const Element = @This();

kind: Kind = .div,
key: Key = .none,
class: []const style_mod.Style = &.{},
style: ?*const style_mod.Style = null,
selected: bool = false,
disabled: bool = false,
/// For a text element.
text: []const u8 = "",
/// For an icon element: what it draws, and its size when its style sets none, as an SVG's
/// `width` and `height` attributes give it.
icon: ?*const scene.Icon = null,
icon_size: f32 = 0,
/// For a view element: the view's id, and the root it resolved to this frame.
view: u64 = 0,
resolved: ?*Element = null,
/// Makes the element focusable, under this name: `.focus = .of("search")`.
focus: Key = .none,
/// For a scroll container: a position the view keeps, to scroll from code. Without one the
/// frame keeps it.
scroll: ?*Scroll = null,
/// What the element is to the window when it draws its own title bar.
window_region: WindowRegion = .none,
/// The name bindings refer to in this subtree: `Studio`, `Editor`.
key_context: ?[]const u8 = null,
on_click: ?events.Handler(events.MouseEvent) = null,
on_mouse_down: ?events.Handler(events.MouseEvent) = null,
on_mouse_up: ?events.Handler(events.MouseEvent) = null,
/// Pointer moves over the element, and anywhere while a button pressed on it is held.
on_mouse_move: ?events.Handler(events.MouseEvent) = null,
/// Keys while the element or a descendant has focus, before the keymap sees them.
on_key_down: ?events.Handler(events.KeyEvent) = null,
/// The capture phase, as `addEventListener(…, true)`: from the root down to the target,
/// before any `on_key_down` or `on_mouse_down`. Stopping the event there ends it.
on_key_down_capture: ?events.Handler(events.KeyEvent) = null,
on_mouse_down_capture: ?events.Handler(events.MouseEvent) = null,
actions: []const events.ActionHandler = &.{},

first: ?*Element = null,
last: ?*Element = null,
next: ?*Element = null,

/// The path of keys from the root, positional where unkeyed: what per-element state across
/// frames is keyed by.
gid: u64 = 0,
/// Position in tree order, which is tab order.
order: u32 = 0,
computed: style_mod.Computed = .{},
node: layout.NodeId = 0,
/// The border box in window coordinates, before transforms.
bounds: scene.Bounds = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
/// A text element's lines, from the last layout.
lines: ?*const text_mod.Layout = null,
/// Its entry in the frame's hit list, set when it paints.
hit: u32 = std.math.maxInt(u32),

pub const Kind = enum {
    /// Nothing: what a failed allocation or `ui.none` gives; appending it does nothing.
    none,
    div,
    text,
    /// An SVG-like icon drawn in its content box, in the text color.
    icon,
    /// Where a view's tree goes: the frame resolves it to the view's root, rendering the view
    /// if it changed, and it takes no box of its own.
    view,
};

/// Parts of a title bar the app draws itself. A drag region moves the window from anywhere
/// in it, its descendants included, except over interactive boxes (with click or mouse
/// handlers, a focus name, or a button region). The buttons minimize, maximize or restore,
/// and close the window when clicked.
pub const WindowRegion = enum { none, drag, minimize, maximize, close };

/// A stable identity among siblings, for list items whose position changes.
pub const Key = enum(u64) {
    none = 0,
    _,

    /// A key from an integer, enum or string.
    pub fn of(v: anytype) Key {
        const T = @TypeOf(v);
        var h = std.hash.Wyhash.init(0x6b6579);
        switch (@typeInfo(T)) {
            .pointer => h.update(std.mem.sliceAsBytes(v[0..])),
            .@"enum" => h.update(std.mem.asBytes(&@backingInt(v))),
            .comptime_int => h.update(std.mem.asBytes(&@as(i64, v))),
            else => h.update(std.mem.asBytes(&v)),
        }
        return @fromBackingInt(h.final() | 1);
    }
};

/// Appends `c` and returns this element, so trees nest like markup. Appending `ui.none` (or
/// to it) does nothing.
pub fn child(self: *Element, c: *const Element) *Element {
    if (self.kind == .none or c.kind == .none) return self;
    // Elements other than `ui.none` come from the frame arena and are mutable.
    const m: *Element = @constCast(c);
    m.next = null;
    if (self.last) |l| l.next = m else self.first = m;
    self.last = m;
    return self;
}

pub fn childIf(self: *Element, cond: bool, c: *const Element) *Element {
    return if (cond) self.child(c) else self;
}

pub fn iterator(self: *const Element) Iterator {
    return .{ .at = self.first };
}

/// The children, with view elements replaced by the roots they resolved to.
pub const Iterator = struct {
    at: ?*Element,

    pub fn next(it: *Iterator) ?*Element {
        while (it.at) |e| {
            it.at = e.next;
            if (e.kind != .view) return e;
            if (e.resolved) |r| return r;
        }
        return null;
    }
};
