//! Tracy zones and frame marks, compiled away unless built with `-Dtracy=true`:
//! `const z = trace.zone(@src(), "layout"); defer z.end();`

const std = @import("std");
const options = @import("trace_options");

pub const enabled = options.tracy;

const SourceLocation = extern struct {
    name: ?[*:0]const u8,
    function: [*:0]const u8,
    file: [*:0]const u8,
    line: u32,
    color: u32,
};

const Ctx = extern struct { id: u32, active: i32 };

extern fn ___tracy_emit_zone_begin(srcloc: *const SourceLocation, active: i32) Ctx;
extern fn ___tracy_emit_zone_end(ctx: Ctx) void;
extern fn ___tracy_emit_frame_mark(name: ?[*:0]const u8) void;
extern fn ___tracy_emit_logString(severity: i8, color: i32, callstack: i32, size: usize, txt: [*]const u8) void;

pub const Zone = struct {
    ctx: if (enabled) Ctx else void,

    pub fn end(z: Zone) void {
        if (enabled) ___tracy_emit_zone_end(z.ctx);
    }
};

pub inline fn zone(comptime src: std.lang.SourceLocation, comptime name: [:0]const u8) Zone {
    if (!enabled) return .{ .ctx = {} };
    const loc = struct {
        const data: SourceLocation = .{ .name = name, .function = src.fn_name, .file = src.file, .line = src.line, .color = 0 };
    };
    return .{ .ctx = ___tracy_emit_zone_begin(&loc.data, 1) };
}

/// Ends a frame in Tracy's timeline.
pub fn frame() void {
    if (enabled) ___tracy_emit_frame_mark(null);
}

/// `TracyMessageSeverityInfo`.
const info: i8 = 2;

/// Marks a moment in Tracy's timeline with `text`, such as what an app just did.
pub fn message(text: []const u8) void {
    if (enabled) ___tracy_emit_logString(info, 0, 0, text.len, text.ptr);
}

test "zones cost nothing without Tracy" {
    const z = zone(@src(), "test");
    z.end();
    frame();
    message("test");
    if (!enabled) try std.testing.expectEqual(@as(usize, 0), @sizeOf(Zone));
}
