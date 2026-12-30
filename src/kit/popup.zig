//! What a menu and a select keep between renders: whether they are open, where, which
//! submenus are, and the focus keys of their button and items, which move focus as the APG
//! describes: into the popup when it opens, back to the button when it closes by Escape or a
//! pick.

const std = @import("std");
const element = @import("element");
const App = @import("app").App;
const Input = @import("input").Input;

const Element = element.Element;
const Handler = element.Handler;
const MouseEvent = element.MouseEvent;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;

pub const max_depth = 4;

pub const Popup = struct {
    open: bool = false,
    /// A context menu's point; null under its button.
    at: ?[2]f32 = null,
    /// The item whose submenu is open at each depth, `depth` of them.
    path: [max_depth]u16 = @splat(0),
    depth: u8 = 0,
    /// Where focus goes back to when it closes: the focus key of the button that opens it,
    /// set as it renders; none for one that gives it back to what had it, `restore`.
    button: Element.Key = .none,
    /// What had focus as it opened.
    restore: Element.Key = .none,
    /// The press on its button left the focus at `restore`, where it goes back to then.
    kept: bool = false,
    /// It is a menu bar's: left and right go on to the menus beside it, and its items run from
    /// where focus was.
    bar: bool = false,
    /// When a press outside closed it, by the window's clock.
    out_ms: ?i64 = null,

    /// A focus key for its button, when the app gives none.
    pub fn buttonKey(self: *const Popup) Element.Key {
        return key(self, 0xffff, 0xffff);
    }

    /// The focus key of item `i` at submenu depth `depth`.
    pub fn itemKey(self: *const Popup, depth: usize, i: usize) Element.Key {
        return key(self, depth, i);
    }

    fn key(self: *const Popup, depth: usize, i: usize) Element.Key {
        var h = std.hash.Wyhash.init(0x6b69742d706f70);
        h.update(std.mem.asBytes(&@intFromPtr(self)));
        h.update(std.mem.asBytes(&depth));
        h.update(std.mem.asBytes(&i));
        return @fromBackingInt(h.final() & ~@as(u64, 1) | 2);
    }

    pub fn subOpen(self: *const Popup, depth: usize, i: usize) bool {
        return self.depth > depth and self.path[depth] == i;
    }

    /// Opens it with focus on `first` of the top level.
    pub fn show(self: *Popup, cx: *EventCx, first: usize) void {
        self.open = true;
        self.depth = 0;
        self.out_ms = null;
        if (cx.window) |w| {
            self.restore = w.input.focused;
            self.kept = w.input.kept_focus and self.restore != self.button;
            if (cx.app.global(Around)) |a| a.scope = w.input.scope else |_| {}
        }
        cx.focus(self.itemKey(0, first));
        cx.notify();
    }

    /// Closes it, giving focus back if `refocus`.
    pub fn close(self: *Popup, cx: *EventCx, refocus: bool) void {
        self.open = false;
        self.depth = 0;
        self.at = null;
        if (refocus) cx.refocus(if (self.button != .none and !self.kept) self.button else self.restore);
        cx.notify();
    }

    /// Closes submenus deeper than `depth`.
    pub fn closeFrom(self: *Popup, cx: *EventCx, depth: u8) void {
        if (self.depth <= depth) return;
        self.depth = depth;
        cx.notify();
    }

    /// Opens the submenu of item `i`, with focus on its item `first` if given.
    pub fn openSub(self: *Popup, cx: *EventCx, depth: u8, i: u16, first: ?usize) void {
        self.path[depth] = i;
        self.depth = depth + 1;
        if (first) |f| cx.focus(self.itemKey(depth + 1, f));
        cx.notify();
    }
};

/// What the focused box offered as the popup last shown opened: its key contexts and the
/// actions handled there.
pub const Around = struct { scope: Input.Scope = .{} };

/// A click that runs `inner`, then closes `popup` with focus back on its button.
pub fn closing(cx: *RenderCx, popup: *Popup, inner: ?Handler(MouseEvent)) Handler(MouseEvent) {
    const C = struct {
        popup: *Popup,
        inner: ?Handler(MouseEvent),

        fn run(self: *const @This(), ecx: *EventCx, e: *MouseEvent) void {
            if (self.inner) |h| h.call(e);
            self.popup.close(ecx, true);
            e.stop();
        }
    };
    const c = cx.build.arena.create(C) catch {
        cx.build.failed = true;
        return .on0(cx, popup, ignore);
    };
    c.* = .{ .popup = popup, .inner = inner };
    return .on0(cx, @as(*const C, c), C.run);
}

fn ignore(_: *Popup) void {}

/// The button's click: opens with focus on `first`, or closes.
pub fn toggle(self: *Popup, cx: *EventCx, first: usize) void {
    if (self.open) self.close(cx, false) else self.show(cx, first);
}

/// Down and Up on the button open it, at `first` or at `last`.
pub fn buttonKeys(self: *Popup, cx: *EventCx, e: *element.KeyEvent, first: usize, last: usize) void {
    // Keys from its items bubble here too.
    if (self.open) return;
    if (@as(u8, @bitCast(e.mods)) & ~@as(u8, @bitCast(@TypeOf(e.mods){ .alt = true })) != 0) return;
    switch (e.code) {
        .down => self.show(cx, first),
        .up => self.show(cx, last),
        else => return,
    }
    e.stop();
}

/// Escape closes the innermost level, with focus back on what opened it; a press outside
/// closes without moving focus.
pub fn dismissed(self: *Popup, cx: *EventCx, e: *element.DismissEvent, depth: u8) void {
    if (depth == 0) {
        if (e.reason == .outside_press) self.out_ms = cx.now();
        return self.close(cx, e.reason == .escape);
    }
    self.closeFrom(cx, depth - 1);
    if (e.reason == .escape) cx.focus(self.itemKey(depth - 1, self.path[depth - 1]));
}

/// Tab leaves the popup: it closes with focus on its button, where the next Tab goes on.
pub fn tabOut(self: *Popup, cx: *EventCx, e: *element.KeyEvent) void {
    if (e.code != .tab) return;
    self.close(cx, true);
    e.stop();
}
