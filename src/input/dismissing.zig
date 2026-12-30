//! Overlays closed by a press outside or Escape, and modals, which keep focus in.

const core = @import("core");
const element = @import("element");
const Input = @import("Input.zig");
const ev = core.event;
const Frame = element.Frame;

/// Dismisses each overlay the press at `hit` is outside of, its anchor counting as inside:
/// pressing a menu's button closes it through the button's own handler, not twice.
/// A press dismisses the overlays it is outside of that are stacked above the topmost one it
/// is in, as the HTML popover API's light dismiss does: a press in a dialog's confirmation
/// leaves the dialog under it open.
pub fn dismissOutside(frame: *const Frame, hit: ?u32) bool {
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
pub fn dismissTop(frame: *const Frame, k: ev.Key) bool {
    if (!isEscape(k.code, k.mods)) return false;
    const top = topOf(frame) orelse return false;
    var e: element.DismissEvent = .{ .reason = .escape };
    frame.hits.items[top].el.eventsOf().on_dismiss.?.call(&e);
    return true;
}

/// The topmost overlay that can be dismissed, as a hit.
pub fn topOf(frame: *const Frame) ?u32 {
    var i = frame.overlay_hits.items.len;
    while (i > 0) {
        i -= 1;
        const el = frame.hits.items[frame.overlay_hits.items[i]].el;
        if (el.disabled or el.leaving) continue;
        if (el.eventsOf().on_dismiss != null) return frame.overlay_hits.items[i];
    }
    return null;
}

pub fn isEscape(code: ev.KeyCode, mods: ev.Mods) bool {
    return code == .escape and @as(u8, @bitCast(mods)) == 0;
}

pub fn within(frame: *const Frame, start: u32, target: u32) bool {
    var i = start;
    while (i != Frame.no_parent) : (i = frame.hits.items[i].parent) if (i == target) return true;
    return false;
}

/// The topmost modal box shown, as a hit: what Tab keeps focus in.
pub fn modalOf(frame: *const Frame) ?u32 {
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
