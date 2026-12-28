//! What fingers on a touch screen do. A press waits until it is known what it is: lifted, it is
//! a click; moved, it scrolls what is under it, or goes to the box that asks for it with
//! `touch_action` or `on_pan`, as a press of the primary button; held, it is a long press,
//! lifts what can be dragged, selects a word, or is a press of the secondary button. A second
//! finger pinches.

const std = @import("std");
const core = @import("core");
const element = @import("element");
const Input = @import("Input.zig");
const Gestures = @import("Gestures.zig");
const ev = core.event;
const Frame = element.Frame;
const Effects = Input.Effects;
const Error = Input.Error;

const Touch = @This();

fingers: [2]?Finger = @splat(null),
state: State = .none,
/// Where the first finger went down, and when.
from: [2]f32 = .{ 0, 0 },
since_ms: i64 = 0,
/// What it is on shows pressed.
shown: bool = false,
/// What was tapped, by gid, which shows pressed until then: a tap is over before a frame has shown it.
tapped: std.ArrayList(u64) = .empty,
tapped_until: ?i64 = null,
trail: Gestures.Trail = .{},
/// How fast what it stopped went.
stopped: [2]f32 = .{ 0, 0 },
/// The last click, for the next to be a double one.
last: struct { at: [2]f32 = .{ 0, 0 }, ms: i64 = std.math.minInt(i32), clicks: u8 = 0 } = .{},

const Finger = struct { id: u64, at: [2]f32 };

const State = union(enum) {
    none,
    waiting,
    /// Held on what can be dragged: moved, it drags it.
    lifted,
    /// It is the primary button.
    pressing,
    /// The box it scrolls, by gid.
    scrolling: u64,
    /// How far apart the fingers last were.
    pinching: f32,
    /// It did what it does; the rest until it lifts is nothing.
    spent,
};

/// How far a finger moves before it is no longer in place: more than a pointer, being wider.
const slop = 10;
const show_ms = 100;
/// The least a tap shows.
const shown_ms = 150;
const hold_ms = 500;
const double_ms = 400;
/// Flicks shorter than this add up.
const flick_ms = 250;
const double_slop = 24;

pub fn pressing(self: *const Touch) bool {
    return self.state == .pressing;
}

pub fn deinit(self: *Touch, gpa: std.mem.Allocator) void {
    self.tapped.deinit(gpa);
}

pub fn reset(input: *Input) void {
    input.touch.fingers = @splat(null);
    input.touch.state = .none;
    _ = endTap(input);
}

/// When `tick` next has something to do. A finger that waits has ended the tap before it.
pub fn deadline(self: *const Touch) ?i64 {
    if (self.state != .waiting) return self.tapped_until;
    return self.since_ms + @as(i64, if (self.shown) hold_ms else show_ms);
}

pub fn due(self: *const Touch, now_ms: i64) bool {
    return now_ms >= self.deadline() orelse return false;
}

/// Shows what a finger waits on as pressed, then does what holding it there does; or ends a tap.
pub fn tick(input: *Input, frame: *Frame, now_ms: i64) Error!Effects {
    const self = &input.touch;
    if (self.state != .waiting) return .{ .redraw = endTap(input), .cursor = input.cursor(frame) };
    var fx: Effects = .{ .redraw = true, .cursor = input.cursor(frame) };
    if (!self.shown) {
        self.shown = true;
        try showPressed(input, frame);
    }
    if (now_ms >= self.since_ms + hold_ms) try hold(input, frame, now_ms, &fx);
    return fx;
}

pub fn handle(input: *Input, frame: *Frame, t: ev.Touch, now_ms: i64) Error!Effects {
    const self = &input.touch;
    var fx: Effects = .{ .cursor = input.cursor(frame) };
    const at: [2]f32 = .{ t.x, t.y };
    switch (t.phase) {
        .start => {
            const new: Finger = .{ .id = t.finger, .at = at };
            if (self.state == .none) {
                self.fingers[0] = new;
                try down(input, frame, t, now_ms, &fx);
            } else if (self.fingers[0] != null and self.fingers[1] == null) {
                self.fingers[1] = new;
                try second(input, frame, t.mods, &fx);
            }
        },
        .move => {
            const f = self.finger(t.finger) orelse return fx;
            const was = f.at;
            f.at = at;
            if (self.state == .pinching) pinch(input, frame, .move, t.mods, &fx) else if (f == &self.fingers[0].?) try moved(input, frame, t, was, now_ms, &fx);
            fx.taken = self.takes(frame, at);
        },
        .end, .cancel => {
            const f = self.finger(t.finger) orelse return fx;
            const first = f == &self.fingers[0].?;
            f.at = at;
            if (self.state == .pinching) {
                pinch(input, frame, .end, t.mods, &fx);
                self.state = .spent;
            } else if (first) try up(input, frame, t, now_ms, &fx);
            self.fingers[if (first) 0 else 1] = null;
            if (self.fingers[0] == null and self.fingers[1] == null) self.state = .none;
        },
    }
    return fx;
}

/// Whether what the finger does is for something here, known from its first move on: a page around
/// the window decides then whether to scroll.
fn takes(self: *const Touch, frame: *Frame, at: [2]f32) bool {
    return switch (self.state) {
        .none, .spent => false,
        .lifted, .pressing, .scrolling, .pinching => true,
        .waiting => {
            const d: [2]f32 = .{ at[0] - self.from[0], at[1] - self.from[1] };
            if (d[0] == 0 and d[1] == 0) return false;
            const hit = frame.hitTest(self.from[0], self.from[1]);
            const axis = mostly(d);
            return claims(frame, hit, axis) or Input.scrollerAt(frame, hit, along(axis, -d[axis])) != null;
        },
    };
}

/// The axis `d` mostly goes along.
fn mostly(d: [2]f32) u1 {
    return if (@abs(d[1]) >= @abs(d[0])) 1 else 0;
}

fn along(axis: u1, by: f32) [2]f32 {
    return if (axis == 0) .{ by, 0 } else .{ 0, by };
}

fn finger(self: *Touch, id: u64) ?*Finger {
    for (&self.fingers) |*f| if (f.*) |*x| if (x.id == id) return x;
    return null;
}

fn down(input: *Input, frame: *Frame, t: ev.Touch, now_ms: i64, fx: *Effects) Error!void {
    const self = &input.touch;
    fx.redraw = endTap(input) or fx.redraw;
    self.from = .{ t.x, t.y };
    self.since_ms = now_ms;
    self.shown = false;
    self.trail = .{};
    self.trail.add(self.from, now_ms);
    const hit = frame.hitTest(t.x, t.y);
    self.stopped = .{ 0, 0 };
    // A finger on what still moves stops it, and takes hold of it.
    if (halt(frame, hit, now_ms)) |h| {
        self.state = .{ .scrolling = h.gid };
        self.stopped = h.speed;
        fx.redraw = true;
    } else if (Input.onBar(frame, hit, t.x, t.y, now_ms) or (claims(frame, hit, 0) and claims(frame, hit, 1))) {
        try press(input, frame, .left, 1, t.mods, now_ms, fx);
    } else self.state = .waiting;
}

fn moved(input: *Input, frame: *Frame, t: ev.Touch, was: [2]f32, now_ms: i64, fx: *Effects) Error!void {
    const self = &input.touch;
    const at: [2]f32 = .{ t.x, t.y };
    self.trail.add(at, now_ms);
    const d: [2]f32 = .{ at[0] - self.from[0], at[1] - self.from[1] };
    const far = std.math.hypot(d[0], d[1]) >= slop;
    switch (self.state) {
        .waiting => if (far) {
            const hit = frame.hitTest(self.from[0], self.from[1]);
            const axis = mostly(d);
            if (claims(frame, hit, axis)) {
                try press(input, frame, .left, 1, t.mods, now_ms, fx);
                return send(input, frame, .{ .mouse_moved = pointer(t) }, now_ms, fx);
            }
            try hidePressed(input, fx);
            // Along the way it mostly goes; where nothing scrolls that way, what scrolls back.
            const gid = Input.scrollerAt(frame, hit, along(axis, -d[axis])) orelse Input.scrollerAt(frame, hit, along(axis, d[axis]));
            self.state = if (gid) |g| .{ .scrolling = g } else .spent;
        },
        .lifted => if (far) {
            try press(input, frame, .left, 1, t.mods, now_ms, fx);
            try send(input, frame, .{ .mouse_moved = pointer(t) }, now_ms, fx);
        },
        .pressing => try send(input, frame, .{ .mouse_moved = pointer(t) }, now_ms, fx),
        .scrolling => |gid| if (Input.scrollAt(frame, gid)) |s| {
            const free = scrolls(frame, gid);
            if (s.by(if (free[0]) was[0] - at[0] else 0, if (free[1]) was[1] - at[1] else 0)) fx.redraw = true;
            if (s.wake(now_ms)) fx.redraw = true;
        },
        .none, .pinching, .spent => {},
    }
}

fn up(input: *Input, frame: *Frame, t: ev.Touch, now_ms: i64, fx: *Effects) Error!void {
    const self = &input.touch;
    const was = self.state;
    self.state = .spent;
    if (t.phase == .cancel) {
        try hidePressed(input, fx);
        if (was == .pressing) {
            fx.redraw = try input.dropPress(frame) or fx.redraw;
            try send(input, frame, .{ .mouse_left = t.window }, now_ms, fx);
        }
        return;
    }
    switch (was) {
        .waiting => {
            const l = &self.last;
            const again = now_ms - l.ms <= double_ms and std.math.hypot(self.from[0] - l.at[0], self.from[1] - l.at[1]) <= double_slop;
            l.* = .{ .at = self.from, .ms = now_ms, .clicks = if (again) l.clicks +| 1 else 1 };
            try press(input, frame, .left, l.clicks, t.mods, now_ms, fx);
            const until = shown_ms + if (self.shown) self.since_ms + show_ms else now_ms;
            if (until > now_ms) {
                try self.tapped.appendSlice(input.gpa, input.active.items);
                self.tapped_until = until;
            }
            try release(input, frame, .left, l.clicks, self.from, t, now_ms, fx);
        },
        .lifted => try secondary(input, frame, t.mods, now_ms, fx),
        .pressing => try release(input, frame, .left, 1, .{ t.x, t.y }, t, now_ms, fx),
        .scrolling => |gid| if (Input.scrollAt(frame, gid)) |s| {
            const v = self.trail.velocity(now_ms);
            const free = scrolls(frame, gid);
            var on: [2]f32 = .{ if (free[0]) -v[0] else 0, if (free[1]) -v[1] else 0 };
            if (now_ms - self.since_ms < flick_ms and on[0] * self.stopped[0] + on[1] * self.stopped[1] > 0)
                for (&on, self.stopped) |*o, was_on| {
                    o.* += was_on;
                };
            if (s.flingAt(on, if (ev.mac()) .apple else .even, now_ms)) fx.redraw = true;
        },
        .none, .pinching, .spent => {},
    }
}

/// What holding a finger in place does, by the innermost box that has something for it.
fn hold(input: *Input, frame: *Frame, now_ms: i64, fx: *Effects) Error!void {
    const self = &input.touch;
    self.state = .spent;
    const hit = frame.hitTest(self.from[0], self.from[1]) orelse return;
    if (Input.inputOf(frame, hit) != null) return word(input, frame, now_ms, fx);
    var i = hit;
    while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        const el = frame.hits.items[i].el;
        if (el.disabled) continue;
        const on = el.eventsOf();
        if (on.on_long_press) |f| {
            var e: element.MouseEvent = .{ .x = self.from[0], .y = self.from[1], .held = .left };
            Input.aim(frame, i, &e);
            f.call(&e);
            return hidePressed(input, fx);
        }
        if (on.drag != null or on.drag_out != null) {
            self.state = .lifted;
            return;
        }
        if (on.on_context_menu != null) return secondary(input, frame, .{}, now_ms, fx);
    }
    if (element.selecting.areaAt(frame, hit) != null) return word(input, frame, now_ms, fx);
    try secondary(input, frame, .{}, now_ms, fx);
}

/// Selects the word under the finger, and more as it moves.
fn word(input: *Input, frame: *Frame, now_ms: i64, fx: *Effects) Error!void {
    try press(input, frame, .left, 2, .{}, now_ms, fx);
}

fn secondary(input: *Input, frame: *Frame, mods: ev.Mods, now_ms: i64, fx: *Effects) Error!void {
    const self = &input.touch;
    const at = self.from;
    try press(input, frame, .right, 1, mods, now_ms, fx);
    self.state = .spent;
    try release(input, frame, .right, 1, at, .{ .window = 0, .finger = 0, .x = at[0], .y = at[1], .phase = .end, .mods = mods }, now_ms, fx);
}

/// A second finger came down: a pinch, where one is heard.
fn second(input: *Input, frame: *Frame, mods: ev.Mods, fx: *Effects) Error!void {
    const self = &input.touch;
    const mid = self.middle();
    var i = frame.hitTest(mid[0], mid[1]) orelse return;
    while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        if (!frame.hits.items[i].el.disabled and frame.hits.items[i].el.eventsOf().on_pinch != null) break;
    } else return;
    try hidePressed(input, fx);
    if (self.state == .pressing) fx.redraw = try input.dropPress(frame) or fx.redraw;
    self.state = .{ .pinching = self.apart() };
    pinch(input, frame, .start, mods, fx);
}

fn pinch(input: *Input, frame: *Frame, phase: element.GesturePhase, mods: ev.Mods, fx: *Effects) void {
    const self = &input.touch;
    const mid = self.middle();
    const now = self.apart();
    var e: element.PinchEvent = .{ .phase = phase, .scale = if (phase == .move) now / self.state.pinching else 1, .x = mid[0], .y = mid[1], .mods = mods };
    self.state.pinching = now;
    if (frame.hitTest(mid[0], mid[1])) |hit| fx.redraw = Input.bubble(frame, hit, "on_pinch", &e) or fx.redraw;
}

fn middle(self: *const Touch) [2]f32 {
    const a = self.fingers[0].?.at;
    const b = self.fingers[1].?.at;
    return .{ (a[0] + b[0]) / 2, (a[1] + b[1]) / 2 };
}

fn apart(self: *const Touch) f32 {
    const a = self.fingers[0].?.at;
    const b = self.fingers[1].?.at;
    return @max(1, std.math.hypot(a[0] - b[0], a[1] - b[1]));
}

/// Whether a finger moving along `axis` goes to a box around `hit` rather than scrolling what
/// that box is in.
fn claims(frame: *Frame, hit: ?u32, axis: u1) bool {
    var i = hit orelse return false;
    while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        const el = frame.hits.items[i].el;
        if (el.disabled) continue;
        if (el.eventsOf().on_pan != null) return true;
        switch (el.computed.touch_action) {
            .none => return true,
            .pan_x => if (axis == 1) return true,
            .pan_y => if (axis == 0) return true,
            .auto => {},
        }
        if (Frame.isScroller(el.computed) and frame.scrollOf(el).max[axis] > 0) return false;
    }
    return false;
}

fn scrolls(frame: *Frame, gid: u64) [2]bool {
    if (gid == Input.viewport_gid) return .{ true, true };
    const c = frame.hits.items[Input.hitOf(frame, gid) orelse return .{ false, false }].el.computed;
    return .{ Input.userScrolls(c.overflow_x), Input.userScrolls(c.overflow_y) };
}

const Halted = struct { gid: u64, speed: [2]f32 };

/// Stops the innermost box around `hit`, or the page, still moving after it was let go of.
pub fn halt(frame: *Frame, hit: ?u32, now_ms: i64) ?Halted {
    var i = hit orelse Frame.no_parent;
    while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        const el = frame.hits.items[i].el;
        if (!Frame.isScroller(el.computed)) continue;
        const s = frame.scrollOf(el);
        const f = s.fling orelse continue;
        s.fling = null;
        return .{ .gid = el.gid, .speed = f.speed(now_ms) };
    }
    const f = frame.viewport.fling orelse return null;
    frame.viewport.fling = null;
    return .{ .gid = Input.viewport_gid, .speed = f.speed(now_ms) };
}

fn press(input: *Input, frame: *Frame, button: ev.MouseButton, clicks: u8, mods: ev.Mods, now_ms: i64, fx: *Effects) Error!void {
    const self = &input.touch;
    self.state = .pressing;
    try send(input, frame, .{ .mouse_down = .{ .window = 0, .x = self.from[0], .y = self.from[1], .button = button, .clicks = clicks, .mods = mods } }, now_ms, fx);
}

/// Lifts the button, and the pointer with it: a finger that is up is nowhere.
fn release(input: *Input, frame: *Frame, button: ev.MouseButton, clicks: u8, at: [2]f32, t: ev.Touch, now_ms: i64, fx: *Effects) Error!void {
    try send(input, frame, .{ .mouse_up = .{ .window = t.window, .x = at[0], .y = at[1], .button = button, .clicks = clicks, .mods = t.mods } }, now_ms, fx);
    try send(input, frame, .{ .mouse_left = t.window }, now_ms, fx);
}

fn send(input: *Input, frame: *Frame, e: ev.Event, now_ms: i64, fx: *Effects) Error!void {
    const more = try input.handle(frame, e, now_ms);
    fx.* = .{ .redraw = fx.redraw or more.redraw, .window = more.window orelse fx.window, .cursor = more.cursor };
}

fn pointer(t: ev.Touch) ev.Pointer {
    return .{ .window = t.window, .x = t.x, .y = t.y, .mods = t.mods };
}

/// Whether there was one.
fn endTap(input: *Input) bool {
    if (input.touch.tapped_until == null) return false;
    input.touch.tapped_until = null;
    input.touch.tapped.clearRetainingCapacity();
    input.states_version +%= 1;
    return true;
}

fn showPressed(input: *Input, frame: *Frame) Error!void {
    var i = frame.hitTest(input.touch.from[0], input.touch.from[1]) orelse return;
    input.active.clearRetainingCapacity();
    while (i != Frame.no_parent) : (i = frame.pointerParent(i)) try input.active.append(input.gpa, frame.hits.items[i].el.gid);
    input.states_version +%= 1;
}

fn hidePressed(input: *Input, fx: *Effects) Error!void {
    if (!input.touch.shown or input.active.items.len == 0) return;
    input.active.clearRetainingCapacity();
    input.states_version +%= 1;
    fx.redraw = true;
}
