//! Turns window events into what elements see, against the frame last painted: hover and
//! active states along the path under the pointer, focus with tab order and `focus_visible`
//! after keyboard use, mouse and key handlers bubbling from the target up, and keystroke
//! sequences matched against the keymap into actions; and scrolling by wheel, keys and the
//! scrollbars' thumbs and tracks.

const std = @import("std");
const core = @import("core");
const style = @import("style");
const element = @import("element");
const Keymap = @import("Keymap.zig");
const editing = @import("editing.zig");
const Dragging = @import("Dragging.zig");
const Gestures = @import("Gestures.zig");
const Touch = @import("Touch.zig");
const ev = core.event;
const Frame = element.Frame;
const Element = element.Element;
const Keystroke = Keymap.Keystroke;

const Input = @This();

gpa: std.mem.Allocator,
keymap: *const Keymap,
/// How long a partial sequence ("g" of "g g") waits for its next key.
sequence_timeout_ms: i64 = 1000,
/// Wheel, key and scrollbar page scrolls ease to their target, as in Chromium; off, they jump.
smooth_scroll: bool = true,

pointer: ?[2]f32 = null,
/// Where the pointer last was, for the leave events of it going away.
last_pointer: [2]f32 = .{ 0, 0 },
/// Global ids of the box under the pointer and its ancestors, innermost first.
hovered: std.ArrayList(u64) = .empty,
/// The hovered path when a button went down, until it comes up.
active: std.ArrayList(u64) = .empty,
pressed: ?ev.MouseButton = null,
/// The box a press was on, and where on it.
press_spot: ?Spot = null,
focused: Element.Key = .none,
/// What had focus before the last press moved it.
focused_before: Element.Key = .none,
focus_visible: bool = false,
/// The focused input for which no on-screen keyboard is to come up.
keyboard_away: Element.Key = .none,
/// The focus `on_focus` last went to: what `on_blur` goes to when it moves.
focus_told: Element.Key = .none,
/// Incremented whenever hovered, active, focused, or focus_visible changes.
states_version: u64 = 0,
pending: [Keymap.max_keys]Keystroke = undefined,
pending_len: u8 = 0,
/// What the pending keys do on their own, if the sequence goes no further.
pending_action: ?element.Action = null,
pending_deadline: i64 = 0,
scratch: std.ArrayList(u64) = .empty,
/// A box with `.drag`, or something from another app, being dragged.
dragging: Dragging = .{},
/// A press that may become a long press or a pan.
gestures: Gestures = .{},
/// Fingers on a touch screen.
touch: Touch = .{},
/// The box fingers on a touchpad scroll, by gid, and how fast.
coast: ?struct { gid: u64, at: [2]f32 = .{ 0, 0 }, trail: Gestures.Trail = .{} } = null,
/// A scrollbar thumb being dragged.
drag: ?Drag = null,
/// Focus moved from code: the next frame scrolls the focused box into view.
reveal: bool = false,
/// A box to scroll into view once laid out, as `revealFocus` does for focus, without focusing
/// it: the active item of a list that focus stays outside of.
reveal_key: Element.Key = .none,
reveal_how: Reveal = .{},
/// The focused box and its ancestors, by gid: what `focus_within` matches.
focus_path: std.ArrayList(u64) = .empty,
/// What the focused box offered when the last frame was laid out.
scope: Scope = .{},
/// A scrollbar arrow or track held down, which scrolls on after a moment.
held: ?Held = null,
/// What inputs copy to and paste from; the app sets it.
clipboard: ?editing.Clipboard = null,
/// Keys changed what is selected in the focused input since the primary selection had it.
selected: bool = false,
/// The latest time events or ticks brought.
now_ms: i64 = 0,
/// The focused input by global id (0 when focus is elsewhere), and when its caret last
/// moved: it shows steadily then, blinks, and rests shown after a while.
caret_gid: u64 = 0,
caret_since: i64 = 0,
/// Whether the caret showed in the last frame drawn.
caret_drawn: bool = false,
/// The window does not have the system's focus, and shows no caret.
away: bool = false,
input_pressed: bool = false,
/// A press in an input, whose drag selects: by words after a double click.
selecting: ?Selecting = null,
/// Tab past the last box leaves the window rather than going around: a page goes on after it.
tab_leaves: bool = false,

/// The window's text selection, outside inputs: see `element.selecting`.
text_selection: text_select.State = .{},
/// The selectable text of the selection's area, gathered from the frame when needed.
text_items: text_select.Items = .{},
/// A left press went to selectable text: its release tells `on_select`.
text_pressed: bool = false,
/// The text box `on_select` last told of a selection, which hears when it is cleared.
text_told: u64 = 0,
/// A selection dragged past the box that scrolls it: when it last scrolled, 0 when it is not.
text_scrolled_ms: i64 = 0,

/// A drag selecting in an input, by characters, words or lines, from what it started on.
const Selecting = struct {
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
const text_select = element.selecting;

const blink_ms = 500;
/// How much a pixel of wheel with Ctrl zooms: a fifth larger or smaller a notch.
const wheel_zoom = 1.0015;
const blink_for_ms = 10_000;

const Held = struct {
    gid: u64,
    axis: u1,
    part: element.Scroll.Part,
    since_ms: i64,
    /// Past the delay: it glides while the pointer is on its part.
    started: bool = false,
};

/// Chromium's: a held arrow or track waits 250 ms, then scrolls on at its step 20 times a
/// second (the main thread's 50 ms timer, which the compositor turns into a steady speed).
const autoscroll_delay_ms = 250;
const autoscroll_rate = 20;

const Drag = struct {
    gid: u64,
    axis: u1,
    /// The pointer's distance from the thumb's start along the track.
    grab: f32,
};

pub const Error = error{OutOfMemory};

pub const Effects = struct {
    /// States changed or a handler ran: build and paint a new frame.
    redraw: bool = false,
    /// A window button was clicked: what the platform window should do.
    window: ?WindowAction = null,
    /// The pointer's shape over what it is on, or over what it pressed.
    cursor: ev.Cursor = .default,
    /// A key, its text, a wheel, a finger or a pinch did something here, so that it is not for a page around the window.
    taken: bool = false,
    /// The drag left the window: what the system should offer other apps, valid until it ends.
    drag_out: ?ev.DragOut = null,
};

pub const WindowAction = enum { minimize, toggle_maximize, close };

pub fn init(gpa: std.mem.Allocator, keymap: *const Keymap) Input {
    return .{ .gpa = gpa, .keymap = keymap };
}

pub fn deinit(self: *Input) void {
    self.hovered.deinit(self.gpa);
    self.active.deinit(self.gpa);
    self.focus_path.deinit(self.gpa);
    self.scratch.deinit(self.gpa);
    self.text_items.deinit(self.gpa);
    self.dragging.deinit(self.gpa);
}

/// What the frame's style pass asks for each element's states.
pub fn states(self: *Input) Frame.States {
    return .{ .ctx = self, .f = statesOf };
}

fn statesOf(ctx: *anyopaque, el: *const Element) style.Style.States {
    const self: *Input = @ptrCast(@alignCast(ctx));
    const fk = el.focusKey();
    return .{
        .hover = has(self.hovered.items, el.gid),
        .active = has(self.active.items, el.gid),
        .focus_within = has(self.focus_path.items, el.gid),
        // Inputs show focus however it came, as `:focus-visible` matches them.
        .focus_visible = fk != .none and fk == self.focused and (self.focus_visible or el.kind == .input),
        .can_drop = self.dragging.takes(el),
        .drag_over = self.dragging.active and el.gid == self.dragging.target,
        .dragging = self.dragging.active and !self.dragging.external and el.gid == self.dragging.source,
    };
}

fn has(list: []const u64, gid: u64) bool {
    return std.mem.indexOfScalar(u64, list, gid) != null;
}

pub fn handle(self: *Input, frame: *Frame, e: ev.Event, now_ms: i64) Error!Effects {
    var fx: Effects = .{};
    self.now_ms = now_ms;
    switch (e) {
        .mouse_moved => |p| {
            self.point(p.x, p.y);
            if (self.dragging.isOut()) return .{ .cursor = .grabbing };
            if (self.dragging.active and !self.dragging.external or try self.beginDrag(frame, p)) {
                try self.dragTo(frame, p, now_ms);
                // The system takes drags of the pointer alone.
                const out = if (!self.touch.pressing() and self.dragging.leaves(frame)) self.dragging.out else null;
                return .{ .redraw = true, .cursor = self.cursor(frame), .drag_out = out };
            }
            const panned = self.gestures.panning();
            if (self.gestures.moved(.{ p.x, p.y }, now_ms)) |pan| fx.redraw = tellPan(frame, panned, pan, p.mods);
            if (frame.follows_pointer) fx.redraw = true;
            if (self.selecting) |s| if (self.pressed == .left) {
                self.dragSelect(frame, s, p.x, p.y);
                _ = try self.scrollText(frame, .{ p.x, p.y }, now_ms);
                fx.redraw = true;
            };
            if (self.text_selection.dragging and self.pressed == .left) {
                fx.redraw = try self.dragText(frame, p.x, p.y) or fx.redraw;
                fx.redraw = try self.scrollText(frame, .{ p.x, p.y }, now_ms) or fx.redraw;
            }
            if (self.drag) |d| {
                fx.redraw = dragThumb(frame, d, .{ p.x, p.y });
                fx.cursor = .default;
                return fx;
            }
            if (self.held != null) {
                fx.redraw = self.glideHeld(frame, now_ms);
                fx.cursor = .default;
                return fx;
            }
            fx.redraw = try self.rehover(frame) or fx.redraw;
            if (wakeBars(frame, p.x, p.y, now_ms)) fx.redraw = true;
            const target = if (self.pressed != null) self.find(frame, self.active.items) else frame.hitTest(p.x, p.y);
            var me: element.MouseEvent = .{ .x = p.x, .y = p.y, .mods = p.mods, .held = self.pressed };
            if (target) |t| fx.redraw = bubble(frame, t, "on_mouse_move", &me) or fx.redraw;
        },
        .mouse_left => {
            self.pointer = null;
            // Edge-scrolling a selection needs the pointer: it stops with it.
            self.text_scrolled_ms = 0;
            if (self.held != null) _ = self.glideHeld(frame, now_ms);
            fx.redraw = try self.rehover(frame);
        },
        .mouse_down => |b| {
            self.point(b.x, b.y);
            // Another button pressed in a drag is not a press on what is under it.
            if (self.dragging.active) return .{ .cursor = self.cursor(frame) };
            self.dragging.press = null;
            self.focused_before = self.focused;
            _ = self.endPan(frame);
            const dismissed = dismissOutside(frame, frame.hitTest(b.x, b.y));
            _ = Touch.halt(frame, frame.hitTest(b.x, b.y), now_ms);
            if (dismissed) fx.redraw = true;
            if (b.button == .left) if (self.pressBar(frame, b.x, b.y, now_ms)) {
                fx.redraw = true;
                return fx;
            };
            _ = try self.rehover(frame);
            if (!std.mem.eql(u64, self.active.items, self.hovered.items)) self.states_version +%= 1;
            try self.active.resize(self.gpa, self.hovered.items.len);
            @memcpy(self.active.items, self.hovered.items);
            self.pressed = b.button;
            fx.redraw = true;
            const hit = frame.hitTest(b.x, b.y);
            self.press_spot = if (hit) |t| .of(frame, t, b.x, b.y) else null;
            var me = mouseEvent(b);
            me.dismissed = dismissed;
            if (hit) |t| {
                _ = capture(frame, t, "on_mouse_down_capture", &me);
                // As in the DOM: stopping the press ends its propagation, not the click after.
                if (!me.propagate) return fx;
            }
            self.focusAt(frame, hit);
            if (hit) |t| {
                _ = bubble(frame, t, "on_mouse_down", &me);
                if (b.button == .right) {
                    var menu = mouseEvent(b);
                    _ = bubble(frame, t, "on_context_menu", &menu);
                }
                if (b.button == .left) if (inputOf(frame, t) != null) {
                    // Handled there, a press on the gutter leaves the text alone.
                    const line = frame.regionAt(t, b.x, b.y);
                    self.input_pressed = true;
                    if (line == null or me.propagate) self.pressInput(frame.hits.items[t], b, line);
                    try self.clearText(frame);
                    self.gestures.pressed(frame, t, null, .{ b.x, b.y }, now_ms);
                } else {
                    const pan = if (me.keeps_selection) null else Gestures.panned(frame, t);
                    // What can be dragged is not selected by dragging over it.
                    if (!me.keeps_selection and pan == null and !self.dragging.pressed(frame, t, b.x, b.y)) try self.pressText(frame, t, b);
                    self.gestures.pressed(frame, t, pan, .{ b.x, b.y }, now_ms);
                };
                if (b.button == .middle and me.propagate) try self.pastePrimary(frame, t, b);
            } else if (b.button == .left) try self.clearText(frame);
        },
        .mouse_up => |b| {
            self.point(b.x, b.y);
            // The system lifts the button as it takes the drag.
            if (self.dragging.isOut()) return .{ .cursor = .grabbing };
            if (self.dragging.active and !self.dragging.external) {
                if (b.button != .left) return .{ .cursor = self.cursor(frame) };
                try self.dragTo(frame, .{ .window = b.window, .x = b.x, .y = b.y, .mods = b.mods }, now_ms);
                _ = try self.endDrag(frame, true);
                return .{ .redraw = true, .cursor = self.cursor(frame) };
            }
            self.dragging.press = null;
            if (self.drag != null or self.held != null) {
                self.release(frame);
                _ = try self.rehover(frame);
                fx.redraw = true;
                return fx;
            }
            _ = try self.rehover(frame);
            fx.redraw = true;
            const panned = self.gestures.panning();
            const lifted = if (b.button == .left) self.gestures.released(.{ b.x, b.y }, now_ms) else Gestures.Release{};
            if (lifted.pan) |pan| _ = tellPan(frame, panned, pan, b.mods);
            if (frame.hitTest(b.x, b.y)) |hit| {
                var me = mouseEvent(b);
                _ = bubble(frame, hit, "on_mouse_up", &me);
            }
            // A click is the primary button's, and goes to the innermost box both the press and
            // the release were in.
            const at = if (self.press_spot) |s| s.follow(frame, b.x, b.y) else .{ b.x, b.y };
            if (frame.hitTest(at[0], at[1])) |hit| {
                if (self.pressed == b.button and b.button == .left and !lifted.gesture) {
                    var on = b;
                    on.x, on.y = at;
                    var i = hit;
                    while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
                        if (has(self.active.items, frame.hits.items[i].el.gid)) {
                            const el = frame.hits.items[i].el;
                            const p = frame.hits.items[i].local(on.x, on.y);
                            if (element.rich_text.linkAt(el, self.gpa, p[0], p[1])) |id| {
                                var link: element.LinkEvent = .{ .link = id, .x = on.x, .y = on.y };
                                _ = bubble(frame, i, "on_link", &link);
                            }
                            var click = mouseEvent(on);
                            _ = bubble(frame, i, "on_click", &click);
                            if (b.clicks == 2) {
                                var twice = mouseEvent(on);
                                _ = bubble(frame, i, "on_double_click", &twice);
                            }
                            fx.window = windowButton(frame, i);
                            break;
                        }
                    }
                }
            }
            if (self.active.items.len > 0) self.states_version +%= 1;
            self.active.clearRetainingCapacity();
            self.pressed = null;
            self.press_spot = null;
            if (self.selecting != null) {
                self.text_scrolled_ms = 0;
                self.selected = true;
                self.setPrimary(frame);
            }
            self.selecting = null;
            if (self.text_pressed and b.button == .left) {
                self.text_pressed = false;
                self.text_selection.dragging = false;
                self.text_scrolled_ms = 0;
                try self.tellSelect(frame);
            }
        },
        .mouse_wheel => |w| {
            self.point(w.x, w.y);
            // A wheel turned somewhere new is the pointer arriving there first.
            fx.redraw = try self.rehover(frame);
            // Shift turns a vertical wheel sideways.
            const d: [2]f32 = if (w.mods.shift and w.dx == 0) .{ w.dy, 0 } else .{ w.dx, w.dy };
            const hit = frame.hitTest(w.x, w.y);
            var we: element.WheelEvent = .{ .x = w.x, .y = w.y, .dx = d[0], .dy = d[1], .mods = w.mods };
            if (hit) |t| fx.redraw = bubble(frame, t, "on_wheel", &we) or fx.redraw;
            if (we.scroll and w.mods.primary()) if (hit) |t| {
                var pe: element.PinchEvent = .{ .phase = .move, .scale = std.math.pow(f32, wheel_zoom, -w.dy), .x = w.x, .y = w.y, .mods = w.mods };
                if (bubble(frame, t, "on_pinch", &pe)) {
                    we.scroll = false;
                    fx.redraw = true;
                }
            };
            fx.taken = !we.scroll or if (w.touchpad)
                self.follow(frame, hit, d, now_ms)
            else if (hit) |t|
                self.scrollFrom(frame, t, d, .wheel, now_ms)
            else
                self.scrollBy(&frame.viewport, d, .wheel, now_ms);
            fx.redraw = fx.redraw or fx.taken;
        },
        .scroll_released => if (self.coast) |*k| {
            const v = k.trail.velocity(now_ms);
            if (scrollAt(frame, k.gid)) |s| fx.redraw = s.flingAt(v, .even, now_ms);
            self.coast = null;
        },
        .touch => |t| fx = try Touch.handle(self, frame, t, now_ms),
        .pinch => |p| {
            self.point(p.x, p.y);
            fx.redraw = try self.rehover(frame);
            var pe: element.PinchEvent = .{ .phase = switch (p.phase) {
                .start => .start,
                .move => .move,
                .end => .end,
            }, .scale = p.scale, .x = p.x, .y = p.y, .mods = p.mods };
            if (frame.hitTest(p.x, p.y)) |t| fx.taken = bubble(frame, t, "on_pinch", &pe);
            fx.redraw = fx.redraw or fx.taken;
        },
        .key_down => |k| {
            if (self.dragging.active and !self.dragging.external and k.code == .escape) {
                _ = try self.endDrag(frame, false);
                return .{ .redraw = true, .taken = true, .cursor = self.cursor(frame) };
            }
            if (!Keystroke.isModifier(k.code)) {
                var heard = false;
                fx.taken = self.keyDown(frame, k, now_ms, &heard);
                fx.redraw = fx.taken or heard;
            }
        },
        .key_up => |k| {
            self.setPrimary(frame);
            if (!Keystroke.isModifier(k.code)) if (self.focusTarget(frame)) |target| {
                var ke: element.KeyEvent = .{ .code = k.code, .mods = k.mods, .repeat = k.repeat };
                fx.redraw = bubbleFocused(frame, target, "on_key_up", &ke);
            };
        },
        .text_input => |t| {
            if (self.focusTarget(frame)) |target| {
                var te: element.TextInputEvent = .{ .text = t.text, .before = t.before, .after = t.after };
                fx.redraw = bubbleFocused(frame, target, "on_text_input", &te);
                if (te.propagate) if (inputOf(frame, target)) |el| {
                    const f = el.data.input.field;
                    const v = f.version;
                    if (!el.data.input.read_only) editing.widen(f, t.before, t.after);
                    try editing.insertText(f, self.gpa, t.text, .insert, .of(el.data.input));
                    self.edited(el, .{ .handled = true, .changed = f.version != v });
                    fx.redraw = true;
                };
                fx.taken = fx.redraw;
            }
        },
        .pasted => |t| if (self.typedIn(frame)) |el| {
            const f = el.data.input.field;
            const v = f.version;
            try editing.insertText(f, self.gpa, t.text, .other, .of(el.data.input));
            self.edited(el, .{ .handled = true, .changed = f.version != v });
            fx.redraw = true;
        },
        .text_selected => |t| if (self.typedIn(frame)) |el| {
            const f = el.data.input.field;
            const a, const b = f.selection();
            f.select(editing.byChars(f, a, t.start), editing.byChars(f, b, t.end));
            self.edited(el, .{ .handled = true });
            fx.redraw = true;
        },
        .text_editing => |t| {
            if (self.focusTarget(frame)) |target| {
                var te: element.TextEditingEvent = .{ .text = t.text, .start = t.start, .length = t.length };
                fx.redraw = bubbleFocused(frame, target, "on_text_editing", &te);
                if (te.propagate) if (inputOf(frame, target)) |el| if (!el.data.input.read_only) {
                    try el.data.input.field.compose(self.gpa, t.text, codepointsToBytes(t.text, t.start));
                    self.caret_since = now_ms;
                    self.states_version +%= 1;
                    fx.redraw = true;
                };
            }
        },
        .drop_moved => |p| {
            self.dragging.enter();
            if (self.dragging.isOut()) self.dragging.trip = .visiting;
            try self.dragTo(frame, p, now_ms);
            fx.redraw = true;
            fx.taken = self.dragging.target != 0 or if (frame.hitTest(p.x, p.y)) |i| inputOf(frame, i) != null else false;
        },
        .drop_left => if (self.dragging.isOut()) {
            self.dragging.gone(frame);
            self.states_version +%= 1;
            fx.redraw = true;
        } else {
            fx.redraw = try self.endDrag(frame, false);
        },
        .dropped => |d| {
            if (self.dragging.isOut() and self.dragging.carried() != null) {
                try self.dragTo(frame, .{ .window = d.window, .x = d.x, .y = d.y, .mods = d.mods }, now_ms);
                _ = try self.endDrag(frame, true);
            } else try self.dropExternal(frame, d, now_ms);
            fx.redraw = true;
        },
        .drag_out_done => |d| if (self.dragging.isOut()) {
            _ = self.dragging.finishWith(frame, false, d.dropped);
            self.pressed = null;
            self.states_version +%= 1;
            _ = try self.rehover(frame);
            fx.redraw = true;
        },
        .focus_lost => {
            self.away = true;
            self.text_scrolled_ms = 0;
            fx.redraw = self.pending_len > 0 or (self.caret_gid != 0 and self.caret_drawn);
            self.clearPending();
            fx.redraw = try self.dropPress(frame) or fx.redraw;
            self.touch.reset();
            if (dismissPopups(frame)) fx.redraw = true;
        },
        .focus_gained => {
            self.away = false;
            self.caret_since = now_ms;
            fx.redraw = self.caret_gid != 0;
        },
        // A popup window does not go with it.
        .moved => fx.redraw = dismissPopups(frame),
        else => {},
    }
    if (self.tellFocus(frame)) fx.redraw = true;
    fx.cursor = self.cursor(frame);
    return fx;
}

/// Lets go of what is pressed, dragged or selected, with no click; whether there was any.
pub fn dropPress(self: *Input, frame: *Frame) Error!bool {
    var any = self.active.items.len > 0;
    self.text_scrolled_ms = 0;
    if (any) self.states_version +%= 1;
    self.active.clearRetainingCapacity();
    self.pressed = null;
    self.selecting = null;
    self.text_selection.dragging = false;
    self.text_pressed = false;
    self.release(frame);
    any = self.endPan(frame) or any;
    if (!self.dragging.external and !self.dragging.isOut()) any = try self.endDrag(frame, false) or any;
    self.dragging.press = null;
    return any;
}

/// Scrolls with fingers on a touchpad, at once, and notes how fast for when they let go.
fn follow(self: *Input, frame: *Frame, hit: ?u32, d: [2]f32, now_ms: i64) bool {
    const gid = scrollerAt(frame, hit, d) orelse {
        self.coast = null;
        return false;
    };
    if (self.coast == null or self.coast.?.gid != gid) {
        self.coast = .{ .gid = gid };
        self.coast.?.trail.add(.{ 0, 0 }, now_ms);
    }
    const k = &self.coast.?;
    k.at = .{ k.at[0] + d[0], k.at[1] + d[1] };
    k.trail.add(k.at, now_ms);
    return scrollAt(frame, gid).?.by(d[0], d[1]);
}

/// Where on a box a press was, in the box's own coordinates.
const Spot = struct {
    gid: u64,
    from: [2]f32,
    on: [2]f32,

    /// How far a pointer kept still may go.
    const slop = 4;

    fn of(frame: *const Frame, i: u32, x: f32, y: f32) Spot {
        const h = frame.hits.items[i];
        const p = h.local(x, y);
        return .{ .gid = h.el.gid, .from = .{ x, y }, .on = .{ p[0] - h.bounds.x, p[1] - h.bounds.y } };
    }

    /// Where a release at the point counts as: on the box, when the layout moved it from under
    /// a pointer kept still, as the message of the field a press leaves does to what is below.
    fn follow(self: Spot, frame: *const Frame, x: f32, y: f32) [2]f32 {
        if (std.math.hypot(x - self.from[0], y - self.from[1]) >= slop) return .{ x, y };
        const h = frame.hits.items[hitOf(frame, self.gid) orelse return .{ x, y }];
        if (frame.onHit(h, x, y)) return .{ x, y };
        const out = h.inverse.invert() orelse return .{ x, y };
        return out.apply(h.bounds.x + self.on[0], h.bounds.y + self.on[1]);
    }
};

fn point(self: *Input, x: f32, y: f32) void {
    self.pointer = .{ x, y };
    self.last_pointer = .{ x, y };
}

fn beginDrag(self: *Input, frame: *const Frame, p: ev.Pointer) Error!bool {
    if (self.pressed != .left or !try self.dragging.begins(self.gpa, frame, p.x, p.y)) return false;
    // The press is the drag's now, and the pointer is no longer over anything.
    _ = self.endPan(frame);
    self.active.clearRetainingCapacity();
    _ = try self.rehover(frame);
    return true;
}

fn dragTo(self: *Input, frame: *Frame, p: ev.Pointer, now_ms: i64) Error!void {
    self.dragging.at = .{ p.x, p.y };
    self.dragging.mods = p.mods;
    _ = try self.dragging.over(self.gpa, frame);
    self.states_version +%= 1;
    // Its clock runs on while it scrolls: moves do not make it faster.
    if (self.dragging.scrolled_ms == 0) _ = self.dragging.scroll(frame, now_ms);
}

/// Ends the drag under way; whether there was one.
fn endDrag(self: *Input, frame: *const Frame, drop: bool) Error!bool {
    if (!self.dragging.active) return false;
    _ = self.dragging.finish(frame, drop);
    self.pressed = null;
    self.states_version +%= 1;
    _ = try self.rehover(frame);
    return true;
}

/// Files or text dropped from another app; an input takes text no handler does.
fn dropExternal(self: *Input, frame: *Frame, d: ev.Dropped, now_ms: i64) Error!void {
    self.dragging.enter();
    const files: element.dragging.Files = .{ .paths = d.paths };
    const dropped_text: element.dragging.DroppedText = .{ .text = d.text };
    self.dragging.item = if (d.paths.len > 0) .at(&files) else .at(&dropped_text);
    errdefer _ = self.dragging.finish(frame, false);
    try self.dragTo(frame, .{ .window = d.window, .x = d.x, .y = d.y, .mods = d.mods }, now_ms);
    const took = self.dragging.finish(frame, true);
    self.pressed = null;
    self.states_version +%= 1;
    if (took or d.paths.len > 0 or d.text.len == 0) return;
    const hit = frame.hitTest(d.x, d.y) orelse return;
    const el = inputOf(frame, hit) orelse return;
    self.focusAt(frame, hit);
    self.pressInput(frame.hits.items[hit], .{ .window = d.window, .x = d.x, .y = d.y, .button = .left, .clicks = 1, .mods = .{} }, null);
    self.selecting = null;
    const f = el.data.input.field;
    const v = f.version;
    try editing.insertText(f, self.gpa, d.text, .insert, .of(el.data.input));
    self.edited(el, .{ .handled = true, .changed = f.version != v });
}

/// After a new frame is painted: what is under a still pointer may have changed.
pub fn afterPaint(self: *Input, frame: *const Frame) Error!Effects {
    const hover = try self.rehover(frame);
    const told = self.tellFocus(frame);
    var dragged = false;
    if (self.dragging.moved(frame)) {
        dragged = try self.dragging.over(self.gpa, frame);
        if (dragged) self.states_version +%= 1;
    }
    return .{ .redraw = hover or told or dragged, .cursor = self.cursor(frame) };
}

/// When a partial key sequence times out, runs what its keys do alone; and blinks the caret.
pub fn tick(self: *Input, frame: *Frame, now_ms: i64) Effects {
    self.now_ms = now_ms;
    if (self.tellFocus(frame)) return .{ .redraw = true, .cursor = self.cursor(frame) };
    const blinked = self.caret_gid != 0 and self.caretOn(now_ms) != self.caret_drawn;
    if (self.gestures.held(now_ms)) |h| {
        self.dragging.press = null;
        var e: element.MouseEvent = .{ .x = h.at[0], .y = h.at[1], .held = .left };
        if (hitOf(frame, h.gid)) |i| if (!frame.hits.items[i].el.disabled) {
            aim(frame, i, &e);
            if (frame.hits.items[i].el.eventsOf().on_long_press) |f| f.call(&e);
        };
        return .{ .redraw = true, .cursor = self.cursor(frame) };
    }
    if (self.touch.due(now_ms)) return Touch.tick(self, frame, now_ms) catch .{};
    if (self.held) |h| if (!h.started and now_ms >= h.since_ms + autoscroll_delay_ms) {
        _ = self.glideHeld(frame, now_ms);
        return .{ .redraw = true, .cursor = self.cursor(frame) };
    };
    if (self.dragging.deadline()) |at| if (now_ms >= at and self.dragging.scroll(frame, now_ms))
        return .{ .redraw = true, .cursor = self.cursor(frame) };
    if (self.text_scrolled_ms != 0) if (self.pointer) |p| {
        const scrolled = self.scrollText(frame, p, now_ms) catch false;
        if (scrolled) return .{ .redraw = true, .cursor = self.cursor(frame) };
    };
    if (self.pending_len == 0 or now_ms < self.pending_deadline) return .{ .redraw = blinked, .cursor = self.cursor(frame) };
    const a = self.pending_action;
    self.clearPending();
    if (a) |action| _ = self.dispatch(frame, action);
    return .{ .redraw = true, .cursor = self.cursor(frame) };
}

/// When `tick` next has something to do.
pub fn deadline(self: *const Input) ?i64 {
    var at: ?i64 = if (self.held) |h| (if (h.started) null else h.since_ms + autoscroll_delay_ms) else null;
    if (self.pending_len > 0) at = earliest(at, self.pending_deadline);
    if (self.text_scrolled_ms != 0) at = earliest(at, self.text_scrolled_ms + text_scroll_step_ms);
    if (self.dragging.deadline()) |t| at = earliest(at, t);
    if (self.gestures.deadline()) |t| at = earliest(at, t);
    if (self.touch.deadline()) |t| at = earliest(at, t);
    if (self.caret_gid != 0 and !self.away) {
        const t = self.now_ms - self.caret_since;
        if (t < blink_for_ms) at = earliest(at, self.caret_since + (@divFloor(t, blink_ms) + 1) * blink_ms);
    }
    return at;
}

fn earliest(a: ?i64, b: i64) i64 {
    return if (a) |x| @min(x, b) else b;
}

/// The focused input and whether its caret shows at `now_ms`, for the frame drawn then.
pub fn caretAt(self: *Input, now_ms: i64) Frame.Caret {
    if (self.caret_gid == 0) return .{};
    self.caret_drawn = self.caretOn(now_ms);
    return .{ .gid = self.caret_gid, .on = self.caret_drawn };
}

fn caretOn(self: *const Input, now_ms: i64) bool {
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

/// Whether an input was pressed since this was last asked: the user wants a keyboard, also one
/// they put away.
pub fn takeInputPressed(self: *Input) bool {
    defer self.input_pressed = false;
    return self.input_pressed;
}

/// The input that has focus, if one does.
pub fn typedIn(self: *const Input, frame: *const Frame) ?*const Element {
    const el = frame.hits.items[hitOf(frame, self.caret_gid) orelse return null].el;
    return if (el.kind == .input) el else null;
}

/// The keys of a sequence in progress, for a hint of what can follow.
pub fn pendingKeys(self: *const Input) []const Keystroke {
    return self.pending[0..self.pending_len];
}

pub fn focus(self: *Input, name: Element.Key) void {
    if (self.focused != name) self.states_version +%= 1;
    self.focused = name;
    self.reveal = true;
    self.keyboard_away = .none;
}

/// Gives focus back to `name`, whose on-screen keyboard stays away until a finger is on it.
pub fn refocus(self: *Input, name: Element.Key) void {
    if (self.focused == name) return;
    self.focus(name);
    self.keyboard_away = name;
}

pub fn blur(self: *Input) void {
    if (self.focused != .none or self.focus_visible) self.states_version +%= 1;
    self.focused = .none;
    self.focus_visible = false;
}

pub const act = @import("acting.zig").act;

/// Gives the box at hit `i` focus, shown as focus from the keyboard is, and brings it in view;
/// false when it takes none.
pub fn focusOn(self: *Input, frame: *Frame, i: u32) bool {
    const key = frame.hits.items[i].el.focusKey();
    if (key == .none) return false;
    if (self.focused != key or !self.focus_visible) self.states_version +%= 1;
    self.focused = key;
    self.focus_visible = true;
    self.keyboard_away = .none;
    _ = frame.scrollIntoView(i, .center_if_needed, null, 0);
    return true;
}

/// Runs the action's handler nearest the focused element (or the root), bubbling up. A
/// focused input takes the editing actions first.
pub fn dispatch(self: *Input, frame: *const Frame, action: element.Action) bool {
    return self.dispatchFrom(frame, self.focusTarget(frame) orelse return false, action);
}

/// Runs the action's handler nearest the box at hit `at`, bubbling up, as if focus were there.
pub fn dispatchFrom(self: *Input, frame: *const Frame, at: u32, action: element.Action) bool {
    var i = at;
    if (inputOf(frame, i)) |el| {
        // An edit that cannot allocate is dropped, as a frame that cannot is.
        const out = (lineAction(el, self.gpa, action) catch return true) orelse
            editing.apply(el.data.input.field, self.gpa, action, self.clipboard, .of(el.data.input)) catch return true;
        if (out.handled) {
            self.edited(el, out);
            return true;
        }
    }
    while (i != Frame.no_parent) : (i = frame.hits.items[i].parent) {
        const el = frame.hits.items[i].el;
        if (el.disabled) continue;
        for (el.eventsOf().actions) |h| if (h.id == action.id) {
            h.call(action);
            return true;
        };
    }
    return self.textAction(frame, action);
}

/// Tells `e` where it is on the box at hit `i`.
pub fn aim(frame: *const Frame, i: u32, e: *element.MouseEvent) void {
    const h = frame.hits.items[i];
    const p = h.local(e.x, e.y);
    e.local = .{ p[0] - h.bounds.x, p[1] - h.bounds.y };
    e.size = .{ h.bounds.w, h.bounds.h };
    e.region = frame.regionAt(i, e.x, e.y);
}

/// Tells the box panned, by gid, wherever the pointer is; whether it is still there.
fn tellPan(frame: *const Frame, gid: u64, pan: element.PanEvent, mods: ev.Mods) bool {
    const h = frame.hits.items[hitOf(frame, gid) orelse return false];
    const f = h.el.eventsOf().on_pan orelse return false;
    var e = pan;
    const p = h.local(e.x, e.y);
    e.local = .{ p[0] - h.bounds.x, p[1] - h.bounds.y };
    e.size = .{ h.bounds.w, h.bounds.h };
    e.mods = mods;
    f.call(&e);
    return true;
}

/// Ends a pan the button did not; whether its box heard.
fn endPan(self: *Input, frame: *const Frame) bool {
    const gid = self.gestures.panning();
    return tellPan(frame, gid, self.gestures.cancel(self.now_ms) orelse return false, .{});
}

fn mouseEvent(b: ev.Button) element.MouseEvent {
    return .{ .x = b.x, .y = b.y, .button = b.button, .clicks = b.clicks, .mods = b.mods };
}

/// Calls `field` on the box at `start` and its ancestors until one stops the event.
/// Runs the capture handlers named `field` from the root down to `target`; whether any ran.
/// A handler that stops the event stops the rest.
fn capture(frame: *const Frame, target: u32, comptime field: []const u8, e: anytype) bool {
    var path: [256]u32 = undefined;
    var n: usize = 0;
    var i = target;
    const pointer = @TypeOf(e) == *element.MouseEvent;
    while (i != Frame.no_parent and n < path.len) : (i = if (pointer) frame.pointerParent(i) else frame.hits.items[i].parent) {
        path[n] = i;
        n += 1;
    }
    var ran = false;
    while (n > 0) {
        n -= 1;
        const h = frame.hits.items[path[n]];
        if (h.el.disabled) continue;
        const handler = @field(h.el.eventsOf(), field) orelse continue;
        if (@TypeOf(e) == *element.MouseEvent) {
            aim(frame, path[n], e);
        }
        handler.call(e);
        ran = true;
        if (!e.propagate) break;
    }
    return ran;
}

fn bubbleFocused(frame: *const Frame, start: u32, comptime field: []const u8, e: anytype) bool {
    var ran = false;
    var i = start;
    while (i != Frame.no_parent) : (i = frame.hits.items[i].parent) {
        const el = frame.hits.items[i].el;
        if (el.disabled) continue;
        if (@field(el.eventsOf(), field)) |handler| {
            handler.call(e);
            ran = true;
            if (!e.propagate) break;
        }
    }
    return ran;
}

pub fn bubble(frame: *const Frame, start: u32, comptime field: []const u8, e: anytype) bool {
    var ran = false;
    var i = start;
    while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        const h = frame.hits.items[i];
        if (h.el.disabled) continue;
        if (@field(h.el.eventsOf(), field)) |handler| {
            if (@TypeOf(e) == *element.MouseEvent) aim(frame, i, e) else if (@hasField(@TypeOf(e.*), "local")) {
                const p = h.local(e.x, e.y);
                e.local = .{ p[0] - h.bounds.x, p[1] - h.bounds.y };
                if (@hasField(@TypeOf(e.*), "size")) e.size = .{ h.bounds.w, h.bounds.h };
            }
            handler.call(e);
            ran = true;
            if (!e.propagate) break;
        }
    }
    return ran;
}

/// Recomputes the hovered path; whether it changed. Boxes that left it hear `on_mouse_leave`,
/// innermost first; then boxes that joined it hear `on_mouse_enter`, outermost first.
fn rehover(self: *Input, frame: *const Frame) Error!bool {
    self.scratch.clearRetainingCapacity();
    if (!self.dragging.active) if (self.pointer) |p| if (frame.hitTest(p[0], p[1])) |hit| {
        var i = hit;
        while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
            try self.scratch.append(self.gpa, frame.hits.items[i].el.gid);
        }
    };
    const changed = !std.mem.eql(u64, self.scratch.items, self.hovered.items);
    if (!changed) return false;
    self.states_version +%= 1;
    std.mem.swap(std.ArrayList(u64), &self.scratch, &self.hovered);
    const old = self.scratch.items;
    const new = self.hovered.items;
    for (old) |gid| if (!has(new, gid)) self.tellHover(frame, gid, "on_mouse_leave");
    var i = new.len;
    while (i > 0) {
        i -= 1;
        if (!has(old, new[i])) self.tellHover(frame, new[i], "on_mouse_enter");
    }
    return true;
}

fn tellHover(self: *const Input, frame: *const Frame, gid: u64, comptime field: []const u8) void {
    const i = hitOf(frame, gid) orelse return;
    const h = frame.hits.items[i];
    if (h.el.disabled) return;
    const handler = @field(h.el.eventsOf(), field) orelse return;
    const at = self.pointer orelse self.last_pointer;
    var e: element.MouseEvent = .{ .x = at[0], .y = at[1] };
    aim(frame, i, &e);
    handler.call(&e);
}

pub fn hitOf(frame: *const Frame, gid: u64) ?u32 {
    for (frame.hits.items, 0..) |h, i| if (h.el.gid == gid) return @intCast(i);
    return null;
}

/// Tells the box that lost focus, then the one that has it once it is painted; whether a
/// handler ran.
fn tellFocus(self: *Input, frame: *const Frame) bool {
    var ran = false;
    const caret_gid = if (self.focused == .none) 0 else if (focusedHit(frame, self.focused)) |el|
        (if (el.kind == .input and !el.disabled) el.gid else 0)
    else if (hitOf(frame, self.caret_gid) != null)
        // Focus is on its way to a box not painted yet.
        self.caret_gid
    else
        0;
    if (caret_gid != self.caret_gid) {
        // What an IME was composing in the input left goes with it.
        if (self.caret_gid != 0) if (hitOf(frame, self.caret_gid)) |i| if (frame.hits.items[i].el.kind == .input) {
            frame.hits.items[i].el.data.input.field.composing.clearRetainingCapacity();
        };
        self.caret_gid = caret_gid;
        self.caret_since = self.now_ms;
        ran = true;
    }
    if (self.focus_told != .none and self.focus_told != self.focused) {
        if (focusedIndex(frame, self.focus_told)) |i| {
            var e: element.FocusEvent = .{};
            if (frame.hits.items[i].el.eventsOf().on_blur) |h| {
                h.call(&e);
                ran = true;
            }
            ran = bubbleFocus(frame, i, "on_focus_out", &e) or ran;
        }
        self.focus_told = .none;
    }
    if (self.focused != .none and self.focus_told != self.focused) {
        const i = focusedIndex(frame, self.focused) orelse return ran;
        self.focus_told = self.focused;
        var e: element.FocusEvent = .{ .visible = self.focus_visible };
        if (frame.hits.items[i].el.eventsOf().on_focus) |h| {
            h.call(&e);
            ran = true;
        }
        ran = bubbleFocus(frame, i, "on_focus_in", &e) or ran;
    }
    return ran;
}

/// The input at hit `i`, if it is one that takes edits.
pub fn inputOf(frame: *const Frame, i: u32) ?*const Element {
    const el = frame.hits.items[i].el;
    return if (el.kind == .input and !el.disabled and !el.leaving) el else null;
}

/// The actions that go by laid-out lines: Up and Down, Left and Right in text that runs from
/// right to left, and in a text area Home, End and
/// deleting to them. Null for the rest.
fn lineAction(el: *const Element, gpa: std.mem.Allocator, action: element.Action) error{OutOfMemory}!?editing.Outcome {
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
fn pressInput(self: *Input, hit: Frame.Hit, b: ev.Button, line: ?usize) void {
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
fn setPrimary(self: *Input, frame: *const Frame) void {
    if (!self.selected) return;
    self.selected = false;
    const i = hitOf(frame, self.caret_gid) orelse return;
    const f = (inputOf(frame, i) orelse return).data.input.field;
    if (!f.secret) self.putPrimary(f.selected());
}

fn putPrimary(self: *Input, s: []const u8) void {
    const cb = self.clipboard orelse return;
    if (s.len > 0) if (cb.set_primary) |set| set(cb.ctx, self.gpa, s) catch {};
}

/// A middle click in an input puts the caret there and pastes what was last selected.
fn pastePrimary(self: *Input, frame: *const Frame, hit: u32, b: ev.Button) Error!void {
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
    self.edited(el, .{ .handled = true, .changed = f.version != v });
}

/// Selects from what `s` started on to `to`, whichever way.
fn selectTo(f: *text.Field, s: Selecting, to: [2]u32) void {
    if (to[0] < s.from[0]) f.select(s.from[1], to[0]) else f.select(s.from[0], @max(s.from[1], to[1]));
}

fn dragSelect(self: *Input, frame: *const Frame, s: Selecting, x: f32, y: f32) void {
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
fn codepointsToBytes(s: []const u8, n: i32) u32 {
    if (n < 0) return @intCast(s.len);
    var i: usize = 0;
    var k: i32 = 0;
    while (k < n and i < s.len) : (k += 1) i += core.utf8.at(s, i).len;
    return @intCast(i);
}

fn focusedIndex(frame: *const Frame, key: Element.Key) ?u32 {
    for (frame.hits.items, 0..) |h, i| if (h.el.focusKey() == key) return @intCast(i);
    return null;
}

/// Whether focus is on another box in the parent of the one with focus key `key`: a button
/// beside an input in the box drawn around both.
pub fn focusBeside(self: *const Input, frame: *const Frame, key: Element.Key) bool {
    if (self.focused == .none or self.focused == key) return false;
    const box = frame.hits.items[focusedIndex(frame, key) orelse return false].parent;
    const at = focusedIndex(frame, self.focused) orelse return false;
    return box != Frame.no_parent and at != box and within(frame, at, box);
}

/// Whether focus is in the box `el`, or on its way to a box not painted yet: a popup of its own.
pub fn focusIn(self: *const Input, frame: *const Frame, el: *const Element) bool {
    if (self.focused == .none) return false;
    const at = focusedIndex(frame, self.focused) orelse return true;
    for (frame.hits.items, 0..) |h, i| if (h.el == el) return within(frame, at, @intCast(i));
    return false;
}

/// Calls `field` on hit `start` and the boxes around it, as focus events bubble.
fn bubbleFocus(frame: *const Frame, start: u32, comptime field: []const u8, e: *element.FocusEvent) bool {
    var ran = false;
    var i = start;
    while (i != Frame.no_parent) : (i = frame.hits.items[i].parent) {
        const el = frame.hits.items[i].el;
        if (el.disabled) continue;
        if (@field(el.eventsOf(), field)) |h| {
            h.call(e);
            ran = true;
        }
    }
    return ran;
}

fn focusedHit(frame: *const Frame, key: Element.Key) ?*const Element {
    for (frame.hits.items) |h| if (h.el.focusKey() == key) return h.el;
    return null;
}

/// The box whose global id is first in `path`.
fn find(_: *const Input, frame: *const Frame, path: []const u64) ?u32 {
    if (path.len == 0) return null;
    return hitOf(frame, path[0]);
}

pub fn cursor(self: *const Input, frame: *const Frame) ev.Cursor {
    if (self.dragging.active) return if (self.dragging.refused) .not_allowed else .grabbing;
    const at = if (self.pressed != null) self.find(frame, self.active.items) else if (self.pointer) |p| frame.hitTest(p[0], p[1]) else null;
    const i = at orelse return .default;
    const el = frame.hits.items[i].el;
    if (self.pressed == null) if (self.pointer) |p| {
        const q = frame.hits.items[i].local(p[0], p[1]);
        if (element.rich_text.linkAt(el, self.gpa, q[0], q[1]) != null) return .pointer;
    };
    if (el.kind == .input and self.pressed == null) if (self.pointer) |p| {
        if (frame.regionAt(i, p[0], p[1]) != null or overBar(frame, el, p)) return .default;
    };
    // Over text that can be selected, as a browser's `cursor: auto` is.
    if (el.computed.cursor == .default and el.computed.user_select and (el.kind == .text or el.kind == .rich)) return .text;
    if (self.text_selection.dragging) return .text;
    return el.computed.cursor;
}

/// A left press on `hit` outside inputs: on selectable text it starts a selection, or with
/// Shift extends the one there; elsewhere the selection stays.
fn pressText(self: *Input, frame: *const Frame, hit: u32, b: ev.Button) Error!void {
    const area = frame.hits.items[text_select.areaAt(frame, hit) orelse return].el;
    const s = &self.text_selection;
    try self.text_items.collect(self.gpa, frame, area);
    const extend = b.mods.shift and s.area == area.gid and self.text_items.load(s);
    self.text_items.sel.press(.{ b.x, b.y }, b.clicks, extend);
    s.area = area.gid;
    self.text_items.store(s);
    self.text_pressed = true;
}

/// Moves the selection's focus with a drag; whether it changed.
fn dragText(self: *Input, frame: *const Frame, x: f32, y: f32) Error!bool {
    const s = &self.text_selection;
    const area = hitOf(frame, s.area) orelse return false;
    try self.text_items.collect(self.gpa, frame, frame.hits.items[area].el);
    if (!self.text_items.load(s)) return false;
    const before = s.focus;
    self.text_items.sel.drag(.{ x, y });
    self.text_items.store(s);
    return s.focus.gid != before.gid or s.focus.index != before.index;
}

/// How often a selection dragged past its scroll box scrolls it, and how fast: per second, this
/// many times how far past it the pointer is.
const text_scroll_step_ms = 16;
const text_scroll_rate = 10;

/// Scrolls the box around the selection's start toward a pointer dragged past its edges, and
/// extends the selection there; whether it scrolled.
fn scrollText(self: *Input, frame: *Frame, p: [2]f32, now_ms: i64) Error!bool {
    const s = &self.text_selection;
    const selecting = if (self.pressed == .left) self.selecting else null;
    var start = if (selecting) |q| hitOf(frame, q.gid) else if (s.dragging) hitOf(frame, s.anchor.gid) else null;
    // An input that does not scroll keeps its caret in view by itself.
    if (selecting != null) if (start) |at| if (!Frame.isScroller(frame.hits.items[at].el.computed)) {
        start = null;
    };
    var i = start orelse {
        self.text_scrolled_ms = 0;
        return false;
    };
    const el, const box = while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        const h = frame.hits.items[i];
        const c = h.el.computed;
        if (Frame.isScroller(c) and (userScrolls(c.overflow_x) or userScrolls(c.overflow_y))) {
            const t = h.inverse.invert() orelse break .{ h.el, h.bounds };
            break .{ h.el, t.mapBounds(h.bounds) };
        }
    } else .{ null, frame.viewportBounds() };
    const past: [2]f32 = .{ beyond(p[0], box.x, box.w), beyond(p[1], box.y, box.h) };
    if (past[0] == 0 and past[1] == 0) {
        self.text_scrolled_ms = 0;
        return false;
    }
    const dt: f32 = if (self.text_scrolled_ms == 0) text_scroll_step_ms else @floatFromInt(std.math.clamp(now_ms - self.text_scrolled_ms, 0, 100));
    self.text_scrolled_ms = @max(now_ms, 1);
    const d: [2]f32 = .{ past[0] * text_scroll_rate * dt / 1000, past[1] * text_scroll_rate * dt / 1000 };
    const target = if (el) |e| frame.scrollOf(e) else &frame.viewport;
    const c = if (el) |e| e.computed else null;
    const moved = target.by(if (c == null or userScrolls(c.?.overflow_x)) d[0] else 0, if (c == null or userScrolls(c.?.overflow_y)) d[1] else 0);
    if (moved) if (selecting) |q| self.dragSelect(frame, q, p[0], p[1]) else {
        _ = try self.dragText(frame, p[0], p[1]);
    };
    return moved;
}

/// How far `v` is outside `[at, at + len]`: negative before it, positive after.
fn beyond(v: f32, at: f32, len: f32) f32 {
    if (v < at) return v - at;
    if (v > at + len) return v - (at + len);
    return 0;
}

/// Ends the selection, telling the box told of it.
fn clearText(self: *Input, frame: *const Frame) Error!void {
    if (self.text_selection.area == 0) return;
    self.text_selection.clear();
    try self.tellSelect(frame);
}

/// The selected text, owned by the caller; empty when nothing is selected.
pub fn selectedText(self: *Input, frame: *const Frame, gpa: std.mem.Allocator) Error![]u8 {
    if (!try self.loadText(frame)) return gpa.alloc(u8, 0);
    return self.text_items.sel.text(gpa);
}

/// Clears the text selection from code, as after acting on it.
pub fn clearSelection(self: *Input) void {
    self.text_selection.clear();
    self.text_told = 0;
    self.states_version +%= 1;
}

/// Gathers the selection's text from the frame; false when nothing is selected there.
fn loadText(self: *Input, frame: *const Frame) Error!bool {
    const s = &self.text_selection;
    if (!s.active()) return false;
    const area = hitOf(frame, s.area) orelse return false;
    try self.text_items.collect(self.gpa, frame, frame.hits.items[area].el);
    return self.text_items.load(s);
}

/// Tells `on_select` of the selection: from the text box it starts in, or, cleared, from the
/// one told last.
fn tellSelect(self: *Input, frame: *const Frame) Error!void {
    if (try self.loadText(frame)) {
        const txt = try self.text_items.sel.text(self.gpa);
        defer self.gpa.free(txt);
        self.putPrimary(txt);
        var e: element.SelectEvent = .{ .text = txt, .bounds = try self.text_items.sel.bounds(self.gpa) };
        // The text may have shrunk under it, to an empty selection.
        const r = self.text_items.sel.range() orelse return;
        const from = self.text_items.gids.items[r[0].item];
        self.text_told = from;
        if (hitOf(frame, from)) |i| _ = bubble(frame, i, "on_select", &e);
    } else if (self.text_told != 0) {
        const told = self.text_told;
        self.text_told = 0;
        var e: element.SelectEvent = .{ .text = "", .bounds = null };
        if (hitOf(frame, told)) |i| _ = bubble(frame, i, "on_select", &e);
    }
}

/// The selection's keys, outside inputs: copy, and select all of its area.
fn textKey(self: *Input, frame: *const Frame, k: ev.Key) bool {
    const s = &self.text_selection;
    if (s.area == 0) return false;
    const b = self.keymap.match(&.{Keystroke.of(k)}, &.{text_select.context}).exact orelse return false;
    return self.textAction(frame, b.action);
}

fn textAction(self: *Input, frame: *const Frame, action: element.Action) bool {
    const s = &self.text_selection;
    if (s.area == 0) return false;
    if (action.as(editing.Copy) != null) {
        const txt = self.selectedText(frame, self.gpa) catch return true;
        defer self.gpa.free(txt);
        if (txt.len > 0) if (self.clipboard) |cb| cb.set(cb.ctx, self.gpa, txt) catch {};
        return txt.len > 0;
    }
    if (action.as(editing.SelectAll) != null) {
        const area = hitOf(frame, s.area) orelse return false;
        self.text_items.collect(self.gpa, frame, frame.hits.items[area].el) catch return false;
        self.text_items.sel.selectAll();
        self.text_items.store(s);
        s.dragging = false;
        self.tellSelect(frame) catch {};
        return true;
    }
    return false;
}

/// The keys that move the end of the selection, once nothing else took them.
fn extendText(self: *Input, frame: *Frame, k: ev.Key, now_ms: i64) Error!bool {
    const s = &self.text_selection;
    const area = hitOf(frame, if (s.area == 0) return false else s.area) orelse return false;
    const b = self.keymap.match(&.{Keystroke.of(k)}, &.{text_select.context}).exact orelse return false;
    const across = b.action.as(editing.Move);
    const line = b.action.as(editing.MoveVertically);
    if (across == null and (line == null or line.?.page)) return false;
    try self.text_items.collect(self.gpa, frame, frame.hits.items[area].el);
    const items = &self.text_items;
    if (!(if (across) |m| items.extend(s, m.by, m.forward) else items.extendLine(s, line.?.down))) return false;
    if (items.sel.focusCaret()) |at| if (hitOf(frame, s.focus.gid)) |i| {
        _ = frame.scrollToShow(i, at, .nearest, null, now_ms);
    };
    try self.tellSelect(frame);
    return true;
}

/// A press focuses the nearest focusable box around it, or takes focus away.
fn focusAt(self: *Input, frame: *const Frame, hit: ?u32) void {
    var i = hit orelse Frame.no_parent;
    while (i != Frame.no_parent) : (i = frame.hits.items[i].parent) {
        const el = frame.hits.items[i].el;
        const fk = el.focusKey();
        if (fk != .none and !el.disabled) {
            // Inputs show focus however it came, as `:focus-visible` matches them.
            const visible = el.kind == .input;
            if (self.focused != fk or self.focus_visible != visible) self.states_version +%= 1;
            self.focused = fk;
            self.focus_visible = visible;
            self.keyboard_away = .none;
            return;
        }
    }
    self.blur();
}

/// The focused box, or the root when nothing is focused.
fn focusTarget(self: *const Input, frame: *const Frame) ?u32 {
    return hitOfKey(frame, self.focused);
}

/// The hit of the box with focus key `key`, or the root's when none has it; null in an
/// empty frame.
pub fn hitOfKey(frame: *const Frame, key: Element.Key) ?u32 {
    if (frame.hits.items.len == 0) return null;
    if (key != .none) {
        for (frame.hits.items, 0..) |h, i| if (h.el.focusKey() == key) return @intCast(i);
    }
    return 0;
}

/// The window button the clicked box is or is in.
fn windowButton(frame: *const Frame, start: u32) ?WindowAction {
    var i = start;
    while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        const el = frame.hits.items[i].el;
        if (el.disabled) continue;
        switch (el.window_region) {
            .minimize => return .minimize,
            .maximize => return .toggle_maximize,
            .close => return .close,
            .drag => return null,
            .none => {},
        }
    }
    return null;
}

/// Scrolls the innermost container from `start` up that the user can scroll and that moves
/// by `d`, as a wheel or key scroll goes to the nearest box that can take it.
fn scrollFrom(self: *const Input, frame: *Frame, start: u32, d: [2]f32, kind: element.Scroll.Kind, now_ms: i64) bool {
    var i = start;
    while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        const el = frame.hits.items[i].el;
        if (Frame.isScroller(el.computed)) {
            const dx = if (userScrolls(el.computed.overflow_x)) d[0] else 0;
            const dy = if (userScrolls(el.computed.overflow_y)) d[1] else 0;
            if (self.scrollBy(frame.scrollOf(el), .{ dx, dy }, kind, now_ms)) return true;
        }
        // Nothing behind a modal box scrolls.
        if (el.a11y != null and el.a11y.?.modal) return false;
    }
    if (modalOf(frame) != null) return false;
    // Then the page.
    return self.scrollBy(&frame.viewport, d, kind, now_ms);
}

fn scrollBy(self: *const Input, s: *element.Scroll, d: [2]f32, kind: element.Scroll.Kind, now_ms: i64) bool {
    return if (self.smooth_scroll) s.animateBy(d, kind, now_ms) else s.by(d[0], d[1]);
}

pub fn userScrolls(o: style.Overflow) bool {
    return o == .auto or o == .scroll;
}

/// The innermost box from hit `hit` out, or the page, that the user can scroll by `d` or some of
/// it, by gid.
pub fn scrollerAt(frame: *Frame, hit: ?u32, d: [2]f32) ?u64 {
    var i = hit orelse Frame.no_parent;
    while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        const el = frame.hits.items[i].el;
        if (Frame.isScroller(el.computed)) {
            const s = frame.scrollOf(el);
            if (userScrolls(el.computed.overflow_x) and gives(s, 0, d[0])) return el.gid;
            if (userScrolls(el.computed.overflow_y) and gives(s, 1, d[1])) return el.gid;
        }
        if (el.a11y != null and el.a11y.?.modal) return null;
    }
    if (hit != null and modalOf(frame) != null) return null;
    return if (gives(&frame.viewport, 0, d[0]) or gives(&frame.viewport, 1, d[1])) viewport_gid else null;
}

fn gives(s: *const element.Scroll, axis: u1, d: f32) bool {
    return (d < 0 and s.offset[axis] > 0) or (d > 0 and s.offset[axis] < s.max[axis]);
}

/// The scroll state of a box, or the page, by gid.
pub fn scrollAt(frame: *Frame, gid: u64) ?*element.Scroll {
    return (barsOf(frame, gid) orelse return null).s;
}

/// Whether a press at a point is on a scrollbar that shows.
pub fn onBar(frame: *Frame, hit: ?u32, x: f32, y: f32, now_ms: i64) bool {
    if (frame.onViewportBar(x, y)) return true;
    var i = hit orelse return false;
    while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        if (!Frame.isScroller(frame.hits.items[i].el.computed)) continue;
        const bars = barsOf(frame, frame.hits.items[i].el.gid).?;
        if (bars.s.shown(bars.sb, now_ms) <= 0) continue;
        const px, const py = bars.inverse.apply(x, y);
        for ([_]u1{ 0, 1 }) |axis| if (bars.bar(axis)) |b| {
            if (inside(b.track, px, py)) return true;
        };
    }
    return false;
}

/// A press on a scrollbar: on the thumb it starts a drag, on an arrow it steps a line, and
/// elsewhere on the track it pages toward the pointer; held, those go on. Whether the press
/// was on one.
fn pressBar(self: *Input, frame: *Frame, x: f32, y: f32, now_ms: i64) bool {
    // The viewport's bars cover the page.
    if (frame.onViewportBar(x, y)) {
        _ = self.pressScrollbar(barsOf(frame, viewport_gid).?, viewport_gid, x, y, frame.scale, now_ms);
        return true;
    }
    var i = frame.hitTest(x, y) orelse return false;
    // An overlay covers the bars of the boxes it is in.
    while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        const h = frame.hits.items[i];
        if (!Frame.isScroller(h.el.computed)) continue;
        if (self.pressScrollbar(barsOf(frame, h.el.gid).?, h.el.gid, x, y, frame.scale, now_ms)) return true;
    }
    return false;
}

/// Shows the bars that hide when idle of the boxes under the pointer; whether any was
/// fading or hidden.
pub fn wakeBars(frame: *Frame, x: f32, y: f32, now_ms: i64) bool {
    var woke = false;
    var i = frame.hitTest(x, y) orelse return false;
    while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        const el = frame.hits.items[i].el;
        if (!Frame.isScroller(el.computed) or !el.computed.scrollbar.auto_hide) continue;
        const s = frame.scrollOf(el);
        if (!s.bars[0] and !s.bars[1]) continue;
        if (s.wake(now_ms)) woke = true;
    }
    return woke;
}

/// The drag of the viewport's thumb, which no element has.
pub const viewport_gid = std.math.maxInt(u64);

/// A container's scroll and where its bars are.
const Bars = struct {
    s: *element.Scroll,
    b: scene.Bounds,
    e: scene.Edges,
    sb: style.Computed.Scrollbar,
    /// From the window's coordinates to the container's, which `b` is in.
    inverse: scene.Transform = .identity,

    fn bar(self: Bars, axis: u1) ?element.Scroll.Bar {
        return self.s.bar(axis, self.b, self.e, self.sb);
    }
};

/// Whether the window's point `p` is on a bar of `el`.
fn overBar(frame: *const Frame, el: *const Element, p: [2]f32) bool {
    if (!Frame.isScroller(el.computed)) return false;
    const bars = barsOf(@constCast(frame), el.gid) orelse return false;
    const q = bars.inverse.apply(p[0], p[1]);
    for ([_]u1{ 0, 1 }) |axis| if (bars.bar(axis)) |b| if (inside(b.track, q[0], q[1])) return true;
    return false;
}

fn barsOf(frame: *Frame, gid: u64) ?Bars {
    if (gid == viewport_gid) return .{ .s = &frame.viewport, .b = frame.viewportBounds(), .e = .{}, .sb = frame.viewport_scrollbar };
    for (frame.hits.items) |h| if (h.el.gid == gid)
        return .{ .s = frame.scrollOf(h.el), .b = h.bounds, .e = edges(h.el), .sb = h.el.computed.scrollbar, .inverse = h.inverse };
    return null;
}

fn pressScrollbar(self: *Input, bars: Bars, gid: u64, wx: f32, wy: f32, scale: f32, now_ms: i64) bool {
    const s = bars.s;
    const x, const y = bars.inverse.apply(wx, wy);
    // Hidden bars let presses through to the content under them.
    if (s.shown(bars.sb, now_ms) <= 0) return false;
    for ([_]u1{ 1, 0 }) |axis| {
        const bar = bars.bar(axis) orelse continue;
        if (!inside(bar.track, x, y)) continue;
        const at = if (axis == 1) y else x;
        const start = if (axis == 1) bar.thumb.y else bar.thumb.x;
        const len = if (axis == 1) bar.thumb.h else bar.thumb.w;
        const part: element.Scroll.Part = if (inside(bar.buttons[0], x, y))
            .back
        else if (inside(bar.buttons[1], x, y))
            .forward
        else if (at >= start and at < start + len)
            .thumb
        else if (at < start) .back_track else .forward_track;
        s.pressed = .{ .axis = axis, .part = part };
        if (part == .thumb) {
            self.drag = .{ .gid = gid, .axis = axis, .grab = at - start };
            return true;
        }
        var d: [2]f32 = .{ 0, 0 };
        d[axis] = stepOf(s, axis, part, scale);
        // Timed as a wheel scroll of that size, as Chromium times them.
        _ = self.scrollBy(s, d, .wheel, now_ms);
        self.held = .{ .gid = gid, .axis = axis, .part = part, .since_ms = now_ms };
        return true;
    }
    return false;
}

/// How far a press on an arrow or the track scrolls, with its sign. A page is whole device
/// pixels, as Chromium's compositor measures it.
fn stepOf(s: *const element.Scroll, axis: u1, part: element.Scroll.Part, scale: f32) f32 {
    const page = @max(1, @floor(@floor(s.client[axis] * scale) * element.Scroll.page_fraction) / scale);
    return switch (part) {
        .back => -element.Scroll.line_step,
        .forward => element.Scroll.line_step,
        .back_track => -page,
        .forward_track => page,
        .thumb => 0,
    };
}

/// After the delay, a held arrow or track glides toward its end while the pointer is on it,
/// a track's until the thumb reaches the pointer. Whether that changed.
fn glideHeld(self: *Input, frame: *Frame, now_ms: i64) bool {
    const h = if (self.held) |*h| h else return false;
    if (now_ms < h.since_ms + autoscroll_delay_ms) return false;
    h.started = true;
    const bars = barsOf(frame, h.gid) orelse return false;
    const s = bars.s;
    const w = self.pointer orelse return stopGlide(s);
    const p = bars.inverse.apply(w[0], w[1]);
    const bar = bars.bar(h.axis) orelse return stopGlide(s);
    const first = bar.buttons[0];
    const last = bar.buttons[1];
    // The track runs between the arrows.
    const track_start = if (h.axis == 1) first.y + first.h else first.x + first.w;
    const track_end = if (h.axis == 1) last.y else last.x;
    const region: scene.Bounds = switch (h.part) {
        .back => first,
        .forward => last,
        else => if (h.axis == 1)
            .{ .x = bar.track.x, .y = track_start, .w = bar.track.w, .h = track_end - track_start }
        else
            .{ .x = track_start, .y = bar.track.y, .w = track_end - track_start, .h = bar.track.h },
    };
    if (!inside(region, p[0], p[1])) return stopGlide(s);
    const max = s.max[h.axis];
    const thumb_len = if (h.axis == 1) bar.thumb.h else bar.thumb.w;
    const at = p[h.axis];
    const scale = if (bar.travel > 0) max / bar.travel else 0;
    const to: f32 = switch (h.part) {
        .back => 0,
        .forward => max,
        .back_track => (at - track_start) * scale,
        .forward_track => (at - thumb_len - track_start) * scale,
        .thumb => return stopGlide(s),
    };
    const step = stepOf(s, h.axis, h.part, frame.scale);
    if ((step < 0 and s.offset[h.axis] <= to) or (step > 0 and s.offset[h.axis] >= to)) return stopGlide(s);
    s.glideTo(h.axis, to, @abs(step) * autoscroll_rate, now_ms);
    return true;
}

fn stopGlide(s: *element.Scroll) bool {
    defer s.glide = null;
    return s.glide != null;
}

/// Lets go of a dragged thumb or a held arrow or track.
fn release(self: *Input, frame: *Frame) void {
    const gid = if (self.drag) |d| d.gid else if (self.held) |h| h.gid else return;
    if (barsOf(frame, gid)) |bars| {
        bars.s.pressed = null;
        bars.s.glide = null;
    }
    self.drag = null;
    self.held = null;
}

/// Moves a dragged thumb's container so the thumb follows the pointer.
fn dragThumb(frame: *Frame, d: Drag, w: [2]f32) bool {
    const bars = barsOf(frame, d.gid) orelse return false;
    const p = bars.inverse.apply(w[0], w[1]);
    const s = bars.s;
    const bar = bars.bar(d.axis) orelse return false;
    if (bar.travel <= 0) return false;
    // The thumb travels between the arrow buttons.
    const first = bar.buttons[0];
    const track_start = if (d.axis == 1) first.y + first.h else first.x + first.w;
    const along = std.math.clamp(p[d.axis] - d.grab - track_start, 0, bar.travel);
    var to = s.offset;
    to[d.axis] = along / bar.travel * s.max[d.axis];
    const before = s.offset;
    s.to(to[0], to[1]);
    return before[0] != s.offset[0] or before[1] != s.offset[1];
}

fn edges(el: *const Element) scene.Edges {
    const b = el.computed.border;
    return .{ .top = b.top, .right = b.right, .bottom = b.bottom, .left = b.left };
}

fn inside(b: scene.Bounds, x: f32, y: f32) bool {
    return x >= b.x and y >= b.y and x < b.x + b.w and y < b.y + b.h;
}

/// What an unhandled key does: scrolls the container around the focused box, or around the
/// pointer when nothing is focused, by a line, a page or to an end.
fn scrollKey(self: *const Input, frame: *Frame, k: ev.Key, now_ms: i64) bool {
    if (k.mods.ctrl or k.mods.alt or k.mods.super) return false;
    const start = if (self.focused != .none)
        self.focusTarget(frame)
    else if (self.pointer) |p| frame.hitTest(p[0], p[1]) else null;
    // Nothing focused or pointed at: the page. While a modal box shows, only what is in it.
    var from: u32 = start orelse @intCast(frame.hits.items.len);
    if (modalOf(frame)) |m| if (start == null or !within(frame, start.?, m)) {
        from = m;
    };
    const line: f32 = element.Scroll.line_step;
    const big = std.math.floatMax(f32) / 4;
    const d: [2]f32 = switch (k.code) {
        .up => .{ 0, -line },
        .down => .{ 0, line },
        .left => .{ -line, 0 },
        .right => .{ line, 0 },
        .page_up => .{ 0, -pageOf(frame, from) },
        .page_down => .{ 0, pageOf(frame, from) },
        .home => .{ 0, -big },
        .end => .{ 0, big },
        else => if (k.code == ev.KeyCode.char(' ')) .{ 0, if (k.mods.shift) -pageOf(frame, from) else pageOf(frame, from) } else return false,
    };
    if (from == frame.hits.items.len) return self.scrollBy(&frame.viewport, d, .keyboard, now_ms);
    return self.scrollFrom(frame, from, d, .keyboard, now_ms);
}

/// A page for the nearest scroll container from `start`, or the viewport's; `start` past
/// the hits starts at the viewport.
fn pageOf(frame: *Frame, start: u32) f32 {
    var i = start;
    while (i < frame.hits.items.len) : (i = frame.hits.items[i].parent) {
        const el = frame.hits.items[i].el;
        if (Frame.isScroller(el.computed) and frame.scrollOf(el).max[1] > 0) return @max(1, frame.scrollOf(el).client[1] * element.Scroll.page_fraction);
    }
    if (frame.viewport.max[1] > 0) return @max(1, frame.viewport.client[1] * element.Scroll.page_fraction);
    return 0;
}

/// Whether the key did something; `heard` when a handler only looked at it.
fn keyDown(self: *Input, frame: *Frame, k: ev.Key, now_ms: i64, heard: *bool) bool {
    const target = self.focusTarget(frame) orelse return self.textKey(frame, k) or dismissTop(frame, k);
    var ke: element.KeyEvent = .{ .code = k.code, .mods = k.mods, .repeat = k.repeat };
    heard.* = capture(frame, target, "on_key_down_capture", &ke);
    if (!ke.propagate) return true;
    var i = target;
    while (i != Frame.no_parent) : (i = frame.hits.items[i].parent) {
        const el = frame.hits.items[i].el;
        if (el.disabled) continue;
        if (el.eventsOf().on_key_down) |h| {
            h.call(&ke);
            heard.* = true;
            if (!ke.propagate) return true;
        }
    }

    if (self.controlKey(frame, target, k)) return true;
    // A key that types goes to the focused input as text, not to the app's bindings.
    if (inputOf(frame, target) != null and types(k)) {
        self.clearPending();
        return false;
    }
    // AltGr is no modifier of a binding's: what it types is not the key bound alone.
    if (k.typed and !k.mods.alt) return false;
    if (inputOf(frame, target) == null and self.pending_len == 0 and self.textKey(frame, k)) return true;
    var buf: ContextPath = undefined;
    if (self.keystroke(frame, contextPath(frame, target, &buf), Keystroke.of(k), now_ms)) return true;
    if (dismissTop(frame, k)) return true;
    if (!heard.* and inputOf(frame, target) == null and (self.extendText(frame, k, now_ms) catch false)) return true;
    return self.scrollKey(frame, k, now_ms);
}

pub const ContextPath = [32][]const u8;

/// What a focused box offers, kept apart from the frame it came from: its key contexts and
/// the action types handled from it up. A command palette keeps the one from before it took
/// focus, to show the shortcuts and the commands that work there.
pub const Scope = struct {
    names: [16][2]u16 = undefined,
    names_len: u8 = 0,
    bytes: [512]u8 = undefined,
    bytes_len: u16 = 0,
    actions: [128]element.ActionId = undefined,
    actions_len: u8 = 0,
    /// It is an input, which takes the editing actions.
    input: bool = false,
    /// Text is selected, which can be copied.
    selected: bool = false,

    pub fn of(frame: *const Frame, at: u32) Scope {
        var s: Scope = .{ .input = inputOf(frame, at) != null };
        var buf: ContextPath = undefined;
        for (contextPath(frame, at, &buf)) |name| {
            if (s.names_len == s.names.len or s.bytes_len + name.len > s.bytes.len) break;
            @memcpy(s.bytes[s.bytes_len..][0..name.len], name);
            s.names[s.names_len] = .{ s.bytes_len, @intCast(name.len) };
            s.names_len += 1;
            s.bytes_len += @intCast(name.len);
        }
        var i = at;
        while (i != Frame.no_parent) : (i = frame.hits.items[i].parent) {
            const el = frame.hits.items[i].el;
            if (el.disabled) continue;
            for (el.eventsOf().actions) |h| {
                if (s.handles(h.id) or s.actions_len == s.actions.len) continue;
                s.actions[s.actions_len] = h.id;
                s.actions_len += 1;
            }
        }
        return s;
    }

    /// Its key contexts from the root down, as the keymap matches them.
    pub fn path(self: *const Scope, buf: *[16][]const u8) []const []const u8 {
        for (self.names[0..self.names_len], 0..) |n, i| buf[i] = self.bytes[n[0]..][0..n[1]];
        return buf[0..self.names_len];
    }

    /// Whether an action of type `id` would reach a handler.
    pub fn handles(self: *const Scope, id: element.ActionId) bool {
        if (self.input and editing.isOne(id)) return true;
        if (self.selected and (id == element.ActionId.of(editing.Copy) or id == element.ActionId.of(editing.SelectAll))) return true;
        return std.mem.indexOfScalar(element.ActionId, self.actions[0..self.actions_len], id) != null;
    }
};

/// Notes the focused box and its ancestors in `frame`, for `focus_within`; whether they
/// changed. The window calls it before views render, while the last frame's boxes are still
/// theirs, and again once a frame is laid out, for a box that just came.
pub fn notePath(self: *Input, frame: *const Frame) error{OutOfMemory}!bool {
    self.scratch.clearRetainingCapacity();
    if (self.focused != .none) {
        for (frame.hits.items, 0..) |h, at| if (h.el.focusKey() == self.focused) {
            var i: u32 = @intCast(at);
            while (i != Frame.no_parent) : (i = frame.hits.items[i].parent) try self.scratch.append(self.gpa, frame.hits.items[i].el.gid);
            break;
        };
    }
    if (std.mem.eql(u64, self.scratch.items, self.focus_path.items)) return false;
    std.mem.swap(std.ArrayList(u64), &self.scratch, &self.focus_path);
    self.states_version +%= 1;
    return true;
}

/// Notes what the focused box offers, once a frame is laid out.
pub fn keepScope(self: *Input, frame: *const Frame) void {
    self.scope = if (self.focusTarget(frame)) |i| .of(frame, i) else .{};
    self.scope.selected = self.text_selection.area != 0;
}

/// The key contexts from the root down to the box at hit `at`, as the keymap matches them.
pub fn contextPath(frame: *const Frame, at: u32, buf: *ContextPath) []const []const u8 {
    var n: usize = 0;
    var i = at;
    // Inside a modal, the contexts end at it: what is bound behind it does not reach through.
    const trap = modalOf(frame);
    const in_modal = if (trap) |m| within(frame, at, m) else false;
    while (i != Frame.no_parent) : (i = if (in_modal and i == trap.?) Frame.no_parent else frame.hits.items[i].parent) {
        const el = frame.hits.items[i].el;
        if (el.kind == .input and el.data.input.multiline and n < buf.len) {
            buf[n] = editing.area_context;
            n += 1;
        }
        if (el.kind == .input and n < buf.len) {
            buf[n] = editing.context;
            n += 1;
        }
        if (el.eventsOf().key_context) |name| if (n < buf.len) {
            buf[n] = name;
            n += 1;
        };
    }
    std.mem.reverse([]const u8, buf[0..n]);
    return buf[0..n];
}

/// What a key does to the focused control by its role: Enter or Space clicks it, and arrows,
/// Home and End move to another item of its group (picking it in a tab list or radio group).
fn controlKey(self: *Input, frame: *Frame, target: u32, k: ev.Key) bool {
    if (@as(u8, @bitCast(k.mods)) != 0) return false;
    const el = frame.hits.items[target].el;
    // An input types its keys, whatever its role: an editable combo box's Space is a space.
    if (el.disabled or el.kind == .input) return false;
    const role = el.role();
    if (k.code == .enter or k.code == ev.KeyCode.char(' ')) {
        if (!role.activatedBy(if (k.code == .enter) .enter else .space)) return false;
        // Held down, it clicks once.
        if (!k.repeat) activate(frame, target);
        return true;
    }
    const g = role.itemsIn() orelse return false;
    const box = groupOf(frame, target, g) orelse return false;
    const axis = if (frame.hits.items[box].el.role() == .menu_bar) .horizontal else g.axis;
    const Step = enum { prev, next, first, last };
    const step: Step = switch (k.code) {
        .left => if (axis != .vertical) .prev else return false,
        .right => if (axis != .vertical) .next else return false,
        .up => if (axis != .horizontal) .prev else return false,
        .down => if (axis != .horizontal) .next else return false,
        .home => .first,
        .end => .last,
        else => return false,
    };
    const here = el.order;
    var first: ?u32 = null;
    var last: ?u32 = null;
    var before: ?u32 = null;
    var after: ?u32 = null;
    var items: GroupItems = .{ .frame = frame, .box = box, .group = g };
    while (items.next()) |j| {
        const o = orderOf(frame, j);
        if (first == null or o < orderOf(frame, first.?)) first = j;
        if (last == null or o > orderOf(frame, last.?)) last = j;
        if (o < here and (before == null or o > orderOf(frame, before.?))) before = j;
        if (o > here and (after == null or o < orderOf(frame, after.?))) after = j;
    }
    // Past an end it goes around.
    const to = switch (step) {
        .prev => before orelse last,
        .next => after orelse first,
        .first => first,
        .last => last,
    } orelse return false;
    const next = frame.hits.items[to].el;
    if (self.focused != next.focusKey() or !self.focus_visible) self.states_version +%= 1;
    self.focused = next.focusKey();
    self.focus_visible = true;
    _ = frame.scrollIntoView(to, .center_if_needed, null, 0);
    if (g.select) activate(frame, to);
    return true;
}

/// Clicks the box at hit `i`, as a key that activates it does.
pub fn activate(frame: *const Frame, i: u32) void {
    const b = frame.hits.items[i].el.bounds;
    var me: element.MouseEvent = .{ .x = b.x + b.w / 2, .y = b.y + b.h / 2 };
    _ = bubble(frame, i, "on_click", &me);
}

/// The nearest box around hit `i` that groups items like it.
fn groupOf(frame: *const Frame, i: u32, g: element.A11y.Role.Group) ?u32 {
    var p = frame.hits.items[i].parent;
    while (p != Frame.no_parent) : (p = frame.hits.items[p].parent) {
        if (g.holds(frame.hits.items[p].el.role())) return p;
    }
    return null;
}

/// The enabled items of the group at hit `box`, as painted: `orderOf` puts them in tree order.
const GroupItems = struct {
    frame: *const Frame,
    box: u32,
    group: element.A11y.Role.Group,
    at: u32 = 0,

    fn next(self: *GroupItems) ?u32 {
        const hits = self.frame.hits.items;
        while (self.at < hits.len) {
            const j = self.at;
            self.at += 1;
            const el = hits[j].el;
            if (el.disabled or el.focusKey() == .none) continue;
            const g = el.role().itemsIn() orelse continue;
            if (g.roles.ptr == self.group.roles.ptr and groupOf(self.frame, j, g) == self.box) return j;
        }
        return null;
    }
};

fn orderOf(frame: *const Frame, i: u32) u32 {
    return frame.hits.items[i].el.order;
}

/// Whether Tab stops at hit `i`: once in a group of items, at the one last focused, else the
/// one picked, else the first.
fn tabStop(self: *const Input, frame: *const Frame, i: u32) bool {
    const g = frame.hits.items[i].el.role().itemsIn() orelse return true;
    const box = groupOf(frame, i, g) orelse return true;
    var first: ?u32 = null;
    var picked: ?u32 = null;
    var items: GroupItems = .{ .frame = frame, .box = box, .group = g };
    while (items.next()) |j| {
        const el = frame.hits.items[j].el;
        if (self.focused != .none and el.focusKey() == self.focused) return j == i;
        const on = el.selected or (if (el.a11y) |a| a.toggled == .on else false);
        if (on and (picked == null or el.order < orderOf(frame, picked.?))) picked = j;
        if (first == null or el.order < orderOf(frame, first.?)) first = j;
    }
    return i == (picked orelse first orelse return true);
}

/// Whether the key types a character: a printable key with no modifier but Shift, or one
/// that AltGr or Option makes another character of.
fn types(k: ev.Key) bool {
    if (k.typed) return true;
    if (k.mods.ctrl or k.mods.alt or k.mods.super) return false;
    const c = @backingInt(k.code);
    return c >= 0x20 and c < 0x7f or c >= 0xa0 and c < 0x40000000;
}

/// Dismisses each overlay the press at `hit` is outside of, its anchor counting as inside:
/// pressing a menu's button closes it through the button's own handler, not twice.
/// A press dismisses the overlays it is outside of that are stacked above the topmost one it
/// is in, as the HTML popover API's light dismiss does: a press in a dialog's confirmation
/// leaves the dialog under it open.
fn dismissOutside(frame: *const Frame, hit: ?u32) bool {
    var ran = false;
    var from: usize = 0;
    if (hit) |t| {
        var i = frame.overlay_hits.items.len;
        while (i > 0) {
            i -= 1;
            if (within(frame, t, frame.overlay_hits.items[i])) {
                from = i + 1;
                break;
            }
        }
    }
    // The topmost first, as Escape closes them.
    var n = frame.overlay_hits.items.len;
    while (n > from) {
        n -= 1;
        const o = frame.overlay_hits.items[n];
        const el = frame.hits.items[o].el;
        if (el.disabled or el.leaving) continue;
        const h = el.eventsOf().on_dismiss orelse continue;
        if (hit) |t| {
            if (within(frame, t, o)) continue;
            const anchor = frame.hits.items[o].parent;
            if (el.overlay.?.anchor == .parent and anchor != Frame.no_parent and within(frame, t, anchor)) continue;
        }
        var e: element.DismissEvent = .{ .reason = .outside_press };
        h.call(&e);
        ran = true;
    }
    return ran;
}

/// Closes the overlays that left the window, which go when the user does, the topmost first.
/// Whether one did.
pub fn dismissPopups(frame: *const Frame) bool {
    var ran = false;
    var n = frame.overlay_hits.items.len;
    while (n > 0) {
        n -= 1;
        const el = frame.hits.items[frame.overlay_hits.items[n]].el;
        if (el.disabled or el.leaving) continue;
        const h = el.eventsOf().on_dismiss orelse continue;
        for (frame.popups.shown()) |p| {
            if (p.gid == el.gid) break;
        } else continue;
        var e: element.DismissEvent = .{ .reason = .outside_press };
        h.call(&e);
        ran = true;
    }
    return ran;
}

/// Escape that nothing handled dismisses the topmost overlay that can be.
fn dismissTop(frame: *const Frame, k: ev.Key) bool {
    if (k.code != .escape or @as(u8, @bitCast(k.mods)) != 0) return false;
    var i = frame.overlay_hits.items.len;
    while (i > 0) {
        i -= 1;
        const el = frame.hits.items[frame.overlay_hits.items[i]].el;
        if (el.disabled or el.leaving) continue;
        const h = el.eventsOf().on_dismiss orelse continue;
        var e: element.DismissEvent = .{ .reason = .escape };
        h.call(&e);
        return true;
    }
    return false;
}

fn within(frame: *const Frame, start: u32, target: u32) bool {
    var i = start;
    while (i != Frame.no_parent) : (i = frame.hits.items[i].parent) if (i == target) return true;
    return false;
}

fn keystroke(self: *Input, frame: *Frame, path: []const []const u8, ks: Keystroke, now_ms: i64) bool {
    if (self.pending_len == Keymap.max_keys) self.clearPending();
    var seq: [Keymap.max_keys]Keystroke = undefined;
    @memcpy(seq[0..self.pending_len], self.pending[0..self.pending_len]);
    seq[self.pending_len] = ks;
    const keys = seq[0 .. self.pending_len + 1];
    const m = self.keymap.match(keys, path);
    if (m.longer) {
        self.pending = seq;
        self.pending_len = @intCast(keys.len);
        self.pending_action = if (m.exact) |b| b.action else null;
        self.pending_deadline = now_ms + self.sequence_timeout_ms;
        return true;
    }
    if (m.exact) |b| {
        const sequence = self.pending_len > 0;
        self.clearPending();
        // One key bound to what nothing here handles does what it does unbound.
        if (self.dispatch(frame, b.action) or sequence) return true;
    }
    if (self.pending_len > 0) {
        // The sequence went nowhere: its keys do what they do alone, then this key starts over.
        const a = self.pending_action;
        self.clearPending();
        if (a) |action| _ = self.dispatch(frame, action);
        _ = self.keystroke(frame, path, ks, now_ms);
        return true;
    }
    if (ks.code == .tab and !ks.mods.ctrl and !ks.mods.alt and !ks.mods.super) {
        return self.tab(frame, ks.mods.shift);
    }
    return false;
}

fn clearPending(self: *Input) void {
    self.pending_len = 0;
    self.pending_action = null;
}

/// The topmost modal box shown, as a hit: what Tab keeps focus in.
fn modalOf(frame: *const Frame) ?u32 {
    var i = frame.overlay_hits.items.len;
    while (i > 0) {
        i -= 1;
        const o = frame.overlay_hits.items[i];
        const el = frame.hits.items[o].el;
        if (el.leaving) continue;
        if (modalWithin(frame, o)) |m| return m;
    }
    return null;
}

/// The overlay at hit `o` if modal, else its first modal box, which a backdrop overlay holds.
fn modalWithin(frame: *const Frame, o: u32) ?u32 {
    const el = frame.hits.items[o].el;
    if (el.a11y != null and el.a11y.?.modal) return o;
    for (frame.hits.items, 0..) |h, j| {
        if (h.el.a11y != null and h.el.a11y.?.modal and within(frame, @intCast(j), o)) return @intCast(j);
    }
    return null;
}

/// Moves focus to the next focusable box in tab order (or the previous), wrapping around,
/// and scrolls it into view as Blink does for focus. False when it left the window.
fn tab(self: *Input, frame: *Frame, back: bool) bool {
    const trap = modalOf(frame);
    var best: ?*const Element = null;
    var first: ?*const Element = null;
    var best_i: u32 = 0;
    var first_i: u32 = 0;
    var cur_order: ?u32 = null;
    if (self.focused != .none) {
        for (frame.hits.items) |h| if (h.el.focusKey() == self.focused) {
            cur_order = h.el.order;
        };
    }
    for (frame.hits.items, 0..) |h, i| {
        const el = h.el;
        if (el.focusKey() == .none or el.disabled) continue;
        if (trap) |t| if (!within(frame, @intCast(i), t)) continue;
        // A dialog takes focus as it opens, not by Tab, as `tabindex="-1"` does.
        if (el.role() == .dialog or el.role() == .alert_dialog) continue;
        if (el.focusKey() != self.focused and !self.tabStop(frame, @intCast(i))) continue;
        // The first in the direction of travel, for wrapping around.
        if (first == null or (if (back) el.order > first.?.order else el.order < first.?.order)) {
            first = el;
            first_i = @intCast(i);
        }
        const c = cur_order orelse continue;
        const ahead = if (back) el.order < c else el.order > c;
        if (ahead and (best == null or (if (back) el.order > best.?.order else el.order < best.?.order))) {
            best = el;
            best_i = @intCast(i);
        }
    }
    if (self.tab_leaves and trap == null and best == null and (cur_order != null or first == null)) {
        if (self.focused != .none) self.states_version +%= 1;
        self.focused = .none;
        return false;
    }
    if (best orelse first) |el| {
        const fk = el.focusKey();
        if (self.focused != fk or !self.focus_visible) self.states_version +%= 1;
        self.focused = fk;
        self.focus_visible = true;
        _ = frame.scrollIntoView(if (best != null) best_i else first_i, .center_if_needed, null, 0);
    }
    return true;
}

/// How a box asked for by key comes into view.
pub const Reveal = struct {
    alignment: Frame.Align = .nearest,
    /// Scrolls there smoothly rather than at once.
    smooth: bool = false,
};

/// Scrolls the focused box into view, after `focus` moved focus from code; whether anything
/// moved. The window calls it once the frame that has the box is laid out.
pub fn revealFocus(self: *Input, frame: *Frame, now_ms: i64) bool {
    var moved = false;
    if (self.reveal) {
        self.reveal = false;
        if (self.focused != .none) for (frame.hits.items, 0..) |h, i| if (h.el.focusKey() == self.focused) {
            moved = frame.scrollIntoView(@intCast(i), .center_if_needed, null, 0);
            break;
        };
    }
    if (self.reveal_key != .none) {
        const key = self.reveal_key;
        self.reveal_key = .none;
        for (frame.hits.items, 0..) |h, i| if (h.el.key == key or h.el.focusKey() == key) {
            const how = self.reveal_how;
            moved = frame.scrollIntoView(@intCast(i), how.alignment, if (how.smooth and self.smooth_scroll) .keyboard else null, now_ms) or moved;
            break;
        };
    }
    return moved;
}

const testing = std.testing;
const scene = @import("scene");
const text = @import("text");
const ui = element.ui;

const null_test_atlas: scene.Atlas = .{ .ptr = undefined, .vtable = &.{
    .get = struct {
        fn f(_: *anyopaque, k: scene.Atlas.Key) ?scene.Atlas.Tile {
            return .{ .kind = k.kind, .texture = 0, .uv = @splat(0), .size = .{ 0, 0 }, .origin = .{ 0, 0 } };
        }
    }.f,
    .insert = struct {
        fn f(_: *anyopaque, k: scene.Atlas.Key, _: scene.Atlas.Bitmap) scene.Atlas.Error!scene.Atlas.Tile {
            return .{ .kind = k.kind, .texture = 0, .uv = @splat(0), .size = .{ 0, 0 }, .origin = .{ 0, 0 } };
        }
    }.f,
} };
const Scroll = element.Scroll;

const Save = struct {};
const Hint = struct {};
const Top = struct {};

const Probe = struct {
    clicks: u32 = 0,
    saved_app: u32 = 0,
    saved_panel: u32 = 0,
    hints: u32 = 0,
    tops: u32 = 0,

    fn click(p: *Probe, _: *element.MouseEvent) void {
        p.clicks += 1;
    }
    fn saveApp(p: *Probe, _: *const Save) void {
        p.saved_app += 1;
    }
    fn savePanel(p: *Probe, _: *const Save) void {
        p.saved_panel += 1;
    }
    fn hint(p: *Probe, _: *const Hint) void {
        p.hints += 1;
    }
    fn top(p: *Probe, _: *const Top) void {
        p.tops += 1;
    }
};

const Harness = struct {
    arena: std.heap.ArenaAllocator,
    fonts: text.Fonts,
    texts: text.Cache = .{},
    theme: style.Theme = .{},
    frame: Frame,
    sc: scene.Scene = .{},
    probe: Probe = .{},
    a: *const Element = undefined,

    const pill: style.Style = .{
        .width = .px(100),
        .height = .px(40),
        .radius = .px(20),
        .cursor = .pointer,
        .background = .hex("#222222"),
        .hover = &.{ .background = .hex("#333333") },
    };

    fn render(h: *Harness, input: *Input) !void {
        _ = h.arena.reset(.retain_capacity);
        var b: ui.Build = .{ .arena = h.arena.allocator() };
        const a = ui.div(&b, .{ .class = &.{&pill}, .focus = .of("a"), .on_click = .of(&h.probe, Probe.click) });
        const root = ui.div(&b, .{
            .style = .{ .display = .flex, .padding = .px(10), .gap = .px(10) },
            .key_context = "App",
            .actions = &.{ .of(Save, &h.probe, Probe.saveApp), .of(Hint, &h.probe, Probe.hint), .of(Top, &h.probe, Probe.top) },
        })
            .child(a)
            .child(ui.div(&b, .{ .class = &.{&pill}, .focus = .of("b"), .key_context = "Panel", .actions = &.{.of(Save, &h.probe, Probe.savePanel)} }))
            .child(ui.div(&b, .{ .style = .{ .position = .absolute, .inset = .{ .left = .px(60), .top = .zero }, .width = .px(50), .height = .px(60), .pointer_events = false } }));
        try testing.expect(!b.failed);
        const env: Frame.Env = .{
            .gpa = testing.allocator,
            .arena = h.arena.allocator(),
            .theme = &h.theme,
            .fonts = &h.fonts,
            .texts = &h.texts,
            .default_family = undefined,
            .viewport = .{ 400, 300 },
            .states = input.states(),
        };
        try h.frame.layoutTree(root, &env);
        h.sc.clear();
        try h.frame.paint(root, &env, &h.sc, null_test_atlas);
        h.a = a;
    }

    fn deinit(h: *Harness) void {
        h.sc.deinit(testing.allocator);
        h.frame.deinit();
        h.texts.deinit(testing.allocator);
        h.fonts.deinit();
        h.arena.deinit();
    }
};

fn move(x: f32, y: f32) ev.Event {
    return .{ .mouse_moved = .{ .window = 1, .x = x, .y = y, .mods = .{} } };
}

fn button(down: bool, x: f32, y: f32) ev.Event {
    const b: ev.Button = .{ .window = 1, .x = x, .y = y, .button = .left, .clicks = 1, .mods = .{} };
    return if (down) .{ .mouse_down = b } else .{ .mouse_up = b };
}

fn press(code: ev.KeyCode, mods: ev.Mods) ev.Event {
    return .{ .key_down = .{ .window = 1, .code = code, .mods = mods, .repeat = false } };
}

test "pointer, focus, keys and actions follow the painted tree" {
    const gpa = testing.allocator;
    var keymap: Keymap = .init(gpa);
    defer keymap.deinit();
    try keymap.bind("ctrl-s", .of(Save{}), "");
    try keymap.bind("g", .of(Hint{}), "App");
    try keymap.bind("g g", .of(Top{}), "App");
    var input: Input = .init(gpa, &keymap);
    defer input.deinit();
    var h: Harness = .{ .arena = .init(gpa), .fonts = try text.Fonts.init(gpa), .frame = .init(gpa) };
    defer h.deinit();
    try h.render(&input);

    // Hover reaches the style pass; the overlay takes no pointer events.
    var fx = try input.handle(&h.frame, move(80, 30), 0);
    try testing.expect(fx.redraw);
    try testing.expectEqual(ev.Cursor.pointer, fx.cursor);
    try h.render(&input);
    try testing.expectEqual(core.Color.hex("#333333"), h.a.computed.background[0].solid);
    // The pill's rounded corner is not part of it.
    fx = try input.handle(&h.frame, move(12, 12), 0);
    try testing.expect(fx.redraw and fx.cursor == .default);
    try testing.expectEqual(1, input.hovered.items.len);

    // A click focuses without the focus ring; a press and release on different boxes is no click.
    _ = try input.handle(&h.frame, button(true, 60, 30), 0);
    _ = try input.handle(&h.frame, button(false, 60, 30), 0);
    try testing.expectEqual(1, h.probe.clicks);
    try testing.expectEqual(Element.Key.of("a"), input.focused);
    try testing.expect(!input.focus_visible);
    _ = try input.handle(&h.frame, button(true, 60, 30), 0);
    _ = try input.handle(&h.frame, button(false, 170, 30), 0);
    try testing.expectEqual(1, h.probe.clicks);

    // Tab moves focus in tree order and shows the ring; shift-tab and wrapping go back.
    _ = try input.handle(&h.frame, press(.tab, .{}), 0);
    try testing.expectEqual(Element.Key.of("b"), input.focused);
    try testing.expect(input.focus_visible);
    _ = try input.handle(&h.frame, press(.tab, .{}), 0);
    try testing.expectEqual(Element.Key.of("a"), input.focused);
    _ = try input.handle(&h.frame, press(.tab, .{ .shift = true }), 0);
    try testing.expectEqual(Element.Key.of("b"), input.focused);

    // In a page, Tab goes on to what is after the app, and comes in again at either end.
    input.tab_leaves = true;
    try testing.expect(!(try input.handle(&h.frame, press(.tab, .{}), 0)).taken);
    try testing.expectEqual(Element.Key.none, input.focused);
    try testing.expect((try input.handle(&h.frame, press(.tab, .{ .shift = true }), 0)).taken);
    try testing.expectEqual(Element.Key.of("b"), input.focused);
    input.tab_leaves = false;

    // What nothing is bound to is not taken.
    try testing.expect(!(try input.handle(&h.frame, press(.char('t'), .{ .ctrl = true }), 0)).taken);

    // Actions bubble from the focused box: the panel handles Save, the root otherwise.
    _ = try input.handle(&h.frame, press(.char('s'), .{ .ctrl = true }), 0);
    try testing.expectEqual(1, h.probe.saved_panel);
    input.focus(.of("a"));
    _ = try input.handle(&h.frame, press(.char('s'), .{ .ctrl = true }), 0);
    try testing.expectEqual(1, h.probe.saved_app);

    // "g g" completes; a lone "g" runs its own binding once the sequence times out.
    _ = try input.handle(&h.frame, press(.char('g'), .{}), 0);
    try testing.expectEqual(1, input.pendingKeys().len);
    _ = input.tick(&h.frame, 500);
    _ = try input.handle(&h.frame, press(.char('g'), .{}), 600);
    try testing.expectEqual(1, h.probe.tops);
    try testing.expectEqual(0, h.probe.hints);
    _ = try input.handle(&h.frame, press(.char('g'), .{}), 2000);
    try testing.expectEqual(3000, input.deadline().?);
    try testing.expect(input.tick(&h.frame, 3000).redraw);
    try testing.expectEqual(1, h.probe.hints);
    try testing.expectEqual(null, input.deadline());
}

const Scroller = struct {
    arena: std.heap.ArenaAllocator,
    fonts: text.Fonts,
    texts: text.Cache = .{},
    theme: style.Theme = .{},
    frame: Frame,
    sc: scene.Scene = .{},
    first: *const Element = undefined,
    fixed: *const Element = undefined,
    now_ms: i64 = 0,
    /// A page 1000 px tall instead, which the viewport scrolls.
    page: bool = false,
    /// Rows that take focus.
    focusable: bool = false,

    fn render(h: *Scroller, input: *Input) !void {
        _ = h.arena.reset(.retain_capacity);
        var b: ui.Build = .{ .arena = h.arena.allocator() };
        if (h.page) {
            const tall = ui.div(&b, .{ .style = .{ .height = .px(1000) } });
            h.first = tall;
            return h.draw(input, ui.div(&b, .{}).child(tall));
        }
        const box = ui.div(&b, .{ .style = .{ .width = .px(200), .height = .px(100), .overflow_y = .auto } });
        for (0..10) |i| {
            const row = ui.div(&b, .{ .style = .{ .height = .px(40) }, .focus = if (h.focusable) Element.Key.of(i) else .none });
            if (i == 0) h.first = row;
            _ = box.child(row);
        }
        const fixed = ui.div(&b, .{ .style = .{ .position = .fixed, .inset = .{ .left = .px(300), .top = .zero }, .width = .px(10), .height = .px(10) } });
        h.fixed = fixed;
        _ = box.child(fixed);
        try h.draw(input, ui.div(&b, .{}).child(box));
    }

    fn draw(h: *Scroller, input: *Input, root: *Element) !void {
        const env: Frame.Env = .{
            .gpa = testing.allocator,
            .arena = h.arena.allocator(),
            .theme = &h.theme,
            .fonts = &h.fonts,
            .texts = &h.texts,
            .default_family = undefined,
            .viewport = .{ 400, 300 },
            .states = input.states(),
            .now_ms = h.now_ms,
        };
        try h.frame.layoutTree(root, &env);
        h.sc.clear();
        try h.frame.paint(root, &env, &h.sc, null_test_atlas);
    }

    fn deinit(h: *Scroller) void {
        h.sc.deinit(testing.allocator);
        h.frame.deinit();
        h.texts.deinit(testing.allocator);
        h.fonts.deinit();
        h.arena.deinit();
    }

    fn state(h: *Scroller) Scroll {
        return h.scroll().*;
    }

    fn scroll(h: *Scroller) *Scroll {
        var it = h.frame.scrolls.valueIterator();
        return &it.next().?.scroll;
    }

    fn offset(h: *Scroller) f32 {
        return h.state().offset[1];
    }
};

fn wheel(x: f32, y: f32, dy: f32) ev.Event {
    return .{ .mouse_wheel = .{ .window = 1, .x = x, .y = y, .dx = 0, .dy = dy, .mods = .{} } };
}

test "scrolling by wheel, keys, thumb and track" {
    const gpa = testing.allocator;
    var keymap: Keymap = .init(gpa);
    defer keymap.deinit();
    var input: Input = .init(gpa, &keymap);
    defer input.deinit();
    input.smooth_scroll = false;
    var h: Scroller = .{ .arena = .init(gpa), .fonts = try text.Fonts.init(gpa), .frame = .init(gpa) };
    defer h.deinit();
    try h.render(&input);

    // 400 px of rows in 100: a vertical bar, whose gutter narrows the rows.
    const s = h.state();
    try testing.expectEqual([2]bool{ false, true }, s.bars);
    try testing.expectEqual([2]f32{ 190, 100 }, s.client);
    try testing.expectEqual([2]f32{ 0, 300 }, s.max);
    try testing.expectEqual(@as(f32, 190), h.first.bounds.w);

    // The wheel scrolls the content under the pointer, within its extent.
    try testing.expect((try input.handle(&h.frame, wheel(50, 50, 120), 0)).redraw);
    try h.render(&input);
    try testing.expectEqual(@as(f32, 120), h.offset());
    try testing.expectEqual(@as(f32, -120), h.first.bounds.y);
    try testing.expectEqual(@as(f32, 0), h.fixed.bounds.y);
    _ = try input.handle(&h.frame, wheel(50, 50, 1000), 0);
    try testing.expectEqual(@as(f32, 300), h.offset());
    // Over nothing that scrolls, it does nothing.
    _ = try input.handle(&h.frame, move(300, 200), 0);
    try testing.expect(!(try input.handle(&h.frame, wheel(300, 200, 120), 0)).redraw);

    // Keys scroll what is under the pointer when nothing has focus.
    _ = try input.handle(&h.frame, press(.home, .{}), 0);
    try testing.expectEqual(@as(f32, 300), h.offset());
    _ = try input.handle(&h.frame, move(50, 50), 0);
    _ = try input.handle(&h.frame, press(.home, .{}), 0);
    try testing.expectEqual(@as(f32, 0), h.offset());
    _ = try input.handle(&h.frame, press(.page_down, .{}), 0);
    try testing.expectEqual(@as(f32, 87.5), h.offset());
    _ = try input.handle(&h.frame, press(.down, .{}), 0);
    try testing.expectEqual(@as(f32, 127.5), h.offset());

    // The thumb (25 px of 100, 75 to travel) follows a drag; the track pages toward a press.
    _ = try input.handle(&h.frame, press(.home, .{}), 0);
    try h.render(&input);
    _ = try input.handle(&h.frame, button(true, 195, 5), 0);
    _ = try input.handle(&h.frame, move(195, 42.5), 0);
    try testing.expectEqual(@as(f32, 150), h.offset());
    _ = try input.handle(&h.frame, button(false, 195, 42.5), 0);
    try testing.expect(input.drag == null);
    try h.render(&input);
    _ = try input.handle(&h.frame, button(true, 195, 90), 0);
    _ = try input.handle(&h.frame, button(false, 195, 90), 0);
    try testing.expectEqual(@as(f32, 237), h.offset());
}

test "a page taller than the window scrolls by wheel, keys, arrows and thumb" {
    const gpa = testing.allocator;
    var keymap: Keymap = .init(gpa);
    defer keymap.deinit();
    var input: Input = .init(gpa, &keymap);
    defer input.deinit();
    input.smooth_scroll = false;
    var h: Scroller = .{ .arena = .init(gpa), .fonts = try text.Fonts.init(gpa), .frame = .init(gpa), .page = true };
    defer h.deinit();
    try h.render(&input);

    // 1000 px in a 300 px window, beside a 15 px bar.
    const v = &h.frame.viewport;
    try testing.expectEqual([2]bool{ false, true }, v.bars);
    try testing.expectEqual([2]f32{ 385, 300 }, v.client);
    try testing.expectEqual([2]f32{ 0, 700 }, v.max);
    try testing.expectEqual(@as(f32, 385), h.first.bounds.w);

    // Nothing in the page scrolls, so the wheel and keys move the page.
    _ = try input.handle(&h.frame, wheel(50, 50, 120), 0);
    try h.render(&input);
    try testing.expectEqual(@as(f32, 120), v.offset[1]);
    try testing.expectEqual(@as(f32, -120), h.first.bounds.y);
    _ = try input.handle(&h.frame, press(.end, .{}), 0);
    try testing.expectEqual(@as(f32, 700), v.offset[1]);
    _ = try input.handle(&h.frame, press(.home, .{}), 0);
    _ = try input.handle(&h.frame, press(.page_down, .{}), 0);
    try testing.expectEqual(@as(f32, 262.5), v.offset[1]);

    // The bar is the page's, not under it; its arrows step a line and its thumb drags.
    _ = try input.handle(&h.frame, press(.home, .{}), 0);
    try h.render(&input);
    try testing.expect(h.frame.hitTest(392, 150) == null);
    _ = try input.handle(&h.frame, button(true, 392, 295), 0);
    _ = try input.handle(&h.frame, button(false, 392, 295), 0);
    try testing.expectEqual(element.Scroll.line_step, v.offset[1]);
    _ = try input.handle(&h.frame, press(.home, .{}), 0);
    try h.render(&input);
    _ = try input.handle(&h.frame, button(true, 392, 25), 0);
    try testing.expect(input.drag != null);
    _ = try input.handle(&h.frame, move(392, 400), 0);
    try testing.expectEqual(@as(f32, 700), v.offset[1]);
    _ = try input.handle(&h.frame, button(false, 392, 200), 0);
    try testing.expect(input.drag == null);
}

test "a held arrow or track scrolls on after 250 ms, while the pointer stays on it" {
    const gpa = testing.allocator;
    var keymap: Keymap = .init(gpa);
    defer keymap.deinit();
    var input: Input = .init(gpa, &keymap);
    defer input.deinit();
    input.smooth_scroll = false;
    var h: Scroller = .{ .arena = .init(gpa), .fonts = try text.Fonts.init(gpa), .frame = .init(gpa), .page = true };
    defer h.deinit();
    try h.render(&input);
    const v = &h.frame.viewport;

    // The down arrow steps a line, paints pressed, and after 250 ms goes on at 800 px a second.
    _ = try input.handle(&h.frame, button(true, 392, 295), 0);
    try testing.expectEqual(@as(f32, 40), v.offset[1]);
    try testing.expectEqual(element.Scroll.Part.forward, v.pressed.?.part);
    try testing.expectEqual(@as(?i64, 250), input.deadline());
    try testing.expect(input.tick(&h.frame, 250).redraw);
    try testing.expectEqual(@as(?i64, null), input.deadline());
    h.now_ms = 500;
    try h.render(&input);
    try testing.expectEqual(@as(f32, 240), v.offset[1]);
    try testing.expect(h.frame.animating);

    // Off the arrow it pauses; back on, it resumes.
    _ = try input.handle(&h.frame, move(392, 150), 500);
    h.now_ms = 600;
    try h.render(&input);
    try testing.expectEqual(@as(f32, 240), v.offset[1]);
    _ = try input.handle(&h.frame, move(392, 295), 600);
    h.now_ms = 700;
    try h.render(&input);
    try testing.expectEqual(@as(f32, 320), v.offset[1]);
    _ = try input.handle(&h.frame, button(false, 392, 295), 700);
    try testing.expect(v.pressed == null and v.glide == null and input.held == null);

    // The track pages, then goes on until the thumb's end reaches the pointer.
    v.to(0, 0);
    try h.render(&input);
    _ = try input.handle(&h.frame, button(true, 392, 250), 1000);
    try testing.expectEqual(@as(f32, 262), v.offset[1]);
    _ = input.tick(&h.frame, 1250);
    h.now_ms = 1500;
    try h.render(&input);
    try testing.expect(v.glide == null);
    const bar = v.bar(1, h.frame.viewportBounds(), .{}, h.frame.viewport_scrollbar).?;
    try testing.expectApproxEqAbs(@as(f32, 250), bar.thumb.y + bar.thumb.h, 1);
    _ = try input.handle(&h.frame, button(false, 392, 250), 1500);
}

const Phases = struct {
    log: [8]u8 = undefined,
    n: usize = 0,
    stop_at: u8 = 0,

    fn add(p: *Phases, c: u8) void {
        p.log[p.n] = c;
        p.n += 1;
    }
    fn outerCapture(p: *Phases, e: *element.KeyEvent) void {
        p.add('O');
        if (p.stop_at == 'O') e.stop();
    }
    fn innerCapture(p: *Phases, _: *element.KeyEvent) void {
        p.add('I');
    }
    fn innerBubble(p: *Phases, _: *element.KeyEvent) void {
        p.add('i');
    }
    fn outerBubble(p: *Phases, _: *element.KeyEvent) void {
        p.add('o');
    }
    fn mouseCapture(p: *Phases, e: *element.MouseEvent) void {
        p.add('M');
        e.stop();
    }
    fn mouseDown(p: *Phases, _: *element.MouseEvent) void {
        p.add('m');
    }
};

test "capture handlers run from the root down before bubbling, and can end the event" {
    const gpa = testing.allocator;
    var keymap: Keymap = .init(gpa);
    defer keymap.deinit();
    var input: Input = .init(gpa, &keymap);
    defer input.deinit();
    var p: Phases = .{};
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var b: ui.Build = .{ .arena = arena.allocator() };
    const inner = ui.div(&b, .{
        .style = .{ .width = .px(50), .height = .px(50) },
        .focus = .of("inner"),
        .on_key_down_capture = .of(&p, Phases.innerCapture),
        .on_key_down = .of(&p, Phases.innerBubble),
        .on_mouse_down = .of(&p, Phases.mouseDown),
    });
    const root = ui.div(&b, .{
        .on_key_down_capture = .of(&p, Phases.outerCapture),
        .on_key_down = .of(&p, Phases.outerBubble),
    }).child(inner);
    var h: Scroller = .{ .arena = .init(gpa), .fonts = try text.Fonts.init(gpa), .frame = .init(gpa) };
    defer h.deinit();
    try h.draw(&input, root);
    input.focus(.of("inner"));

    _ = try input.handle(&h.frame, press(.char('x'), .{}), 0);
    try testing.expectEqualStrings("OIio", p.log[0..p.n]);
    p.n = 0;
    p.stop_at = 'O';
    try testing.expect((try input.handle(&h.frame, press(.char('x'), .{}), 0)).redraw);
    try testing.expectEqualStrings("O", p.log[0..p.n]);

    // A mouse capture that stops the press keeps it from the box and from focus.
    p.n = 0;
    input.blur();
    var b2: ui.Build = .{ .arena = arena.allocator() };
    const root2 = ui.div(&b2, .{ .on_mouse_down_capture = .of(&p, Phases.mouseCapture) }).child(ui.div(&b2, .{
        .style = .{ .width = .px(50), .height = .px(50) },
        .focus = .of("inner"),
        .on_mouse_down = .of(&p, Phases.mouseDown),
    }));
    try h.draw(&input, root2);
    _ = try input.handle(&h.frame, button(true, 10, 10), 0);
    try testing.expectEqualStrings("M", p.log[0..p.n]);
    try testing.expect(input.focused == .none);
}

test "tabbing scrolls the focused box into view as Blink does" {
    const gpa = testing.allocator;
    var keymap: Keymap = .init(gpa);
    defer keymap.deinit();
    var input: Input = .init(gpa, &keymap);
    defer input.deinit();
    var h: Scroller = .{ .arena = .init(gpa), .fonts = try text.Fonts.init(gpa), .frame = .init(gpa), .focusable = true };
    defer h.deinit();
    try h.render(&input);

    // Shown rows stay put, a partly hidden one comes to the nearest edge, and a hidden one
    // is centered.
    const want = [_]f32{ 0, 0, 20, 90 };
    for (want, 0..) |off, i| {
        _ = try input.handle(&h.frame, press(.tab, .{}), 0);
        try testing.expectEqual(Element.Key.of(i), input.focused);
        try testing.expectEqual(off, h.offset());
        try h.render(&input);
    }
    // Centering stays within the content.
    h.scroll().to(0, 300);
    try h.render(&input);
    _ = try input.handle(&h.frame, press(.tab, .{ .shift = true }), 0);
    try testing.expectEqual(Element.Key.of(2), input.focused);
    try testing.expectEqual(@as(f32, 50), h.offset());

    // Focus from code is revealed once a frame has the box.
    input.focus(.of(9));
    try h.render(&input);
    try testing.expect(input.revealFocus(&h.frame, 0));
    try testing.expectEqual(@as(f32, 300), h.offset());
}

test "window regions: drag around interactive boxes, buttons act on click" {
    const gpa = testing.allocator;
    var keymap: Keymap = .init(gpa);
    defer keymap.deinit();
    var input: Input = .init(gpa, &keymap);
    defer input.deinit();
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var fonts = try text.Fonts.init(gpa);
    defer fonts.deinit();
    var texts: text.Cache = .{};
    defer texts.deinit(gpa);
    const theme: style.Theme = .{};
    var frame: Frame = .init(gpa);
    defer frame.deinit();
    var sc: scene.Scene = .{};
    defer sc.deinit(gpa);
    var probe: Probe = .{};

    var b: ui.Build = .{ .arena = arena.allocator() };
    const box: style.Style = .{ .width = .px(40), .height = .px(30) };
    const bar = ui.div(&b, .{ .style = .{ .display = .flex, .height = .px(30) }, .window_region = .drag })
        .child(ui.div(&b, .{ .style = box }))
        .child(ui.div(&b, .{ .style = box, .on_click = .of(&probe, Probe.click) }))
        .child(ui.div(&b, .{ .style = box, .window_region = .maximize }).child(ui.div(&b, .{ .style = .{ .width = .px(10), .height = .px(10) } })))
        .child(ui.div(&b, .{ .style = box, .window_region = .close }));
    const root = ui.div(&b, .{}).child(bar);
    try testing.expect(!b.failed);
    const env: Frame.Env = .{
        .gpa = gpa,
        .arena = arena.allocator(),
        .theme = &theme,
        .fonts = &fonts,
        .texts = &texts,
        .default_family = undefined,
        .viewport = .{ 400, 300 },
        .states = input.states(),
    };
    try frame.layoutTree(root, &env);
    try frame.paint(root, &env, &sc, null_test_atlas);

    try testing.expectEqual(Element.WindowRegion.drag, frame.windowRegion(10, 10));
    try testing.expectEqual(Element.WindowRegion.drag, frame.windowRegion(300, 10));
    try testing.expectEqual(Element.WindowRegion.none, frame.windowRegion(50, 10));
    try testing.expectEqual(Element.WindowRegion.maximize, frame.windowRegion(85, 5));
    try testing.expectEqual(Element.WindowRegion.none, frame.windowRegion(10, 100));

    // A click on a button, or on what is inside it, asks the window to act.
    _ = try input.handle(&frame, button(true, 85, 5), 0);
    try testing.expectEqual(WindowAction.toggle_maximize, (try input.handle(&frame, button(false, 85, 5), 0)).window.?);
    _ = try input.handle(&frame, button(true, 130, 20), 0);
    try testing.expectEqual(WindowAction.close, (try input.handle(&frame, button(false, 130, 20), 0)).window.?);
    _ = try input.handle(&frame, button(true, 50, 20), 0);
    try testing.expectEqual(null, (try input.handle(&frame, button(false, 50, 20), 0)).window);
    try testing.expectEqual(1, probe.clicks);
}

test "wheel, key and track scrolls ease over the frames that follow" {
    const gpa = testing.allocator;
    var keymap: Keymap = .init(gpa);
    defer keymap.deinit();
    var input: Input = .init(gpa, &keymap);
    defer input.deinit();
    var h: Scroller = .{ .arena = .init(gpa), .fonts = try text.Fonts.init(gpa), .frame = .init(gpa) };
    defer h.deinit();
    try h.render(&input);

    // A notch moves nothing until frames come; halfway through its 200 ms it is halfway.
    try testing.expect((try input.handle(&h.frame, wheel(50, 50, 120), 0)).redraw);
    try testing.expectEqual(@as(f32, 0), h.offset());
    try testing.expectEqual([2]f32{ 0, 120 }, h.state().target());
    h.now_ms = 100;
    try h.render(&input);
    try testing.expect(h.frame.animating);
    try testing.expectApproxEqAbs(@as(f32, 60), h.offset(), 0.01);
    try testing.expectApproxEqAbs(@as(f32, -60), h.first.bounds.y, 0.5);
    // Another notch on the way adds to the target; the scroll ends there and stops asking
    // for frames.
    _ = try input.handle(&h.frame, wheel(50, 50, 120), 100);
    h.now_ms = 400;
    try h.render(&input);
    try testing.expect(!h.frame.animating);
    try testing.expectEqual(@as(f32, 240), h.offset());

    // Keys take 150 ms; the track pages as a wheel scroll of a page would (87 px: 200 ms),
    // and a thumb drag jumps.
    _ = try input.handle(&h.frame, press(.home, .{}), 400);
    h.now_ms = 549;
    try h.render(&input);
    try testing.expect(h.frame.animating and h.offset() > 0);
    h.now_ms = 550;
    try h.render(&input);
    try testing.expectEqual(@as(f32, 0), h.offset());
    _ = try input.handle(&h.frame, button(true, 195, 90), 550);
    _ = try input.handle(&h.frame, button(false, 195, 90), 550);
    try testing.expectEqual(@as(f32, 87), h.state().target()[1]);
    try testing.expectEqual(@as(f64, 200), h.state().motion.?.duration_ms);
    _ = try input.handle(&h.frame, button(true, 195, 5), 600);
    _ = try input.handle(&h.frame, move(195, 42.5), 600);
    try testing.expectEqual(@as(f32, 150), h.offset());
    try testing.expect(h.state().motion == null);
}

test "key_up, text_input, text_editing and dropped files dispatch and bubble with stop" {
    const gpa = testing.allocator;
    var keymap = Keymap.init(gpa);
    defer keymap.deinit();
    var input: Input = .init(gpa, &keymap);
    defer input.deinit();

    const State = struct {
        child_key_up: u32 = 0,
        parent_key_up: u32 = 0,
        text_calls: u32 = 0,
        last_text_len: usize = 0,
        edit_calls: u32 = 0,
        edit_start: i32 = -1,
        drop_calls: u32 = 0,
        drop_local: [2]f32 = .{ 0, 0 },
        last_path_len: usize = 0,
        stop_text: bool = false,

        fn onChildKeyUp(s: *@This(), e: *element.KeyEvent) void {
            s.child_key_up += 1;
            if (e.code == ev.KeyCode.char('a')) e.stop();
        }
        fn onParentKeyUp(s: *@This(), _: *element.KeyEvent) void {
            s.parent_key_up += 1;
        }
        fn onText(s: *@This(), e: *element.TextInputEvent) void {
            s.text_calls += 1;
            s.last_text_len = e.text.len;
            if (s.stop_text) e.stop();
        }
        fn onEdit(s: *@This(), e: *element.TextEditingEvent) void {
            s.edit_calls += 1;
            s.edit_start = e.start;
            e.stop();
        }
        fn onDrop(s: *@This(), e: *const element.dragging.Drop(element.dragging.Files)) void {
            s.drop_calls += 1;
            s.drop_local = e.local;
            s.last_path_len = e.item.paths[0].len;
        }
    };

    var st: State = .{};
    var arena: std.heap.ArenaAllocator = .init(gpa);
    defer arena.deinit();
    var fonts = try text.Fonts.init(gpa);
    defer fonts.deinit();
    var texts: text.Cache = .{};
    defer texts.deinit(gpa);
    var frame: Frame = .init(gpa);
    defer frame.deinit();
    const theme: style.Theme = .{};

    var b: ui.Build = .{ .arena = arena.allocator() };
    const box = ui.div(&b, .{
        .focus = .of("field"),
        .style = .{ .width = .px(100), .height = .px(40) },
        .on_key_up = .of(&st, State.onChildKeyUp),
        .on_text_input = .of(&st, State.onText),
        .on_text_editing = .of(&st, State.onEdit),
        .drops = &.{.of(element.dragging.Files, &st, State.onDrop)},
    });
    const root = ui.div(&b, .{
        .style = .{ .padding = .px(20) },
        .on_key_up = .of(&st, State.onParentKeyUp),
        .on_text_input = .of(&st, State.onText),
    }).child(box);

    try frame.layoutTree(root, &.{
        .gpa = gpa,
        .arena = arena.allocator(),
        .theme = &theme,
        .fonts = &fonts,
        .texts = &texts,
        .default_family = undefined,
        .viewport = .{ 200, 200 },
        .states = input.states(),
    });
    var sc: scene.Scene = .{};
    defer sc.deinit(gpa);
    try frame.paint(root, &.{
        .gpa = gpa,
        .arena = arena.allocator(),
        .theme = &theme,
        .fonts = &fonts,
        .texts = &texts,
        .default_family = undefined,
        .viewport = .{ 200, 200 },
    }, &sc, null_test_atlas);

    input.focus(.of("field"));

    // key_up: modifier key ignored; 'a' stopped on child, 'b' bubbles to parent.
    const lshift: ev.KeyCode = @fromBackingInt(0x400000e1);
    _ = try input.handle(&frame, .{ .key_up = .{ .window = 0, .code = lshift, .mods = .{}, .repeat = false } }, 0);
    try testing.expectEqual(@as(u32, 0), st.child_key_up);
    _ = try input.handle(&frame, .{ .key_up = .{ .window = 0, .code = ev.KeyCode.char('a'), .mods = .{}, .repeat = false } }, 1);
    try testing.expectEqual(@as(u32, 1), st.child_key_up);
    try testing.expectEqual(@as(u32, 0), st.parent_key_up);
    _ = try input.handle(&frame, .{ .key_up = .{ .window = 0, .code = ev.KeyCode.char('b'), .mods = .{}, .repeat = false } }, 2);
    try testing.expectEqual(@as(u32, 2), st.child_key_up);
    try testing.expectEqual(@as(u32, 1), st.parent_key_up);

    // text_input bubbles unless stopped.
    _ = try input.handle(&frame, .{ .text_input = .{ .window = 0, .text = "hi" } }, 3);
    try testing.expectEqual(@as(u32, 2), st.text_calls);
    try testing.expectEqual(@as(usize, 2), st.last_text_len);
    st.stop_text = true;
    _ = try input.handle(&frame, .{ .text_input = .{ .window = 0, .text = "zui" } }, 4);
    try testing.expectEqual(@as(u32, 3), st.text_calls);
    try testing.expectEqual(@as(usize, 3), st.last_text_len);

    // text_editing dispatches to focused element.
    _ = try input.handle(&frame, .{ .text_editing = .{ .window = 0, .text = "nihon", .start = 2, .length = 3 } }, 5);
    try testing.expectEqual(@as(u32, 1), st.edit_calls);
    try testing.expectEqual(@as(i32, 2), st.edit_start);

    // Dropped files hit-test coordinates and sets local coordinates relative to element.
    const drop_fx = try input.handle(&frame, .{ .dropped = .{ .window = 0, .x = 35, .y = 30, .paths = &.{"/tmp/doc.txt"} } }, 6);
    try testing.expect(drop_fx.redraw);
    try testing.expectEqual(@as(u32, 1), st.drop_calls);
    try testing.expectEqual(@as(usize, 12), st.last_path_len);
    try testing.expectApproxEqAbs(@as(f32, 15), st.drop_local[0], 0.01);
    try testing.expectApproxEqAbs(@as(f32, 10), st.drop_local[1], 0.01);
}
