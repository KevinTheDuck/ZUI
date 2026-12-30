//! Input through the virtual pointer of wlroots compositors and `wtype`. Wayland does not tell where a
//! window is: `run.mjs` places it at the top left of a screen of `screen_size`.

const std = @import("std");
const Input = @import("input.zig").Input;

const Wayland = @This();

const screen_size: [2]u32 = .{ 1280, 800 };

gpa: std.mem.Allocator,
io: std.Io,
stream: std.Io.net.Stream,
time: u32 = 0,

/// Ids of the objects on the connection. The first is the protocol's.
const display = 1;
const registry = 2;
const listed = 3;
const manager = 4;
const pointer = 5;

const manager_name = "zwlr_virtual_pointer_manager_v1";

pub fn init(gpa: std.mem.Allocator, io: std.Io, environ: *const std.process.Environ.Map) !Wayland {
    const path = try std.fs.path.join(gpa, &.{ environ.get("XDG_RUNTIME_DIR") orelse return error.NoDisplay, environ.get("WAYLAND_DISPLAY") orelse return error.NoDisplay });
    defer gpa.free(path);
    const address: std.Io.net.UnixAddress = try .init(path);
    var self: Wayland = .{ .gpa = gpa, .io = io, .stream = try address.connect(io) };
    errdefer self.deinit();
    const get_registry = 1;
    const sync = 0;
    try self.send(display, get_registry, &.{registry});
    try self.send(display, sync, &.{listed});
    try self.bind(try self.findManager());
    const create_virtual_pointer = 0;
    const default_seat = 0;
    try self.send(manager, create_virtual_pointer, &.{ default_seat, pointer });
    return self;
}

pub fn deinit(self: *Wayland) void {
    self.stream.close(self.io);
}

/// The compositor's number for the pointer manager.
fn findManager(self: *Wayland) !u32 {
    var buf: [4096]u8 = undefined;
    var reader = self.stream.reader(self.io, &buf);
    const r = &reader.interface;
    var found: ?u32 = null;
    while (true) {
        const object = try r.takeInt(u32, .native);
        const head = try r.takeInt(u32, .native);
        const body = try r.take((head >> 16) - 8);
        if (object == display and head & 0xffff == 0) return error.Protocol;
        if (object == listed) return found orelse error.NoVirtualPointer;
        if (object != registry or body.len < 8) continue;
        const len = std.mem.readInt(u32, body[4..8], .native);
        if (len > 0 and std.mem.eql(u8, body[8..][0 .. len - 1], manager_name)) found = std.mem.readInt(u32, body[0..4], .native);
    }
}

fn bind(self: *Wayland, name: u32) !void {
    const len = manager_name.len + 1;
    var text: [std.mem.alignForward(usize, len, 4) / 4]u32 = @splat(0);
    @memcpy(std.mem.sliceAsBytes(&text)[0..manager_name.len], manager_name);
    const version = 1;
    try self.send(registry, 0, &(.{ name, @as(u32, len) } ++ text ++ .{ version, manager }));
}

fn send(self: *Wayland, object: u32, request: u32, args: []const u32) !void {
    var buf: [256]u8 = undefined;
    var writer = self.stream.writer(self.io, &buf);
    const w = &writer.interface;
    try w.writeInt(u32, object, .native);
    try w.writeInt(u32, @intCast((8 + args.len * 4) << 16 | request), .native);
    try w.writeAll(std.mem.sliceAsBytes(args));
    try w.flush();
}

/// The system does not tell; input sent without the focus has no effect.
pub fn focused(_: *Wayland) bool {
    return true;
}

fn move(self: *Wayland, to: Input.Point) !void {
    const motion_absolute = 1;
    self.time += 1;
    try self.send(pointer, motion_absolute, &.{ self.time, @intFromFloat(to.x), @intFromFloat(to.y), screen_size[0], screen_size[1] });
    try self.frame();
}

fn frame(self: *Wayland) !void {
    try self.send(pointer, 4, &.{});
}

fn button(self: *Wayland, down: bool) !void {
    const request = 2;
    const left = 0x110;
    self.time += 1;
    try self.send(pointer, request, &.{ self.time, left, @intFromBool(down) });
    try self.frame();
}

pub fn click(self: *Wayland, at: Input.Point) !void {
    try self.pressDown(at);
    try self.release();
}

pub fn pressDown(self: *Wayland, at: Input.Point) !void {
    try self.move(at);
    try self.button(true);
}

pub fn release(self: *Wayland) !void {
    try self.button(false);
}

pub fn moveBy(self: *Wayland, dx: i32) !void {
    const motion = 0;
    // The protocol's numbers have 8 bits for fractions.
    self.time += 1;
    try self.send(pointer, motion, &.{ self.time, @bitCast(dx << 8), 0 });
    try self.frame();
}

pub fn wheelDown(self: *Wayland, at: Input.Point) !void {
    const axis_source = 5;
    const axis_discrete = 7;
    const wheel = 0;
    const vertical = 0;
    const distance = 15 << 8;
    try self.move(at);
    self.time += 1;
    try self.send(pointer, axis_source, &.{wheel});
    try self.send(pointer, axis_discrete, &.{ self.time, vertical, distance, 1 });
    try self.frame();
}

pub fn press(self: *Wayland, key: Input.Key, hold: Input.Hold) !void {
    const name = switch (key) {
        .down => "Down",
        .enter => "Return",
        else => @tagName(key),
    };
    const result = try std.process.run(self.gpa, self.io, .{ .argv = switch (hold) {
        .plain => &.{ "wtype", "-k", name },
        .shortcut => &.{ "wtype", "-M", "ctrl", "-k", name, "-m", "ctrl" },
    } });
    defer self.gpa.free(result.stdout);
    defer self.gpa.free(result.stderr);
    if (result.term != .exited or result.term.exited != 0) return error.KeyNotSent;
}
