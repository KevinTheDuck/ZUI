//! Drags out of a window on Wayland, which SDL does not do: a data source on the connection SDL
//! has. The system lets only the press under way start one, and SDL does not tell which that
//! was, so a pointer of its own listens for it. That pointer also tells a touchpad from a wheel,
//! and when the fingers leave it, which SDL does not either.
//!
//! While a drag is out, a thread answers for it: the app may be the one reading what it gives,
//! when it is dropped on a window of its own, and would wait for itself.

const std = @import("std");
const c = @import("sdl3");
const uris = @import("uris.zig");
const DragOut = @import("core").event.DragOut;

const Wayland = @This();

const Proxy = opaque {};
const Queue = opaque {};
const Interface = opaque {};
const Arg = extern union { i: i32, u: u32, s: ?[*:0]const u8, o: ?*Proxy, n: u32, h: i32 };

/// What it calls of libwayland, which SDL has loaded.
const Fns = struct {
    wl_proxy_marshal_array: *const fn (*Proxy, u32, ?[*]Arg) callconv(.c) void,
    wl_proxy_marshal_array_constructor_versioned: *const fn (*Proxy, u32, ?[*]Arg, *const Interface, u32) callconv(.c) ?*Proxy,
    wl_proxy_add_listener: *const fn (*Proxy, *const anyopaque, ?*anyopaque) callconv(.c) c_int,
    wl_proxy_destroy: *const fn (*Proxy) callconv(.c) void,
    wl_proxy_get_version: *const fn (*Proxy) callconv(.c) u32,
    wl_proxy_create_wrapper: *const fn (*Proxy) callconv(.c) ?*Proxy,
    wl_proxy_wrapper_destroy: *const fn (*Proxy) callconv(.c) void,
    wl_proxy_set_queue: *const fn (*Proxy, ?*Queue) callconv(.c) void,
    wl_display_create_queue: *const fn (*Proxy) callconv(.c) ?*Queue,
    wl_event_queue_destroy: *const fn (*Queue) callconv(.c) void,
    wl_display_prepare_read_queue: *const fn (*Proxy, *Queue) callconv(.c) c_int,
    wl_display_dispatch_queue_pending: *const fn (*Proxy, *Queue) callconv(.c) c_int,
    wl_display_read_events: *const fn (*Proxy) callconv(.c) c_int,
    wl_display_cancel_read: *const fn (*Proxy) callconv(.c) void,
    wl_display_get_fd: *const fn (*Proxy) callconv(.c) c_int,
    wl_display_flush: *const fn (*Proxy) callconv(.c) c_int,
    wl_registry_interface: *const Interface,
    wl_seat_interface: *const Interface,
    wl_pointer_interface: *const Interface,
    wl_data_device_manager_interface: *const Interface,
    wl_data_device_interface: *const Interface,
    wl_data_source_interface: *const Interface,
};

gpa: std.mem.Allocator,
fns: Fns,
display: *Proxy,
registry: *Proxy,
manager: ?*Proxy = null,
manager_version: u32 = 0,
seats: [4]Seat = @splat(.{}),
/// The seat pressed last.
pressed: ?*Seat = null,
/// What scrolled last, where the desktop tells.
source: ?Source = null,
drag: ?*Drag = null,

const Source = enum(u32) { wheel, finger, continuous, wheel_tilt, _ };

const Seat = struct {
    of: *Wayland = undefined,
    seat: ?*Proxy = null,
    pointer: ?*Proxy = null,
    /// The surface the pointer is over, and the press on it.
    surface: ?*Proxy = null,
    serial: u32 = 0,
    /// The fingers stopped scrolling, in the frame of events under way.
    stopped: bool = false,
};

/// A drag that is out, and its thread's until `over`.
const Drag = struct {
    of: *Wayland,
    thread: ?std.Thread = null,
    queue: *Queue,
    source: *Proxy,
    device: *Proxy,
    /// What the pointer is over is offered to this app too, by a device that wants none of it.
    offers: std.ArrayList(*Proxy) = .empty,
    out: DragOut,
    uri_list: []u8,
    text: []u8,
    /// It was dropped on a window of this app.
    here: std.atomic.Value(bool) = .init(false),
    stop: std.atomic.Value(bool) = .init(false),
    over: std.atomic.Value(bool) = .init(false),
    taken: bool = false,
};

/// Null when the app is not on Wayland, or its desktop cannot do it.
pub fn init(gpa: std.mem.Allocator) ?*Wayland {
    const ptr = c.SDL_GetPointerProperty(c.SDL_GetGlobalProperties(), c.SDL_PROP_GLOBAL_VIDEO_WAYLAND_WL_DISPLAY_POINTER, null) orelse return null;
    const lib = c.SDL_LoadObject("libwayland-client.so.0") orelse return null;
    var fns: Fns = undefined;
    inline for (@typeInfo(Fns).@"struct".field_names) |name| {
        const sym = c.SDL_LoadFunction(lib, name) orelse return null;
        @field(fns, name) = @ptrCast(@alignCast(sym));
    }
    const self = gpa.create(Wayland) catch return null;
    const display: *Proxy = @ptrCast(ptr);
    var args = [_]Arg{.{ .n = 0 }};
    const registry = fns.wl_proxy_marshal_array_constructor_versioned(display, 1, &args, fns.wl_registry_interface, 1) orelse {
        gpa.destroy(self);
        return null;
    };
    self.* = .{ .gpa = gpa, .fns = fns, .display = display, .registry = registry };
    _ = fns.wl_proxy_add_listener(registry, &registry_listener, self);
    return self;
}

pub fn deinit(self: *Wayland) void {
    self.end();
    for (&self.seats) |*s| {
        if (s.pointer) |p| self.fns.wl_proxy_destroy(p);
        if (s.seat) |p| self.fns.wl_proxy_destroy(p);
    }
    if (self.manager) |p| self.fns.wl_proxy_destroy(p);
    self.fns.wl_proxy_destroy(self.registry);
    self.gpa.destroy(self);
}

const registry_listener: extern struct {
    global: *const fn (*Wayland, *Proxy, u32, [*:0]const u8, u32) callconv(.c) void = global,
    global_remove: *const fn (*Wayland, *Proxy, u32) callconv(.c) void = globalRemoved,
} = .{};

fn global(self: *Wayland, registry: *Proxy, name: u32, interface: [*:0]const u8, version: u32) callconv(.c) void {
    const which = std.mem.span(interface);
    if (std.mem.eql(u8, which, "wl_data_device_manager")) {
        self.manager_version = @min(version, 3);
        self.manager = self.bind(registry, name, interface, self.fns.wl_data_device_manager_interface, self.manager_version);
    } else if (std.mem.eql(u8, which, "wl_seat")) {
        const s = for (&self.seats) |*s| {
            if (s.seat == null) break s;
        } else return;
        s.* = .{ .of = self, .seat = self.bind(registry, name, interface, self.fns.wl_seat_interface, @min(version, 5)) };
        if (s.seat) |p| _ = self.fns.wl_proxy_add_listener(p, &seat_listener, s);
    }
}

fn globalRemoved(_: *Wayland, _: *Proxy, _: u32) callconv(.c) void {}

fn bind(self: *Wayland, registry: *Proxy, name: u32, interface: [*:0]const u8, of: *const Interface, version: u32) ?*Proxy {
    var args = [_]Arg{ .{ .u = name }, .{ .s = interface }, .{ .u = version }, .{ .n = 0 } };
    return self.fns.wl_proxy_marshal_array_constructor_versioned(registry, 0, &args, of, version);
}

const seat_listener: extern struct {
    capabilities: *const fn (*Seat, *Proxy, u32) callconv(.c) void = capabilities,
    name: *const fn (*Seat, *Proxy, [*:0]const u8) callconv(.c) void = seatName,
} = .{};

fn capabilities(s: *Seat, seat: *Proxy, has: u32) callconv(.c) void {
    const fns = &s.of.fns;
    if (has & 1 != 0 and s.pointer == null) {
        var args = [_]Arg{.{ .n = 0 }};
        s.pointer = fns.wl_proxy_marshal_array_constructor_versioned(seat, 0, &args, fns.wl_pointer_interface, fns.wl_proxy_get_version(seat));
        if (s.pointer) |p| _ = fns.wl_proxy_add_listener(p, &pointer_listener, s);
    } else if (has & 1 == 0) if (s.pointer) |p| {
        fns.wl_proxy_destroy(p);
        s.pointer = null;
        s.surface = null;
    };
}

fn seatName(_: *Seat, _: *Proxy, _: [*:0]const u8) callconv(.c) void {}

const pointer_listener: extern struct {
    enter: *const fn (*Seat, *Proxy, u32, ?*Proxy, i32, i32) callconv(.c) void = entered,
    leave: *const fn (*Seat, *Proxy, u32, ?*Proxy) callconv(.c) void = left,
    motion: *const fn (*Seat, *Proxy, u32, i32, i32) callconv(.c) void = motion,
    button: *const fn (*Seat, *Proxy, u32, u32, u32, u32) callconv(.c) void = button,
    axis: *const fn (*Seat, *Proxy, u32, u32, i32) callconv(.c) void = axis,
    frame: *const fn (*Seat, *Proxy) callconv(.c) void = framed,
    axis_source: *const fn (*Seat, *Proxy, u32) callconv(.c) void = axisSource,
    axis_stop: *const fn (*Seat, *Proxy, u32, u32) callconv(.c) void = axisStop,
    axis_discrete: *const fn (*Seat, *Proxy, u32, i32) callconv(.c) void = axisDiscrete,
} = .{};

fn entered(s: *Seat, _: *Proxy, _: u32, surface: ?*Proxy, _: i32, _: i32) callconv(.c) void {
    s.surface = surface;
}

fn left(s: *Seat, _: *Proxy, _: u32, _: ?*Proxy) callconv(.c) void {
    s.surface = null;
}

fn motion(_: *Seat, _: *Proxy, _: u32, _: i32, _: i32) callconv(.c) void {}

fn button(s: *Seat, _: *Proxy, serial: u32, _: u32, _: u32, state: u32) callconv(.c) void {
    if (state != 1) return;
    s.serial = serial;
    s.of.pressed = s;
}

fn axis(_: *Seat, _: *Proxy, _: u32, _: u32, _: i32) callconv(.c) void {}

fn axisSource(s: *Seat, _: *Proxy, source: u32) callconv(.c) void {
    s.of.source = @fromBackingInt(source);
}

fn axisStop(s: *Seat, _: *Proxy, _: u32, _: u32) callconv(.c) void {
    s.stopped = true;
}

fn axisDiscrete(_: *Seat, _: *Proxy, _: u32, _: i32) callconv(.c) void {}

fn framed(s: *Seat, _: *Proxy) callconv(.c) void {
    if (!s.stopped) return;
    s.stopped = false;
    if (s.of.source != .finger) return;
    var e: c.SDL_Event = std.mem.zeroes(c.SDL_Event);
    e.user = .{ .type = c.SDL_EVENT_USER, .code = @import("../DragSource.zig").scroll_released };
    _ = c.SDL_PushEvent(&e);
}

pub fn touchpad(self: *const Wayland) ?bool {
    return (self.source orelse return null) != .wheel;
}

/// Hands the press under way to the system as a drag of `out`, which must last until it ends;
/// false when it cannot.
pub fn start(self: *Wayland, out: DragOut) bool {
    self.end();
    const manager = self.manager orelse return false;
    const seat = self.pressed orelse return false;
    const surface = seat.surface orelse return false;
    self.begin(manager, seat, surface, out) catch return false;
    return true;
}

fn begin(self: *Wayland, manager: *Proxy, seat: *Seat, surface: *Proxy, out: DragOut) error{ OutOfMemory, Failed }!void {
    const fns = &self.fns;
    const d = try self.gpa.create(Drag);
    errdefer self.gpa.destroy(d);
    const uri_list = try uris.list(self.gpa, out);
    errdefer self.gpa.free(uri_list);
    const text = try uris.text(self.gpa, out);
    errdefer self.gpa.free(text);
    const queue = fns.wl_display_create_queue(self.display) orelse return error.Failed;
    errdefer fns.wl_event_queue_destroy(queue);
    // What it makes is on the thread's queue from the start.
    const m = fns.wl_proxy_create_wrapper(manager) orelse return error.Failed;
    defer fns.wl_proxy_wrapper_destroy(m);
    fns.wl_proxy_set_queue(m, queue);

    var new = [_]Arg{ .{ .n = 0 }, .{ .o = seat.seat } };
    const source = fns.wl_proxy_marshal_array_constructor_versioned(m, 0, &new, fns.wl_data_source_interface, self.manager_version) orelse return error.Failed;
    errdefer self.destroy(source, 1);
    const device = fns.wl_proxy_marshal_array_constructor_versioned(m, 1, &new, fns.wl_data_device_interface, self.manager_version) orelse return error.Failed;
    d.* = .{ .of = self, .queue = queue, .source = source, .device = device, .out = out, .uri_list = uri_list, .text = text };
    _ = fns.wl_proxy_add_listener(source, &source_listener, d);
    _ = fns.wl_proxy_add_listener(device, &device_listener, d);
    if (out.files.len > 0) self.offer(source, "text/uri-list");
    for (text_types) |t| self.offer(source, t);
    // Copy: what is dragged stays where it is.
    var actions = [_]Arg{.{ .u = 1 }};
    if (self.manager_version >= 3) fns.wl_proxy_marshal_array(source, 2, &actions);
    var args = [_]Arg{ .{ .o = source }, .{ .o = surface }, .{ .o = null }, .{ .u = seat.serial } };
    fns.wl_proxy_marshal_array(device, 0, &args);
    _ = fns.wl_display_flush(self.display);
    self.drag = d;
    d.thread = std.Thread.spawn(.{}, serve, .{d}) catch {
        self.end();
        return error.Failed;
    };
}

const text_types = [_][*:0]const u8{ "text/plain;charset=utf-8", "text/plain", "UTF8_STRING" };

fn offer(self: *Wayland, source: *Proxy, mime: [*:0]const u8) void {
    var args = [_]Arg{.{ .s = mime }};
    self.fns.wl_proxy_marshal_array(source, 0, &args);
}

/// Sends a proxy's destructor and frees it.
fn destroy(self: *Wayland, proxy: *Proxy, opcode: u32) void {
    self.fns.wl_proxy_marshal_array(proxy, opcode, null);
    self.fns.wl_proxy_destroy(proxy);
}

/// Whether the drag that is out has ended: null while it has not, or there is none, else
/// whether something took it.
pub fn done(self: *Wayland) ?bool {
    const d = self.drag orelse return null;
    return if (d.over.load(.acquire)) d.taken else null;
}

/// What is dragged, once, when it was dropped on a window of this app. SDL loses files that
/// come with text: it asks for the text and reads that as their addresses.
pub fn droppedHere(self: *Wayland) ?DragOut {
    const d = self.drag orelse return null;
    return if (d.here.swap(false, .acq_rel)) d.out else null;
}

/// Ends the drag that is out, if one is; nothing is dropped.
pub fn end(self: *Wayland) void {
    const d = self.drag orelse return;
    self.drag = null;
    d.stop.store(true, .release);
    if (d.thread) |t| t.join();
    // The source first: an offer destroyed before it would seem to have been dropped.
    self.destroy(d.source, 1);
    for (d.offers.items) |o| self.destroy(o, 2);
    d.offers.deinit(self.gpa);
    if (self.manager_version >= 2) self.destroy(d.device, 2) else self.fns.wl_proxy_destroy(d.device);
    _ = self.fns.wl_display_flush(self.display);
    self.fns.wl_event_queue_destroy(d.queue);
    self.gpa.free(d.uri_list);
    self.gpa.free(d.text);
    self.gpa.destroy(d);
}

/// How often the thread looks whether the drag was called off.
const poll_ms = 50;

fn serve(d: *Drag) void {
    const fns = &d.of.fns;
    const display = d.of.display;
    while (!d.over.load(.acquire) and !d.stop.load(.acquire)) {
        if (fns.wl_display_prepare_read_queue(display, d.queue) != 0) {
            if (fns.wl_display_dispatch_queue_pending(display, d.queue) < 0) break;
            continue;
        }
        _ = fns.wl_display_flush(display);
        var fd = [_]std.c.pollfd{.{ .fd = fns.wl_display_get_fd(display), .events = std.c.POLL.IN, .revents = 0 }};
        if (std.c.poll(&fd, 1, poll_ms) > 0) {
            if (fns.wl_display_read_events(display) < 0) break;
        } else fns.wl_display_cancel_read(display);
        if (fns.wl_display_dispatch_queue_pending(display, d.queue) < 0) break;
    }
    d.over.store(true, .release);
    var e = std.mem.zeroes(c.SDL_Event);
    e.type = c.SDL_EVENT_USER;
    _ = c.SDL_PushEvent(&e);
}

const source_listener: extern struct {
    target: *const fn (*Drag, *Proxy, ?[*:0]const u8) callconv(.c) void = target,
    send: *const fn (*Drag, *Proxy, [*:0]const u8, i32) callconv(.c) void = send,
    cancelled: *const fn (*Drag, *Proxy) callconv(.c) void = cancelled,
    dnd_drop_performed: *const fn (*Drag, *Proxy) callconv(.c) void = ignored,
    dnd_finished: *const fn (*Drag, *Proxy) callconv(.c) void = finished,
    action: *const fn (*Drag, *Proxy, u32) callconv(.c) void = action,
} = .{};

fn target(_: *Drag, _: *Proxy, _: ?[*:0]const u8) callconv(.c) void {}
fn action(_: *Drag, _: *Proxy, _: u32) callconv(.c) void {}
fn ignored(_: *Drag, _: *Proxy) callconv(.c) void {}

fn send(d: *Drag, _: *Proxy, mime: [*:0]const u8, fd: i32) callconv(.c) void {
    defer _ = std.c.close(fd);
    var left_over: []const u8 = if (std.mem.eql(u8, std.mem.span(mime), "text/uri-list")) d.uri_list else d.text;
    while (left_over.len > 0) {
        const n = std.c.write(fd, left_over.ptr, left_over.len);
        if (n <= 0) return;
        left_over = left_over[@intCast(n)..];
    }
}

fn cancelled(d: *Drag, _: *Proxy) callconv(.c) void {
    d.over.store(true, .release);
}

fn finished(d: *Drag, _: *Proxy) callconv(.c) void {
    d.taken = true;
    d.over.store(true, .release);
}

const device_listener: extern struct {
    data_offer: *const fn (*Drag, *Proxy, *Proxy) callconv(.c) void = offered,
    enter: *const fn (*Drag, *Proxy, u32, ?*Proxy, i32, i32, ?*Proxy) callconv(.c) void = deviceEntered,
    leave: *const fn (*Drag, *Proxy) callconv(.c) void = ignored,
    motion: *const fn (*Drag, *Proxy, u32, i32, i32) callconv(.c) void = deviceMotion,
    drop: *const fn (*Drag, *Proxy) callconv(.c) void = deviceDropped,
    selection: *const fn (*Drag, *Proxy, ?*Proxy) callconv(.c) void = selection,
} = .{};

fn offered(d: *Drag, _: *Proxy, o: *Proxy) callconv(.c) void {
    d.offers.append(d.of.gpa, o) catch {};
}

fn deviceDropped(d: *Drag, _: *Proxy) callconv(.c) void {
    d.here.store(true, .release);
}

fn deviceEntered(_: *Drag, _: *Proxy, _: u32, _: ?*Proxy, _: i32, _: i32, _: ?*Proxy) callconv(.c) void {}
fn deviceMotion(_: *Drag, _: *Proxy, _: u32, _: i32, _: i32) callconv(.c) void {}
fn selection(_: *Drag, _: *Proxy, _: ?*Proxy) callconv(.c) void {}
