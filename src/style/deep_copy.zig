//! A copy of a value and everything it points to, for styles that must outlive the memory
//! they were built in: an element's own style, built on `render`'s stack, is kept by the
//! retained tree for later frames. SVG documents stay shared: they are parsed once, and
//! caches know them by address.

const std = @import("std");
const scene = @import("scene");

/// `v` with every slice and pointer it reaches copied into `arena`; empty slices, function
/// pointers and SVG documents are kept as they are.
pub fn copy(arena: std.mem.Allocator, v: anytype) error{OutOfMemory}!@TypeOf(v) {
    const T = @TypeOf(v);
    switch (@typeInfo(T)) {
        .optional => return if (v) |x| try copy(arena, x) else null,
        .array => {
            var out: T = v;
            for (&out) |*x| x.* = try copy(arena, x.*);
            return out;
        },
        .pointer => |p| switch (p.size) {
            .one => {
                if (p.child == scene.Svg) return v;
                switch (@typeInfo(p.child)) {
                    .@"fn", .@"opaque" => return v,
                    else => {},
                }
                const out = try arena.create(p.child);
                out.* = try copy(arena, v.*);
                return out;
            },
            .slice => {
                if (v.len == 0) return v;
                const out = try arena.alloc(p.child, v.len);
                for (out, v) |*o, x| o.* = try copy(arena, x);
                return out;
            },
            .many, .c => return v,
        },
        .@"struct" => |s| {
            if (s.layout == .@"packed" or !needsCopy(T)) return v;
            var out: T = v;
            inline for (s.field_names) |name| @field(out, name) = try copy(arena, @field(v, name));
            return out;
        },
        .@"union" => |u| {
            if (u.tag_type == null or !needsCopy(T)) return v;
            switch (v) {
                inline else => |x, tag| return @unionInit(T, @tagName(tag), try copy(arena, x)),
            }
        },
        else => return v,
    }
}

/// Whether a value of `T` can point anywhere: types with no pointers are copied as they are.
fn needsCopy(comptime T: type) bool {
    @setEvalBranchQuota(100_000);
    return comptime reaches(T, &.{});
}

fn reaches(comptime T: type, comptime seen: []const type) bool {
    for (seen) |s| if (s == T) return false;
    const next = seen ++ .{T};
    return switch (@typeInfo(T)) {
        .pointer => |p| switch (p.size) {
            .one => p.child != scene.Svg and switch (@typeInfo(p.child)) {
                .@"fn", .@"opaque" => false,
                else => true,
            },
            .slice => true,
            .many, .c => false,
        },
        .optional => |o| reaches(o.child, next),
        .array => |a| reaches(a.child, next),
        .@"struct" => |s| blk: {
            if (s.layout == .@"packed") break :blk false;
            for (s.field_types) |F| if (reaches(F, next)) break :blk true;
            break :blk false;
        },
        .@"union" => |u| blk: {
            for (u.field_types) |F| if (reaches(F, next)) break :blk true;
            break :blk false;
        },
        else => false,
    };
}

test "a style built on the stack survives the stack: everything it points to is copied" {
    const Style = @import("Style.zig");
    const values = @import("values.zig");
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    var paints = [_]values.Paint{.color(.hex("#123456"))};
    var hover: Style = .{ .opacity = 0.5 };
    var frames = [_]Style.Keyframe{ .{ .at = 0, .style = .{ .opacity = 0 } }, .{ .at = 1, .style = .{ .opacity = 1 } } };
    var anims = [_]Style.Animation{.{ .keyframes = &frames, .ms = 100 }};
    const s: Style = .{ .background = .{ .layers = &paints }, .hover = &hover, .animation = &anims, .name = "card" };
    const c = try copy(arena.allocator(), s);
    try std.testing.expect(c.background.?.layers.ptr != s.background.?.layers.ptr);
    try std.testing.expect(c.hover.? != s.hover.?);
    try std.testing.expect(c.animation.?[0].keyframes.ptr != frames[0..].ptr);
    try std.testing.expectEqual(@import("deep_hash.zig").of(s), @import("deep_hash.zig").of(c));
    // The stack changing leaves the copy as it was.
    paints[0] = .color(.hex("#000000"));
    hover.opacity = 1;
    frames[1].style.opacity = 0.2;
    try std.testing.expect(@import("deep_hash.zig").of(s) != @import("deep_hash.zig").of(c));
    try std.testing.expectEqual(@as(?f32, 0.5), c.hover.?.opacity);
    try std.testing.expectEqual(@as(?f32, 1), c.animation.?[0].keyframes[1].style.opacity);
}

test "pointers to plain structs are copied out of the caller's stack" {
    const Plain = struct { x: u32, y: f32 };
    const Holder = struct { ptr: *const Plain };
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();

    var local: Plain = .{ .x = 7, .y = 2.5 };
    const copied = try copy(arena.allocator(), Holder{ .ptr = &local });
    try std.testing.expect(copied.ptr != &local);
    local = .{ .x = 99, .y = 9.0 };
    try std.testing.expectEqual(Plain{ .x = 7, .y = 2.5 }, copied.ptr.*);
}
