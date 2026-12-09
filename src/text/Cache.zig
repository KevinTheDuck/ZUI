//! Layouts kept while used in the last two frames, keyed by text, style and options, so a
//! static screen re-renders without shaping.

const std = @import("std");
const Fonts = @import("Fonts.zig");
const Layout = @import("Layout.zig");

const Cache = @This();

entries: std.AutoHashMapUnmanaged(u64, Entry) = .empty,
frame: u64 = 0,

const Entry = struct {
    layout: *Layout,
    used: u64,
};

pub fn deinit(self: *Cache, gpa: std.mem.Allocator) void {
    var it = self.entries.valueIterator();
    while (it.next()) |e| destroy(gpa, e.layout);
    self.entries.deinit(gpa);
}

fn destroy(gpa: std.mem.Allocator, layout: *Layout) void {
    layout.deinit(gpa);
    gpa.destroy(layout);
}

/// The layout of `text`, built on a miss. Valid until the second `endFrame` without using it.
pub fn get(self: *Cache, gpa: std.mem.Allocator, fonts: *Fonts, text: []const u8, style: Layout.Style, opts: Layout.Options) !*const Layout {
    var h = std.hash.Wyhash.init(0x7e47);
    h.update(text);
    h.update(std.mem.asBytes(&[_]f32{ style.size, style.line_height orelse -1, style.letter_spacing, opts.width orelse -1, opts.scale }));
    h.update(std.mem.asBytes(&[_]u32{ @backingInt(style.font), @backingInt(style.white_space), opts.max_lines, @intFromBool(opts.ellipsis) }));
    const gop = try self.entries.getOrPut(gpa, h.final());
    if (gop.found_existing) {
        gop.value_ptr.used = self.frame;
        return gop.value_ptr.layout;
    }
    errdefer self.entries.removeByPtr(gop.key_ptr);
    const layout = try gpa.create(Layout);
    layout.* = .{};
    errdefer destroy(gpa, layout);
    try layout.build(gpa, fonts, text, style, opts);
    gop.value_ptr.* = .{ .layout = layout, .used = self.frame };
    return layout;
}

/// Drops layouts not used this frame or the last.
pub fn endFrame(self: *Cache, gpa: std.mem.Allocator) void {
    var it = self.entries.iterator();
    while (it.next()) |e| {
        if (e.value_ptr.used + 1 < self.frame) {
            destroy(gpa, e.value_ptr.layout);
            self.entries.removeByPtr(e.key_ptr);
        }
    }
    self.frame += 1;
}

test "layouts survive one unused frame and then go" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const font = try fonts.font(try fonts.addFamily("Outfit", @import("bundled_fonts").outfit), 400);
    var cache: Cache = .{};
    defer cache.deinit(gpa);
    const a = try cache.get(gpa, &fonts, "hello", .{ .font = font }, .{});
    try std.testing.expectEqual(a, try cache.get(gpa, &fonts, "hello", .{ .font = font }, .{}));
    cache.endFrame(gpa);
    cache.endFrame(gpa);
    try std.testing.expectEqual(@as(u32, 1), cache.entries.count());
    cache.endFrame(gpa);
    try std.testing.expectEqual(@as(u32, 0), cache.entries.count());
}
