//! Mouse and keyboard input sent to the focused window through the system.

const std = @import("std");
const builtin = @import("builtin");

pub const System = enum { macos, windows, x11, wayland };

pub const Input = union(System) {
    macos: Backend(.macos),
    windows: Backend(.windows),
    x11: Backend(.x11),
    wayland: Backend(.wayland),

    /// In logical pixels from the top left of the window's content.
    pub const Point = struct {
        x: f32,
        y: f32,
        /// The height of the content.
        height: f32,
        scale: f32,
    };

    pub const Key = enum { a, c, i, u, v, z, down, enter };

    pub const Hold = enum {
        plain,
        /// Command on macOS, Ctrl elsewhere.
        shortcut,
    };

    pub fn init(gpa: std.mem.Allocator, io: std.Io, environ: *const std.process.Environ.Map) !Input {
        const kind: System = switch (builtin.os.tag) {
            .macos => .macos,
            .windows => .windows,
            else => if (std.mem.eql(u8, environ.get("SDL_VIDEODRIVER") orelse "wayland", "x11")) .x11 else .wayland,
        };
        switch (kind) {
            inline else => |k| {
                if (Backend(k) == void) unreachable;
                return @unionInit(Input, @tagName(k), try Backend(k).init(gpa, io, environ));
            },
        }
    }

    pub fn deinit(self: *Input) void {
        switch (self.*) {
            inline else => |*b| if (@TypeOf(b.*) != void) b.deinit(),
        }
    }

    pub fn system(self: *const Input) System {
        return self.*;
    }

    /// Whether input goes to a window of this process, as far as the system tells.
    pub fn focused(self: *Input) bool {
        switch (self.*) {
            inline else => |*b| return if (@TypeOf(b.*) != void) b.focused() else unreachable,
        }
    }

    pub fn click(self: *Input, at: Point) !void {
        switch (self.*) {
            inline else => |*b| if (@TypeOf(b.*) != void) try b.click(at) else unreachable,
        }
    }

    /// Presses the primary button and keeps it down.
    pub fn pressDown(self: *Input, at: Point) !void {
        switch (self.*) {
            inline else => |*b| if (@TypeOf(b.*) != void) try b.pressDown(at) else unreachable,
        }
    }

    pub fn release(self: *Input) !void {
        switch (self.*) {
            inline else => |*b| if (@TypeOf(b.*) != void) try b.release() else unreachable,
        }
    }

    /// Moves the mouse sideways from where the pointer is, in the system's units.
    pub fn moveBy(self: *Input, dx: i32) !void {
        switch (self.*) {
            inline else => |*b| if (@TypeOf(b.*) != void) try b.moveBy(dx) else unreachable,
        }
    }

    pub fn wheelDown(self: *Input, at: Point) !void {
        switch (self.*) {
            inline else => |*b| if (@TypeOf(b.*) != void) try b.wheelDown(at) else unreachable,
        }
    }

    pub fn press(self: *Input, key: Key, hold: Hold) !void {
        switch (self.*) {
            inline else => |*b| if (@TypeOf(b.*) != void) try b.press(key, hold) else unreachable,
        }
    }
};

fn Backend(comptime s: System) type {
    const os: std.Target.Os.Tag = switch (s) {
        .macos => .macos,
        .windows => .windows,
        .x11, .wayland => .linux,
    };
    if (builtin.os.tag != os) return void;
    return switch (s) {
        .macos => @import("macos.zig"),
        .windows => @import("windows.zig"),
        .x11 => @import("x11.zig"),
        .wayland => @import("wayland.zig"),
    };
}
