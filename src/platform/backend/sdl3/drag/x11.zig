//! Drags out of a window on X11, which SDL does not do: the source's side of the XDND protocol
//! (https://www.freedesktop.org/wiki/Specifications/XDND), on the connection SDL has.

const std = @import("std");
const c = @import("sdl3");
const uris = @import("uris.zig");
const presses = @import("../x11_presses.zig");
const DragOut = @import("core").event.DragOut;

const X11 = @This();

const Display = opaque {};
const Window = c_ulong;
const Atom = c_ulong;

const Head = extern struct { type: c_int, serial: c_ulong = 0, send_event: c_int = 0, display: ?*Display = null };
const Message = extern struct { head: Head, window: Window, message_type: Atom, format: c_int, l: [5]c_long };
const Request = extern struct { head: Head, owner: Window, requestor: Window, selection: Atom, target: Atom, property: Atom, time: c_ulong };
const Notify = extern struct { head: Head, requestor: Window, selection: Atom, target: Atom, property: Atom, time: c_ulong };
const Pointer = extern struct { head: Head, window: Window, root: Window, subwindow: Window, time: c_ulong };
/// An event of an extension, and what those of XInput 2 begin with.
const Generic = extern struct { head: Head, extension: c_int, evtype: c_int, cookie: c_uint, data: ?*const Device };
const Device = extern struct { head: Head, extension: c_int, evtype: c_int, time: c_ulong };
const Event = extern union { type: c_int, generic: Generic, message: Message, request: Request, notify: Notify, pointer: Pointer, pad: [24]c_long };

const button_release = 5;
const motion_notify = 6;
const selection_request = 30;
const selection_notify = 31;
const client_message = 33;
const generic_event = 35;

/// What it calls of libX11, which SDL has loaded.
const Fns = struct {
    XInternAtom: *const fn (*Display, [*:0]const u8, c_int) callconv(.c) Atom,
    XSetSelectionOwner: *const fn (*Display, Atom, Window, c_ulong) callconv(.c) c_int,
    XGrabPointer: *const fn (*Display, Window, c_int, c_uint, c_int, c_int, Window, c_ulong, c_ulong) callconv(.c) c_int,
    XUngrabPointer: *const fn (*Display, c_ulong) callconv(.c) c_int,
    XQueryPointer: *const fn (*Display, Window, *Window, *Window, *c_int, *c_int, *c_int, *c_int, *c_uint) callconv(.c) c_int,
    XDefaultRootWindow: *const fn (*Display) callconv(.c) Window,
    XGetWindowProperty: *const fn (*Display, Window, Atom, c_long, c_long, c_int, Atom, *Atom, *c_int, *c_ulong, *c_ulong, *?[*]u8) callconv(.c) c_int,
    XChangeProperty: *const fn (*Display, Window, Atom, Atom, c_int, c_int, [*]const u8, c_int) callconv(.c) c_int,
    XSendEvent: *const fn (*Display, Window, c_int, c_long, *Event) callconv(.c) c_int,
    XFree: *const fn (*anyopaque) callconv(.c) c_int,
    XSync: *const fn (*Display, c_int) callconv(.c) c_int,
    XSetErrorHandler: *const fn (?*const ErrorHandler) callconv(.c) ?*const ErrorHandler,
};
const ErrorHandler = fn (*Display, *anyopaque) callconv(.c) c_int;

const Atoms = struct {
    XdndSelection: Atom,
    XdndAware: Atom,
    XdndProxy: Atom,
    XdndEnter: Atom,
    XdndPosition: Atom,
    XdndStatus: Atom,
    XdndLeave: Atom,
    XdndDrop: Atom,
    XdndFinished: Atom,
    XdndActionCopy: Atom,
    TARGETS: Atom,
    ATOM: Atom,
    UTF8_STRING: Atom,
    @"text/uri-list": Atom,
    @"text/plain": Atom,
    @"text/plain;charset=utf-8": Atom,
};

/// Newest version of the protocol spoken.
const version = 5;
/// How long a window dropped on has to take it.
const patience_ms = 3000;

gpa: std.mem.Allocator,
fns: Fns,
display: *Display,
atoms: Atoms,
drag: ?Drag = null,

const Drag = struct {
    source: Window,
    uri_list: []u8,
    text: []u8,
    types: [3]Atom,
    over: ?Target = null,
    /// It would take a drop where it last heard the pointer is.
    accepts: bool = false,
    /// It has yet to answer that; the pointer moved on since.
    waiting: bool = false,
    moved: bool = false,
    at: [2]c_int = .{ 0, 0 },
    time: c_ulong = 0,
    /// The button was let go, at a tick; null while it is held.
    released: ?u64 = null,
    dropped: bool = false,
    timer: c.SDL_TimerID = 0,
    grabbed: bool = false,
    end: ?bool = null,
};

const Target = struct {
    window: Window,
    /// Where its messages go.
    to: Window,
    version: u32,
};

/// Null when the app is not on X11.
pub fn init(gpa: std.mem.Allocator, window: *c.SDL_Window) ?*X11 {
    const ptr = c.SDL_GetPointerProperty(c.SDL_GetWindowProperties(window), c.SDL_PROP_WINDOW_X11_DISPLAY_POINTER, null) orelse return null;
    const lib = c.SDL_LoadObject("libX11.so.6") orelse return null;
    var fns: Fns = undefined;
    inline for (@typeInfo(Fns).@"struct".field_names) |name| {
        const sym = c.SDL_LoadFunction(lib, name) orelse return null;
        @field(fns, name) = @ptrCast(@alignCast(sym));
    }
    const display: *Display = @ptrCast(ptr);
    var atoms: Atoms = undefined;
    inline for (@typeInfo(Atoms).@"struct".field_names) |name| @field(atoms, name) = fns.XInternAtom(display, name, 0);
    const self = gpa.create(X11) catch return null;
    self.* = .{ .gpa = gpa, .fns = fns, .display = display, .atoms = atoms };
    return self;
}

pub fn deinit(self: *X11) void {
    self.end();
    self.gpa.destroy(self);
}

/// Hands the press under way to other apps as a drag of `out`; false when it cannot.
pub fn start(self: *X11, window: *c.SDL_Window, out: DragOut) bool {
    self.end();
    const number = c.SDL_GetNumberProperty(c.SDL_GetWindowProperties(window), c.SDL_PROP_WINDOW_X11_WINDOW_NUMBER, 0);
    if (number == 0) return false;
    const source: Window = @intCast(number);
    const a = &self.atoms;
    const uri_list = uris.list(self.gpa, out) catch return false;
    const text = uris.text(self.gpa, out) catch {
        self.gpa.free(uri_list);
        return false;
    };
    const plain = a.@"text/plain;charset=utf-8";
    self.drag = .{
        .source = source,
        .uri_list = uri_list,
        .text = text,
        .types = if (out.files.len > 0) .{ a.@"text/uri-list", plain, a.UTF8_STRING } else .{ plain, a.UTF8_STRING, a.@"text/plain" },
    };
    const quiet = self.hush();
    defer self.unhush(quiet);
    _ = self.fns.XSetSelectionOwner(self.display, a.XdndSelection, source, 0);
    // The press has the pointer until the button is let go. Refused where SDL listens to it by
    // XInput 2, whose events then come as well as these would.
    const mask = 1 << 3 | 1 << 6;
    self.drag.?.grabbed = self.fns.XGrabPointer(self.display, source, 0, mask, 1, 1, 0, 0, 0) == 0;
    c.SDL_SetX11EventHook(hook, self);
    self.move();
    return true;
}

/// Whether the drag that is out has ended: null while it has not, or there is none, else
/// whether something took it.
pub fn done(self: *X11) ?bool {
    const d = if (self.drag) |*d| d else return null;
    if (d.end == null) if (d.released) |at| if (c.SDL_GetTicks() - at >= patience_ms) {
        d.end = false;
    };
    return d.end;
}

/// Ends the drag that is out, if one is; nothing is dropped.
pub fn end(self: *X11) void {
    const d = if (self.drag) |*d| d else return;
    const quiet = self.hush();
    defer self.unhush(quiet);
    if (!d.dropped) self.leave(d);
    if (d.timer != 0) _ = c.SDL_RemoveTimer(d.timer);
    self.ungrab(d);
    _ = self.fns.XSetSelectionOwner(self.display, self.atoms.XdndSelection, 0, 0);
    presses.listen();
    self.gpa.free(d.uri_list);
    self.gpa.free(d.text);
    self.drag = null;
}

/// The windows it talks to may be gone by the time it does, which is no reason to stop the app
/// as Xlib does.
fn hush(self: *X11) ?*const ErrorHandler {
    _ = self.fns.XSync(self.display, 0);
    return self.fns.XSetErrorHandler(struct {
        fn ignore(_: *Display, _: *anyopaque) callconv(.c) c_int {
            return 0;
        }
    }.ignore);
}

fn unhush(self: *X11, was: ?*const ErrorHandler) void {
    _ = self.fns.XSync(self.display, 0);
    _ = self.fns.XSetErrorHandler(was);
}

/// Sees each event before SDL does; false keeps it from SDL.
fn hook(ctx: ?*anyopaque, xe: ?*c.XEvent) callconv(.c) bool {
    const self: *X11 = @ptrCast(@alignCast(ctx.?));
    const e: *Event = @ptrCast(@alignCast(xe.?));
    const d = if (self.drag) |*d| d else return true;
    const a = &self.atoms;
    switch (e.type) {
        motion_notify, button_release => self.pointed(d, e.type, e.pointer.time),
        // XInput 2 numbers its events alike.
        generic_event => if (e.generic.evtype == motion_notify or e.generic.evtype == button_release) {
            if (e.generic.data) |x| self.pointed(d, e.generic.evtype, x.time);
        },
        client_message => {
            const m = &e.message;
            if (m.message_type != a.XdndStatus and m.message_type != a.XdndFinished) return true;
            const t = d.over orelse return false;
            if (@as(Window, @bitCast(m.l[0])) != t.window) return false;
            const quiet = self.hush();
            defer self.unhush(quiet);
            if (m.message_type == a.XdndFinished) {
                if (d.dropped) finish(d, t.version < 5 or m.l[1] & 1 != 0);
                return false;
            }
            d.waiting = false;
            d.accepts = m.l[1] & 1 != 0;
            if (d.moved) self.tell(d) else if (d.released != null and !d.dropped) self.drop(d);
            return false;
        },
        selection_request => {
            if (e.request.selection != a.XdndSelection) return true;
            const quiet = self.hush();
            defer self.unhush(quiet);
            self.give(d, &e.request);
            return false;
        },
        else => {},
    }
    return true;
}

fn pointed(self: *X11, d: *Drag, what: c_int, time: c_ulong) void {
    if (d.released != null) return;
    const quiet = self.hush();
    defer self.unhush(quiet);
    d.time = time;
    self.move();
    if (what == button_release) self.release(d);
}

/// Finds the window under the pointer and tells it, and the one it left.
fn move(self: *X11) void {
    const d = &self.drag.?;
    const t = self.under(d);
    if (!std.meta.eql(t, d.over)) {
        self.leave(d);
        d.over = t;
        if (t) |n| self.say(n, self.atoms.XdndEnter, .{ 0, @as(c_long, @min(n.version, version)) << 24, @bitCast(d.types[0]), @bitCast(d.types[1]), @bitCast(d.types[2]) });
    }
    if (d.waiting) d.moved = true else self.tell(d);
}

fn tell(self: *X11, d: *Drag) void {
    d.moved = false;
    const t = d.over orelse return;
    d.waiting = true;
    self.say(t, self.atoms.XdndPosition, .{ 0, 0, @as(c_long, d.at[0]) << 16 | (d.at[1] & 0xffff), @bitCast(d.time), @bitCast(self.atoms.XdndActionCopy) });
}

fn leave(self: *X11, d: *Drag) void {
    if (d.over) |t| self.say(t, self.atoms.XdndLeave, .{ 0, 0, 0, 0, 0 });
    d.over = null;
    d.accepts = false;
    d.waiting = false;
    d.moved = false;
}

/// The button was let go: dropped where it is, once the window there has said it takes it.
fn release(self: *X11, d: *Drag) void {
    d.released = c.SDL_GetTicks();
    self.ungrab(d);
    d.timer = c.SDL_AddTimer(patience_ms, struct {
        fn wake(_: ?*anyopaque, _: c.SDL_TimerID, _: u32) callconv(.c) u32 {
            wakeLoop();
            return 0;
        }
    }.wake, null);
    if (d.over == null) finish(d, false) else if (!d.waiting) self.drop(d);
}

fn drop(self: *X11, d: *Drag) void {
    if (!d.accepts) {
        self.leave(d);
        finish(d, false);
        return;
    }
    d.dropped = true;
    self.say(d.over.?, self.atoms.XdndDrop, .{ 0, 0, @bitCast(d.time), 0, 0 });
}

fn ungrab(self: *X11, d: *Drag) void {
    if (d.grabbed) _ = self.fns.XUngrabPointer(self.display, 0);
    d.grabbed = false;
}

fn finish(d: *Drag, taken: bool) void {
    d.end = taken;
    wakeLoop();
}

fn wakeLoop() void {
    var e = std.mem.zeroes(c.SDL_Event);
    e.type = c.SDL_EVENT_USER;
    _ = c.SDL_PushEvent(&e);
}

/// Sends `t` a message, whose first number is the window the drag is from.
fn say(self: *X11, t: Target, message: Atom, l: [5]c_long) void {
    var e: Event = .{ .pad = @splat(0) };
    e.message = .{ .head = .{ .type = client_message, .display = self.display }, .window = t.window, .message_type = message, .format = 32, .l = l };
    e.message.l[0] = @bitCast(self.drag.?.source);
    _ = self.fns.XSendEvent(self.display, t.to, 0, 0, &e);
}

/// The window under the pointer that takes drops, if one does; where the pointer is goes to `at`.
fn under(self: *X11, d: *Drag) ?Target {
    const root = self.fns.XDefaultRootWindow(self.display);
    var w = root;
    // Down from the desktop, through what the window manager puts around windows.
    for (0..64) |_| {
        var on: Window = 0;
        var child: Window = 0;
        var in: [2]c_int = undefined;
        var mask: c_uint = 0;
        if (self.fns.XQueryPointer(self.display, w, &on, &child, &d.at[0], &d.at[1], &in[0], &in[1], &mask) == 0) return null;
        if (child == 0) break;
        w = child;
        if (self.target(w)) |t| return t;
    }
    return self.target(root);
}

fn target(self: *X11, w: Window) ?Target {
    const a = &self.atoms;
    var to = w;
    if (self.property(w, a.XdndProxy)) |p| {
        // One left behind by an app that crashed does not name itself.
        if (p != 0 and self.property(p, a.XdndProxy) == p) to = p;
    }
    const v = self.property(to, a.XdndAware) orelse return null;
    return if (v >= 3) .{ .window = w, .to = to, .version = @intCast(@min(v, 255)) } else null;
}

/// The first number of a window's property.
fn property(self: *X11, w: Window, name: Atom) ?c_ulong {
    var kind: Atom = 0;
    var format: c_int = 0;
    var n: c_ulong = 0;
    var after: c_ulong = 0;
    var data: ?[*]u8 = null;
    if (self.fns.XGetWindowProperty(self.display, w, name, 0, 1, 0, 0, &kind, &format, &n, &after, &data) != 0) return null;
    const p = data orelse return null;
    defer _ = self.fns.XFree(p);
    if (n == 0 or format != 32) return null;
    return @as(*align(1) const c_ulong, @ptrCast(p)).*;
}

/// Answers a window that asks for what is dragged, or for the forms it comes in.
fn give(self: *X11, d: *const Drag, r: *const Request) void {
    const a = &self.atoms;
    // An old app leaves out the property, meaning the target's name.
    const into = if (r.property != 0) r.property else r.target;
    var given = into;
    if (r.target == a.TARGETS) {
        _ = self.fns.XChangeProperty(self.display, r.requestor, into, a.ATOM, 32, 0, @ptrCast(&d.types), d.types.len);
    } else if (std.mem.indexOfScalar(Atom, &d.types, r.target) != null) {
        const bytes = if (r.target == a.@"text/uri-list") d.uri_list else d.text;
        _ = self.fns.XChangeProperty(self.display, r.requestor, into, r.target, 8, 0, bytes.ptr, std.math.lossyCast(c_int, bytes.len));
    } else given = 0;
    var e: Event = .{ .pad = @splat(0) };
    e.notify = .{ .head = .{ .type = selection_notify, .display = self.display }, .requestor = r.requestor, .selection = r.selection, .target = r.target, .property = given, .time = r.time };
    _ = self.fns.XSendEvent(self.display, r.requestor, 0, 0, &e);
}
