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

const fields = @import("fields.zig");
const selecting_text = @import("selecting_text.zig");
const scrolling = @import("scrolling.zig");
const focus_mod = @import("focus.zig");
const keys = @import("keys.zig");
const dismissing = @import("dismissing.zig");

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
/// Where the last event had the pointer, which goes on past `pointer` while that is held.
moved_to: ?[2]f32 = null,
/// The pointer is hidden and stays where it is until the button comes up: see `holdPointer`.
holding: bool = false,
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
/// The last press left the focus there. See `MouseEvent.keepFocus`.
kept_focus: bool = false,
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

const text_select = element.selecting;

pub const blink_ms = 500;
/// How much a pixel of wheel with Ctrl zooms: a fifth larger or smaller a notch.
const wheel_zoom = 1.0015;
pub const blink_for_ms = 10_000;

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

const Selecting = fields.Selecting;
pub const edited = fields.edited;
const pressInput = fields.pressInput;
const setPrimary = fields.setPrimary;
pub const putPrimary = fields.putPrimary;
const pastePrimary = fields.pastePrimary;
pub const dragSelect = fields.dragSelect;
const codepointsToBytes = fields.codepointsToBytes;
pub const caretAt = fields.caretAt;
const caretOn = fields.caretOn;
pub const caretRect = fields.caretRect;
pub const typedIn = fields.typedIn;
pub const inputOf = fields.inputOf;
const pressText = selecting_text.pressText;
const dragText = selecting_text.dragText;
const text_scroll_step_ms = selecting_text.text_scroll_step_ms;
const scrollText = selecting_text.scrollText;
const clearText = selecting_text.clearText;
pub const selectedText = selecting_text.selectedText;
pub const clearSelection = selecting_text.clearSelection;
const tellSelect = selecting_text.tellSelect;
pub const textKey = selecting_text.textKey;
pub const textAction = selecting_text.textAction;
pub const extendText = selecting_text.extendText;
const Held = scrolling.Held;
const Drag = scrolling.Drag;
const autoscroll_delay_ms = scrolling.autoscroll_delay_ms;
const follow = scrolling.follow;
const scrollFrom = scrolling.scrollFrom;
const scrollBy = scrolling.scrollBy;
pub const userScrolls = scrolling.userScrolls;
pub const scrollerAt = scrolling.scrollerAt;
pub const scrollAt = scrolling.scrollAt;
pub const onBar = scrolling.onBar;
const pressBar = scrolling.pressBar;
pub const wakeBars = scrolling.wakeBars;
pub const viewport_gid = scrolling.viewport_gid;
const overBar = scrolling.overBar;
const glideHeld = scrolling.glideHeld;
const release = scrolling.release;
const dragThumb = scrolling.dragThumb;
pub const scrollKey = scrolling.scrollKey;
pub const focus = focus_mod.focus;
pub const refocus = focus_mod.refocus;
pub const blur = focus_mod.blur;
pub const focusOn = focus_mod.focusOn;
const tellFocus = focus_mod.tellFocus;
pub const focusBeside = focus_mod.focusBeside;
pub const focusIn = focus_mod.focusIn;
const focusAt = focus_mod.focusAt;
pub const focusTarget = focus_mod.focusTarget;
pub const tab = focus_mod.tab;
pub const Reveal = focus_mod.Reveal;
pub const revealFocus = focus_mod.revealFocus;
const keyDown = keys.keyDown;
pub const Scope = keys.Scope;
pub const notePath = keys.notePath;
pub const keepScope = keys.keepScope;
pub const contextPath = keys.contextPath;
pub const activate = keys.activate;
const clearPending = keys.clearPending;
pub const pendingKeys = keys.pendingKeys;
pub const dispatch = keys.dispatch;
pub const dispatchFrom = keys.dispatchFrom;
const dismissOutside = dismissing.dismissOutside;
pub const dismissPopups = dismissing.dismissPopups;
pub const within = dismissing.within;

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
    self.touch.deinit(self.gpa);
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
        .active = has(self.active.items, el.gid) or has(self.touch.tapped.items, el.gid),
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
    const fx = try self.handled(frame, e, now_ms);
    if (self.pressed == null and self.holding) {
        self.holding = false;
        self.moved_to = self.pointer;
    }
    return fx;
}

/// Keeps the pointer in place, hidden, until the button that is down comes up. What is dragged
/// hears of positions that go on as if the window and the screen had no edges.
pub fn holdPointer(self: *Input) void {
    // A finger is where it is.
    if (self.pressed != null and !self.touch.pressing()) self.holding = true;
}

fn handled(self: *Input, frame: *Frame, e: ev.Event, now_ms: i64) Error!Effects {
    var fx: Effects = .{};
    self.now_ms = now_ms;
    // Those that return effects end the event there.
    switch (e) {
        .mouse_moved => |p| if (try self.pointerMoved(frame, p, now_ms, &fx)) |done| return done,
        .mouse_left => {
            self.pointer = null;
            self.moved_to = null;
            // Edge-scrolling a selection needs the pointer: it stops with it.
            self.text_scrolled_ms = 0;
            if (self.held != null) _ = self.glideHeld(frame, now_ms);
            fx.redraw = try self.rehover(frame);
        },
        .mouse_down => |b| if (try self.buttonDown(frame, b, now_ms, &fx)) |done| return done,
        .mouse_up => |b| if (try self.buttonUp(frame, b, now_ms, &fx)) |done| return done,
        .mouse_wheel => |w| try self.wheelTurned(frame, w, now_ms, &fx),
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
            Touch.reset(self);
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

/// The pointer moved: a drag, a pan or a selection goes on, or what is under it changes.
fn pointerMoved(self: *Input, frame: *Frame, p: ev.Pointer, now_ms: i64, fx: *Effects) Error!?Effects {
    const from = self.moved_to orelse .{ p.x, p.y };
    self.moved_to = .{ p.x, p.y };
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
        return fx.*;
    }
    if (self.held != null) {
        fx.redraw = self.glideHeld(frame, now_ms);
        fx.cursor = .default;
        return fx.*;
    }
    fx.redraw = try self.rehover(frame) or fx.redraw;
    if (wakeBars(frame, p.x, p.y, now_ms)) fx.redraw = true;
    const target = if (self.pressed != null) self.find(frame, self.active.items) else frame.hitTest(p.x, p.y);
    var me: element.MouseEvent = .{ .x = p.x, .y = p.y, .delta = .{ p.x - from[0], p.y - from[1] }, .mods = p.mods, .held = self.pressed };
    if (target) |t| fx.redraw = bubble(frame, t, "on_mouse_move", &me) or fx.redraw;
    return null;
}

/// A button went down: overlays close, focus moves, and a press, a selection or a drag may start.
fn buttonDown(self: *Input, frame: *Frame, b: ev.Button, now_ms: i64, fx: *Effects) Error!?Effects {
    self.moved_to = .{ b.x, b.y };
    self.point(b.x, b.y);
    // Another button pressed in a drag is not a press on what is under it.
    if (self.dragging.active) return .{ .cursor = self.cursor(frame) };
    self.dragging.press = null;
    self.focused_before = self.focused;
    self.kept_focus = false;
    _ = self.endPan(frame);
    const dismissed = dismissOutside(frame, frame.hitTest(b.x, b.y));
    _ = Touch.halt(frame, frame.hitTest(b.x, b.y), now_ms);
    if (dismissed) fx.redraw = true;
    if (b.button == .left) if (self.pressBar(frame, b.x, b.y, now_ms)) {
        fx.redraw = true;
        return fx.*;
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
        if (!me.propagate) return fx.*;
    }
    const was = .{ self.focused, self.focus_visible, self.keyboard_away };
    self.focusAt(frame, hit);
    if (hit) |t| {
        const given = self.focused;
        _ = bubble(frame, t, "on_mouse_down", &me);
        if (me.keeps_focus and self.focused == given) {
            self.focused, self.focus_visible, self.keyboard_away = was;
            self.kept_focus = true;
            self.states_version +%= 1;
        }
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
    return null;
}

/// A button came up: what was held ends, and what both the press and it were on is clicked.
fn buttonUp(self: *Input, frame: *Frame, b: ev.Button, now_ms: i64, fx: *Effects) Error!?Effects {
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
        return fx.*;
    }
    _ = try self.rehover(frame);
    fx.redraw = true;
    const panned = self.gestures.panning();
    const lifted = if (b.button == .left) self.gestures.released(.{ b.x, b.y }, now_ms) else Gestures.Release{};
    if (lifted.pan) |pan| _ = tellPan(frame, panned, pan, b.mods);
    const under = self.pointer.?;
    const over = frame.hitTest(under[0], under[1]);
    if (over) |hit| {
        var me = mouseEvent(b);
        _ = bubble(frame, hit, "on_mouse_up", &me);
    }
    // What was pressed got the moves, so it is told as well.
    if (self.pressed != null) if (self.find(frame, self.active.items)) |held| {
        var shared = held;
        while (shared != Frame.no_parent and !isWithin(frame, over, shared)) shared = frame.pointerParent(shared);
        var me = mouseEvent(b);
        _ = bubbleUpTo(frame, held, shared, "on_mouse_up", &me);
    };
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
    return null;
}

/// The wheel turned, or fingers moved on a touchpad: zooms or scrolls what is under the pointer.
fn wheelTurned(self: *Input, frame: *Frame, w: ev.Wheel, now_ms: i64, fx: *Effects) Error!void {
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
    if (self.holding) return;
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

/// Whether an input was pressed since this was last asked: the user wants a keyboard, also one
/// they put away.
pub fn takeInputPressed(self: *Input) bool {
    defer self.input_pressed = false;
    return self.input_pressed;
}

pub const act = @import("acting.zig").act;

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
pub fn capture(frame: *const Frame, target: u32, comptime field: []const u8, e: anytype) bool {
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

fn isWithin(frame: *const Frame, start: ?u32, box: u32) bool {
    var i = start orelse return false;
    while (i != Frame.no_parent) : (i = frame.pointerParent(i)) if (i == box) return true;
    return false;
}

pub fn bubble(frame: *const Frame, start: u32, comptime field: []const u8, e: anytype) bool {
    return bubbleUpTo(frame, start, Frame.no_parent, field, e);
}

/// `end` itself is left out.
fn bubbleUpTo(frame: *const Frame, start: u32, end: u32, comptime field: []const u8, e: anytype) bool {
    var ran = false;
    var i = start;
    while (i != end) : (i = frame.pointerParent(i)) {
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

pub const ContextPath = [32][]const u8;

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

pub fn move(x: f32, y: f32) ev.Event {
    return .{ .mouse_moved = .{ .window = 1, .x = x, .y = y, .mods = .{} } };
}

pub fn button(down: bool, x: f32, y: f32) ev.Event {
    const b: ev.Button = .{ .window = 1, .x = x, .y = y, .button = .left, .clicks = 1, .mods = .{} };
    return if (down) .{ .mouse_down = b } else .{ .mouse_up = b };
}

pub fn press(code: ev.KeyCode, mods: ev.Mods) ev.Event {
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

pub const Scroller = struct {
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

    pub fn render(h: *Scroller, input: *Input) !void {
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

    pub fn deinit(h: *Scroller) void {
        h.sc.deinit(testing.allocator);
        h.frame.deinit();
        h.texts.deinit(testing.allocator);
        h.fonts.deinit();
        h.arena.deinit();
    }

    pub fn state(h: *Scroller) Scroll {
        return h.scroll().*;
    }

    pub fn scroll(h: *Scroller) *Scroll {
        var it = h.frame.scrolls.valueIterator();
        return &it.next().?.scroll;
    }

    pub fn offset(h: *Scroller) f32 {
        return h.state().offset[1];
    }
};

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
