//! Scrolling by wheel, touchpad, keys and the scrollbars, whose held arrows and tracks scroll on.

const std = @import("std");
const core = @import("core");
const style = @import("style");
const element = @import("element");
const scene = @import("scene");
const Input = @import("Input.zig");
const ev = core.event;
const Frame = element.Frame;
const Element = element.Element;

const modalOf = @import("dismissing.zig").modalOf;
const within = @import("dismissing.zig").within;

pub const Held = struct {
    gid: u64,
    axis: u1,
    part: element.Scroll.Part,
    since_ms: i64,
    /// Past the delay: it glides while the pointer is on its part.
    started: bool = false,
};

/// Chromium's: a held arrow or track waits 250 ms, then scrolls on at its step 20 times a
/// second (the main thread's 50 ms timer, which the compositor turns into a steady speed).
pub const autoscroll_delay_ms = 250;

const autoscroll_rate = 20;

pub const Drag = struct {
    gid: u64,
    axis: u1,
    /// The pointer's distance from the thumb's start along the track.
    grab: f32,
};

/// Scrolls with fingers on a touchpad, at once, and notes how fast for when they let go.
pub fn follow(self: *Input, frame: *Frame, hit: ?u32, d: [2]f32, now_ms: i64) bool {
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

/// Scrolls the innermost container from `start` up that the user can scroll and that moves
/// by `d`, as a wheel or key scroll goes to the nearest box that can take it.
pub fn scrollFrom(self: *const Input, frame: *Frame, start: u32, d: [2]f32, kind: element.Scroll.Kind, now_ms: i64) bool {
    var i = start;
    while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        const el = frame.hits.items[i].el;
        if (Frame.isScroller(el.computed)) {
            const dx = if (userScrolls(el.computed.overflow_x)) d[0] else 0;
            const dy = if (userScrolls(el.computed.overflow_y)) d[1] else 0;
            if (scrollBy(self, frame.scrollOf(el), .{ dx, dy }, kind, now_ms)) return true;
        }
        // Nothing behind a modal box scrolls.
        if (el.a11y != null and el.a11y.?.modal) return false;
    }
    if (modalOf(frame) != null) return false;
    // Then the page.
    return scrollBy(self, &frame.viewport, d, kind, now_ms);
}

pub fn scrollBy(self: *const Input, s: *element.Scroll, d: [2]f32, kind: element.Scroll.Kind, now_ms: i64) bool {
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
pub fn pressBar(self: *Input, frame: *Frame, x: f32, y: f32, now_ms: i64) bool {
    // The viewport's bars cover the page.
    if (frame.onViewportBar(x, y)) {
        _ = pressScrollbar(self, barsOf(frame, viewport_gid).?, viewport_gid, x, y, frame.scale, now_ms);
        return true;
    }
    var i = frame.hitTest(x, y) orelse return false;
    // An overlay covers the bars of the boxes it is in.
    while (i != Frame.no_parent) : (i = frame.pointerParent(i)) {
        const h = frame.hits.items[i];
        if (!Frame.isScroller(h.el.computed)) continue;
        if (pressScrollbar(self, barsOf(frame, h.el.gid).?, h.el.gid, x, y, frame.scale, now_ms)) return true;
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
pub fn overBar(frame: *const Frame, el: *const Element, p: [2]f32) bool {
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
        _ = scrollBy(self, s, d, .wheel, now_ms);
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
pub fn glideHeld(self: *Input, frame: *Frame, now_ms: i64) bool {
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
pub fn release(self: *Input, frame: *Frame) void {
    const gid = if (self.drag) |d| d.gid else if (self.held) |h| h.gid else return;
    if (barsOf(frame, gid)) |bars| {
        bars.s.pressed = null;
        bars.s.glide = null;
    }
    self.drag = null;
    self.held = null;
}

/// Moves a dragged thumb's container so the thumb follows the pointer.
pub fn dragThumb(frame: *Frame, d: Drag, w: [2]f32) bool {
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
pub fn scrollKey(self: *const Input, frame: *Frame, k: ev.Key, now_ms: i64) bool {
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
    if (from == frame.hits.items.len) return scrollBy(self, &frame.viewport, d, .keyboard, now_ms);
    return scrollFrom(self, frame, from, d, .keyboard, now_ms);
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

const Keymap = @import("Keymap.zig");
const testing = std.testing;
const text = @import("text");
const move = Input.move;
const button = Input.button;
const press = Input.press;
const Scroller = Input.Scroller;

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
