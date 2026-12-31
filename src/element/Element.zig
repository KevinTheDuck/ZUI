//! A box in a frame's element tree: plain data in the frame arena, built by `ui` and read by
//! `Frame`, which fills in its global id, computed style and bounds.

const std = @import("std");
const style_mod = @import("style");
const layout = @import("layout");
const scene = @import("scene");
const text_mod = @import("text");
const events = @import("events.zig");
const dragging = @import("dragging.zig");
const DragOut = @import("core").event.DragOut;
const Scroll = @import("Scroll.zig");
const ui = @import("ui.zig");
const Overlay = @import("Overlay.zig");
const TextInput = @import("TextInput.zig");
const image = @import("image");
const A11y = @import("A11y.zig");
const rich_text = @import("rich_text.zig");
const Canvas = @import("Canvas.zig");

const Element = @This();

/// What an element does on events. Mouse, key and wheel events bubble from the innermost box
/// out; enter, leave, focus, blur, scroll and motion ends go to their element alone.
pub const Handlers = struct {
    /// The name bindings refer to in this subtree: `Studio`, `Editor`.
    key_context: ?[]const u8 = null,
    /// A press and release of the primary button within the element.
    on_click: ?events.Handler(events.MouseEvent) = null,
    /// The second click of two in a row, after its `on_click`.
    on_double_click: ?events.Handler(events.MouseEvent) = null,
    /// A secondary-button press: where a context menu opens.
    on_context_menu: ?events.Handler(events.MouseEvent) = null,
    on_mouse_down: ?events.Handler(events.MouseEvent) = null,
    /// A button is released over the element, or anywhere if it was pressed on it.
    on_mouse_up: ?events.Handler(events.MouseEvent) = null,
    /// Pointer moves over the element, and anywhere while a button pressed on it is held.
    on_mouse_move: ?events.Handler(events.MouseEvent) = null,
    /// The pointer came over the element or one inside it, or left them all.
    on_mouse_enter: ?events.Handler(events.MouseEvent) = null,
    on_mouse_leave: ?events.Handler(events.MouseEvent) = null,
    on_wheel: ?events.Handler(events.WheelEvent) = null,
    /// The primary button held on it for half a second without moving.
    on_long_press: ?events.Handler(events.MouseEvent) = null,
    /// It is dragged with the pointer: see `PanEvent`.
    on_pan: ?events.Handler(events.PanEvent) = null,
    /// Zoomed with two fingers, or the wheel and Ctrl: see `PinchEvent`.
    on_pinch: ?events.Handler(events.PinchEvent) = null,
    /// Its scroll position changed.
    on_scroll: ?events.Handler(events.ScrollEvent) = null,
    /// Its content box was laid out at a new size: see `ResizeEvent`.
    on_resize: ?events.Handler(events.ResizeEvent) = null,
    /// It got or lost focus (its `.focus` key).
    on_focus: ?events.Handler(events.FocusEvent) = null,
    on_blur: ?events.Handler(events.FocusEvent) = null,
    /// Focus came to it or one inside it, or left one: `on_focus` and `on_blur` bubbling, as
    /// the DOM's `focusin` and `focusout`.
    on_focus_in: ?events.Handler(events.FocusEvent) = null,
    on_focus_out: ?events.Handler(events.FocusEvent) = null,
    on_transition_end: ?events.Handler(events.MotionEvent) = null,
    on_animation_end: ?events.Handler(events.MotionEvent) = null,
    /// Keys while the element or a descendant has focus, before the keymap sees them.
    on_key_down: ?events.Handler(events.KeyEvent) = null,
    on_key_up: ?events.Handler(events.KeyEvent) = null,
    /// Committed UTF-8 text and active IME composition while the element or a descendant has focus.
    on_text_input: ?events.Handler(events.TextInputEvent) = null,
    on_text_editing: ?events.Handler(events.TextEditingEvent) = null,
    /// What it carries when dragged: see `dragging.zig`.
    drag: ?dragging.Item = null,
    /// What dragging it out of the window gives other apps.
    drag_out: ?DragOut = null,
    /// What may be dropped on it, by type.
    drops: []const dragging.DropHandler = &.{},
    /// Something is dragged over the element or one inside it, whether or not it takes it.
    on_drag_over: ?events.Handler(dragging.DragEvent) = null,
    /// What was dragged over it left, dropped or was canceled.
    on_drag_leave: ?events.Handler(dragging.DragEvent) = null,
    /// A drag of this element ended.
    on_drag_end: ?events.Handler(dragging.DragEndEvent) = null,
    /// For an overlay: a press outside it and its anchor, or Escape.
    on_dismiss: ?events.Handler(events.DismissEvent) = null,
    /// For an input: its text changed by typing, pasting, cutting, undo or the IME.
    on_change: ?events.Handler(events.ChangeEvent) = null,
    /// For an input: Enter.
    on_submit: ?events.Handler(events.SubmitEvent) = null,
    /// For an input: its caret moved, or its selection or text changed, told once it is painted.
    on_caret: ?events.Handler(events.CaretEvent) = null,
    /// A click on a link in rich text inside it (see `ui.rich`).
    on_link: ?events.Handler(events.LinkEvent) = null,
    /// A text selection ended or was cleared: see `SelectEvent`.
    on_select: ?events.Handler(events.SelectEvent) = null,
    /// The capture phase, as `addEventListener(…, true)`: from the root down to the target,
    /// before any `on_key_down` or `on_mouse_down`. Stopping the event there ends it.
    on_key_down_capture: ?events.Handler(events.KeyEvent) = null,
    on_mouse_down_capture: ?events.Handler(events.MouseEvent) = null,
    actions: []const events.ActionHandler = &.{},
};

pub const empty_handlers: Handlers = .{};
pub const default_computed: style_mod.Computed = .{};

kind: Kind = .div,
key: Key = .none,
class: []const *const style_mod.Style = &.{},
style: ?*const style_mod.Style = null,
selected: bool = false,
disabled: bool = false,
/// While it is hovered, the `group_hover` styles of the boxes in it apply.
group: bool = false,
/// Set once `Frame` assigns `computed`, so reused view arenas detect stale pointers.
styled: bool = false,
/// True while the element is styled inside a leaving subtree (inert to pointer and focus).
leaving: bool = false,
/// What an icon or view element carries, by `kind`.
data: Data = .{ .none = {} },
/// Makes the element focusable, under this name: `.focus = .of("search")`.
focus: Key = .none,
/// While it is dragged, a translucent copy of it follows the pointer.
drag_ghost: bool = true,
/// For a scroll container: a position the view keeps, to scroll from code. Without one the
/// frame keeps it.
scroll: ?*Scroll = null,
/// What the element is to the window when it draws its own title bar.
window_region: WindowRegion = .none,
/// Laid over the element when its parent's next tree drops it, which keeps showing it until
/// the animations and transitions this style starts end: `.leave = &cls.fade_out`.
leave: ?*const style_mod.Style = null,
/// How the element's children enter while others leave.
presence: Presence = .sync,
/// Puts the element in the window's top layer (see `Overlay`).
overlay: ?*const Overlay = null,
/// Its role, name and state for assistive technology (see `A11y`).
a11y: ?*const A11y = null,
handlers: ?*const Handlers = null,
/// What built it, while its view renders: string children become text elements there.
build: ?*ui.Build = null,

/// Whether a parent holds it: an element shows in one place.
attached: bool = false,
first: ?*Element = null,
last: ?*Element = null,
next: ?*Element = null,
/// The children as the frame shows them, when that is not the list above: leaving ones
/// kept in their places, or entering ones held back. Set by each full styling pass.
shown: ?*const []const *Element = null,

/// The path of keys from the root, positional where unkeyed: what per-element state across
/// frames is keyed by. See `idOf`.
gid: u64 = 0,
/// Position in tree order, which is tab order.
order: u32 = 0,
computed: *const style_mod.Computed = &default_computed,
node: layout.NodeId = 0,
/// The border box in window coordinates, before transforms.
bounds: scene.Bounds = .{ .x = 0, .y = 0, .w = 0, .h = 0 },
/// A text element's lines, from the last layout.
lines: ?*const text_mod.Layout = null,
/// Its text as laid out in frame `laid_in` of the text cache, at no width and at the last one
/// asked for: see `text_boxes.linesAt`.
laid_whole: ?*const text_mod.Layout = null,
laid_wrapped: ?*const text_mod.Layout = null,
laid_width: f32 = 0,
laid_in: u32 = 0,
/// Its entry in the frame's hit list, set when it paints.
hit: u32 = std.math.maxInt(u32),

/// The id of the child of `parent` with `key`, or at `index` when it has none. Positional ids
/// are tagged apart from keys, so a key never equals an index.
pub fn idOf(parent: u64, key: Key, index: u32) u64 {
    var h = std.hash.Wyhash.init(parent);
    const b: u64 = if (key != .none) @backingInt(key) else @as(u64, index) << 1;
    h.update(std.mem.asBytes(&b));
    return h.final();
}

pub fn eventsOf(self: *const Element) *const Handlers {
    return self.handlers orelse &empty_handlers;
}

/// The element's focus key, or `.none` while it is in a leaving subtree. An input, or a
/// control by its role, without one is focused by its global id.
pub fn focusKey(self: *const Element) Key {
    if (self.leaving) return .none;
    if (self.focus == .none and (self.kind == .input or (self.role().focusable() and self.a11y.?.focusable))) return @fromBackingInt(self.gid | 1);
    return self.focus;
}

pub fn role(self: *const Element) A11y.Role {
    return if (self.a11y) |a| a.role else .generic;
}

pub const Data = union {
    none: void,
    /// A text element's string.
    text: []const u8,
    /// What an icon draws, and its size when its style sets none, as an SVG's `width` and
    /// `height` attributes give it.
    icon: struct { what: *const scene.Icon, size: *const style_mod.Len },
    /// A view's id, and the root it resolved to this frame.
    view: struct { id: u64, resolved: ?*Element = null },
    input: *const TextInput,
    /// A rich text element's spans, and where it painted them.
    rich: *rich_text.Rich,
    /// An image element's image, as the app has it, and the width-to-height its box keeps
    /// when set (0 takes the image's own once it loads).
    image: struct { entry: *const image.Entry, ratio: f32 = 0 },
    /// What draws a canvas.
    canvas: *const events.Handler(Canvas),
    /// What fills a surface.
    surface: *const Surface,
};

/// What fills a surface: one of `pixels`, `shader` and `gpu`.
pub const Surface = struct {
    /// Pixels the app keeps, which must outlive the view, fitted by `object_fit`.
    pixels: ?*const scene.Pixels = null,
    /// Colors the box, and must outlive the view, as a constant does.
    shader: ?*const scene.Shader = null,
    /// Up to 16 numbers for the shader, its `params`.
    params: []const f32 = &.{},
    /// Draws on a texture as large as the box, each time the window paints.
    gpu: ?events.Handler(scene.Gpu) = null,
    /// Paints again and again, for what moves by itself.
    animate: bool = false,
    /// Blended between pixels when stretched, or each a sharp square.
    smooth: bool = true,
};

pub const Kind = enum {
    /// Nothing: what a failed allocation or `ui.none` gives; appending it does nothing.
    none,
    div,
    text,
    /// An SVG-like icon drawn in its content box, in the text color.
    icon,
    /// A line of editable text (see `TextInput`).
    input,
    /// A raster image drawn in its content box (see `image_boxes`).
    image,
    /// A paragraph of styled spans (see `rich_text`).
    rich,
    /// What the app draws itself, under the children (see `Canvas`).
    canvas,
    /// A texture the app fills, in its content box (see `Surface`).
    surface,
    /// Where a view's tree goes: the frame resolves it to the view's root, rendering the view
    /// if it changed, and it takes no box of its own.
    view,
};

pub const Presence = enum {
    /// Entering children show at once, beside the leaving ones.
    sync,
    /// Entering children wait until no child is leaving, as Vue's `mode="out-in"`.
    out_in,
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
            .@"enum" => int(&h, @backingInt(v)),
            .int, .comptime_int => int(&h, v),
            // By what it holds: the padding between fields is not the value's.
            .@"struct", .optional => hash(&h, v),
            else => h.update(std.mem.asBytes(&v)),
        }
        return @fromBackingInt(h.final() | 1);
    }

    fn hash(h: *std.hash.Wyhash, v: anytype) void {
        switch (@typeInfo(@TypeOf(v))) {
            .@"struct" => |s| inline for (s.field_names) |name| hash(h, @field(v, name)),
            .optional => {
                h.update(&.{@intFromBool(v != null)});
                if (v) |x| hash(h, x);
            },
            .array => for (v) |x| hash(h, x),
            .pointer => |p| if (p.size == .slice) {
                h.update(std.mem.asBytes(&v.len));
                for (v) |x| hash(h, x);
            } else h.update(std.mem.asBytes(&v)),
            .@"enum" => int(h, @backingInt(v)),
            .int, .comptime_int => int(h, v),
            else => h.update(std.mem.asBytes(&v)),
        }
    }

    /// An integer by its value, whatever type holds it: a `usize` index and a `u32` one of the
    /// same number are one key.
    fn int(h: *std.hash.Wyhash, v: anytype) void {
        const wide = if (@TypeOf(v) == comptime_int) @as(i128, v) else std.math.cast(i128, v) orelse return h.update(std.mem.asBytes(&v));
        h.update(std.mem.asBytes(&wide));
    }

    /// A key within this one, for boxes repeated in each of a list's items: a card's
    /// buttons, `Key.of(item.id).with("start")`.
    pub fn with(self: Key, v: anytype) Key {
        const part = of(v);
        var h = std.hash.Wyhash.init(@backingInt(self));
        h.update(std.mem.asBytes(&@backingInt(part)));
        return @fromBackingInt(h.final() | 1);
    }
};

fn asElement(self: *Element, item: anytype) ?*const Element {
    const T = @TypeOf(item);
    if (T == @TypeOf(null)) return null;
    if (comptime isString(T)) return ui.text(self.build orelse return null, .{}, item);
    return switch (@typeInfo(T)) {
        .pointer => item,
        .optional => |info| if (item) |v| self.asElement(@as(info.child, v)) else null,
        else => @compileError("a child is an element, a string, or an optional of one, not " ++ @typeName(T) ++ "; ui.fmt(cx, \"{d}\", .{n}) makes a string of a number"),
    };
}

fn isString(comptime T: type) bool {
    const p = switch (@typeInfo(T)) {
        .pointer => |p| p,
        else => return false,
    };
    return switch (p.size) {
        .slice => p.child == u8,
        .one => switch (@typeInfo(p.child)) {
            .array => |a| a.child == u8,
            else => false,
        },
        else => false,
    };
}

/// Appends `item` (`*Element`, a string, which becomes a text child, an optional of either,
/// or `null`) and returns this element, so trees nest like markup. Appending `null` or
/// `ui.none` does nothing.
pub fn child(self: *Element, item: anytype) *Element {
    if (self.kind == .none) return self;
    const c = self.asElement(item) orelse return self;
    if (c.kind == .none) return self;
    std.debug.assert(c != self);
    // Elements other than `ui.none` come from the frame arena and are mutable.
    const m: *Element = @constCast(c);
    // Added again, it would be cut from its first parent with the siblings after it.
    if (std.debug.runtime_safety and m.attached) @panic("an element was added to a second parent: build one element for each place it shows");
    m.attached = true;
    m.next = null;
    if (self.last) |l| l.next = m else self.first = m;
    self.last = m;
    return self;
}

/// Appends `item` imperatively without returning `self`, avoiding `_ = parent.child(...)` in loops.
pub fn add(self: *Element, item: anytype) void {
    _ = self.child(item);
}

/// Whether `child` takes a `T`: an element, a string, an optional of either, or `null`.
fn isItem(comptime T: type) bool {
    return switch (@typeInfo(T)) {
        .null => true,
        .optional => |o| isItem(o.child),
        .pointer => |p| switch (p.size) {
            .slice => p.child == u8,
            .one => p.child == Element or switch (@typeInfo(p.child)) {
                .array => |a| a.child == u8,
                else => false,
            },
            else => false,
        },
        else => false,
    };
}

/// Appends every element in a slice, array, or tuple `list`, skipping `null` and `ui.none`.
/// One item, as `child` takes, goes in alone, so what takes a component's content by it takes
/// either.
pub fn children(self: *Element, list: anytype) *Element {
    const T = @TypeOf(list);
    if (comptime isItem(T)) return self.child(list);
    switch (@typeInfo(T)) {
        .array => {
            for (list) |item| _ = self.child(item);
        },
        .pointer => |p| switch (p.size) {
            .slice => {
                for (list) |item| _ = self.child(item);
            },
            .one => switch (@typeInfo(p.child)) {
                .array => {
                    for (list.*) |item| _ = self.child(item);
                },
                else => @compileError("children() expects a slice, array, or tuple, got " ++ @typeName(T)),
            },
            else => @compileError("children() expects a slice, array, or tuple, got " ++ @typeName(T)),
        },
        .@"struct" => |s| inline for (s.field_names) |fname| {
            _ = self.child(@field(list, fname));
        },
        else => @compileError("children() expects a slice, array, or tuple, got " ++ @typeName(T)),
    }
    return self;
}

pub fn iterator(self: *const Element) Iterator {
    return .{ .at = self.first, .shown = if (self.shown) |s| s.* else null };
}

/// The children, with view elements replaced by the roots they resolved to.
pub const Iterator = struct {
    at: ?*Element,
    shown: ?[]const *Element = null,

    pub fn next(it: *Iterator) ?*Element {
        if (it.shown) |s| {
            if (s.len == 0) return null;
            it.shown = s[1..];
            return s[0];
        }
        while (it.at) |e| {
            it.at = e.next;
            if (e.kind != .view) return e;
            if (e.data.view.resolved) |r| return r;
        }
        return null;
    }
};

test "an integer's key is by its value, not its type" {
    const three = Key.of(3);
    try std.testing.expectEqual(three, Key.of(@as(u8, 3)));
    try std.testing.expectEqual(three, Key.of(@as(usize, 3)));
    try std.testing.expectEqual(three, Key.of(@as(i32, 3)));
    try std.testing.expect(three != Key.of(@as(i32, -3)));
    try std.testing.expectEqual(Key.of(.{ .list = @as(u8, 1), .row = @as(u32, 9) }), Key.of(.{ .list = 1, .row = @as(usize, 9) }));
}

test "keys within another differ by item and by part" {
    const a = Key.of("go-web").with("start");
    try std.testing.expectEqual(a, Key.of("go-web").with("start"));
    try std.testing.expect(a != Key.of("rust-intro").with("start"));
    try std.testing.expect(a != Key.of("go-web").with("overview"));
    try std.testing.expect(a != .none);
}

test "Element stays compact with Computed and Handlers stored out of line" {
    // Debug builds check which `data` field is read with a hidden tag.
    const tag: usize = if (std.debug.runtime_safety) 8 else 0;
    try std.testing.expect(@sizeOf(Element) <= 224 + tag);
}
