//! Raster images: decoded from JPEG, PNG, GIF (its first frame), BMP or TGA with stb_image,
//! kept premultiplied at the sizes they draw at, each half the last. A box drawn small takes
//! a small copy, which keeps it sharp where a GPU shrinking it many times would alias.

const std = @import("std");
const core = @import("core");

/// The most an atlas tile holds on a side; a larger image keeps a copy fitted to it.
pub const max_tile = 1022;
/// Copies stop halving at this size.
const min_level = 16;

/// One size of an image: premultiplied RGBA8.
pub const Level = struct {
    width: u32,
    height: u32,
    pixels: []u8,
};

pub const Image = struct {
    /// Its own size in pixels, which a box with no size of its own takes in logical pixels.
    width: u32,
    height: u32,
    /// The copies it draws from, largest first; none larger than `max_tile` on a side.
    levels: []Level,
    /// Names its atlas tiles.
    id: u64,

    var next_id = std.atomic.Value(u64).init(1);

    pub const DecodeError = error{ OutOfMemory, InvalidImage };

    /// Decodes an encoded image.
    pub fn decode(gpa: std.mem.Allocator, bytes: []const u8) DecodeError!*Image {
        if (bytes.len == 0 or bytes.len > std.math.maxInt(c_int)) return error.InvalidImage;
        var w: c_int = 0;
        var h: c_int = 0;
        var comp: c_int = 0;
        const raw = stbi_load_from_memory(bytes.ptr, @intCast(bytes.len), &w, &h, &comp, 4) orelse return error.InvalidImage;
        defer stbi_image_free(raw);
        if (w <= 0 or h <= 0) return error.InvalidImage;
        const n: usize = @as(usize, @intCast(w)) * @as(usize, @intCast(h)) * 4;
        return fromRgba(gpa, @intCast(w), @intCast(h), raw[0..n], .straight);
    }

    pub const Alpha = enum { straight, premultiplied };

    /// An image from RGBA8 pixels, row by row; copied.
    pub fn fromRgba(gpa: std.mem.Allocator, width: u32, height: u32, rgba: []const u8, alpha: Alpha) error{OutOfMemory}!*Image {
        std.debug.assert(rgba.len == @as(usize, width) * height * 4);
        var levels: std.ArrayList(Level) = .empty;
        errdefer {
            for (levels.items) |l| gpa.free(l.pixels);
            levels.deinit(gpa);
        }
        const top = fit(width, height, max_tile);
        var px = try gpa.alloc(u8, rgba.len);
        @memcpy(px, rgba);
        if (alpha == .straight) premultiply(px);
        if (top[0] != width or top[1] != height) {
            const full = px;
            defer gpa.free(full);
            px = try shrink(gpa, full, width, height, top[0], top[1]);
        }
        try levels.append(gpa, .{ .width = top[0], .height = top[1], .pixels = px });
        while (true) {
            const last = levels.items[levels.items.len - 1];
            if (@max(last.width, last.height) <= min_level or @min(last.width, last.height) <= 1) break;
            const w = @max(1, last.width / 2);
            const h = @max(1, last.height / 2);
            try levels.ensureUnusedCapacity(gpa, 1);
            levels.appendAssumeCapacity(.{ .width = w, .height = h, .pixels = try shrink(gpa, last.pixels, last.width, last.height, w, h) });
        }
        const self = try gpa.create(Image);
        self.* = .{ .width = width, .height = height, .levels = try levels.toOwnedSlice(gpa), .id = next_id.fetchAdd(1, .monotonic) };
        return self;
    }

    pub fn destroy(self: *Image, gpa: std.mem.Allocator) void {
        for (self.levels) |l| gpa.free(l.pixels);
        gpa.free(self.levels);
        gpa.destroy(self);
    }

    /// The smallest copy at least `w` × `h` device pixels, or the largest there is.
    pub fn levelFor(self: *const Image, w: f32, h: f32) usize {
        var i = self.levels.len - 1;
        while (i > 0) : (i -= 1) {
            const l = self.levels[i];
            if (@as(f32, @floatFromInt(l.width)) >= w and @as(f32, @floatFromInt(l.height)) >= h) return i;
        }
        return 0;
    }

    /// Its atlas key for copy `level`.
    pub fn tileId(self: *const Image, level: usize) u64 {
        return std.hash.Wyhash.hash(0x696d616765, std.mem.asBytes(&[2]u64{ self.id, level }));
    }

    /// The memory its copies take.
    pub fn memory(self: *const Image) usize {
        var n: usize = 0;
        for (self.levels) |l| n += l.pixels.len;
        return n;
    }
};

/// Where an image comes from.
pub const Source = union(enum) {
    /// A file, read and decoded on a thread.
    path: []const u8,
    /// An encoded image the app keeps alive while it shows, as `@embedFile` gives one;
    /// decoded on a thread.
    bytes: []const u8,
    /// One the app decoded or made, which it keeps alive while it shows.
    image: *const Image,

    /// Names it in the app's images: a file by its path, bytes and images by where they are.
    pub fn key(self: Source) u64 {
        return switch (self) {
            .path => |p| std.hash.Wyhash.hash(1, p),
            .bytes => |b| std.hash.Wyhash.hash(2, std.mem.asBytes(&[2]usize{ @intFromPtr(b.ptr), b.len })),
            .image => |i| std.hash.Wyhash.hash(3, std.mem.asBytes(&@intFromPtr(i))),
        };
    }
};

/// An image as the app has it: loading, ready or failed. It stays where it is while the app
/// runs, so a box may point at it across frames.
pub const Entry = struct {
    state: State = .loading,
    image: ?*const Image = null,
    /// Why it failed: a file error's or `InvalidImage`.
    failure: ?anyerror = null,

    pub const State = enum { loading, ready, failed };

    /// Its own size in logical pixels, once it is ready.
    pub fn size(self: *const Entry) ?[2]f32 {
        const im = self.image orelse return null;
        if (self.state != .ready) return null;
        return .{ @floatFromInt(im.width), @floatFromInt(im.height) };
    }
};

/// `w` × `h` scaled down, keeping its aspect, to at most `most` on a side.
fn fit(w: u32, h: u32, most: u32) [2]u32 {
    if (w <= most and h <= most) return .{ w, h };
    const k = @as(f64, @floatFromInt(most)) / @as(f64, @floatFromInt(@max(w, h)));
    return .{
        @max(1, @as(u32, @intFromFloat(@round(@as(f64, @floatFromInt(w)) * k)))),
        @max(1, @as(u32, @intFromFloat(@round(@as(f64, @floatFromInt(h)) * k)))),
    };
}

fn premultiply(px: []u8) void {
    var i: usize = 0;
    while (i < px.len) : (i += 4) {
        const a: u32 = px[i + 3];
        if (a == 255) continue;
        inline for (0..3) |c| px[i + c] = @intCast((@as(u32, px[i + c]) * a + 127) / 255);
    }
}

/// `src`, `sw` × `sh`, shrunk to `dw` × `dh` by averaging the area each pixel covers: across,
/// then down.
fn shrink(gpa: std.mem.Allocator, src: []const u8, sw: u32, sh: u32, dw: u32, dh: u32) error{OutOfMemory}![]u8 {
    const across = try gpa.alloc(f32, @as(usize, dw) * sh * 4);
    defer gpa.free(across);
    @memset(across, 0);
    const kx = @as(f32, @floatFromInt(sw)) / @as(f32, @floatFromInt(dw));
    for (0..dw) |x| {
        const x0 = @as(f32, @floatFromInt(x)) * kx;
        const x1 = x0 + kx;
        var j: usize = @intFromFloat(@floor(x0));
        while (j < sw and @as(f32, @floatFromInt(j)) < x1) : (j += 1) {
            const fj: f32 = @floatFromInt(j);
            const wgt = (@min(x1, fj + 1) - @max(x0, fj)) / kx;
            if (wgt <= 0) continue;
            for (0..sh) |y| {
                const s = (y * sw + j) * 4;
                const d = (y * dw + x) * 4;
                inline for (0..4) |c| across[d + c] += @as(f32, @floatFromInt(src[s + c])) * wgt;
            }
        }
    }
    const out = try gpa.alloc(u8, @as(usize, dw) * dh * 4);
    errdefer gpa.free(out);
    const ky = @as(f32, @floatFromInt(sh)) / @as(f32, @floatFromInt(dh));
    const acc = try gpa.alloc(f32, @as(usize, dw) * 4);
    defer gpa.free(acc);
    for (0..dh) |y| {
        @memset(acc, 0);
        const y0 = @as(f32, @floatFromInt(y)) * ky;
        const y1 = y0 + ky;
        var j: usize = @intFromFloat(@floor(y0));
        while (j < sh and @as(f32, @floatFromInt(j)) < y1) : (j += 1) {
            const fj: f32 = @floatFromInt(j);
            const wgt = (@min(y1, fj + 1) - @max(y0, fj)) / ky;
            if (wgt <= 0) continue;
            const row = across[j * dw * 4 ..][0 .. dw * 4];
            for (acc, row) |*a, r| a.* += r * wgt;
        }
        for (acc, 0..) |a, i| out[y * dw * 4 + i] = @intFromFloat(std.math.clamp(@round(a), 0, 255));
    }
    return out;
}

extern fn stbi_load_from_memory(buffer: [*]const u8, len: c_int, x: *c_int, y: *c_int, comp: *c_int, req_comp: c_int) ?[*]u8;
extern fn stbi_image_free(retval_from_stbi_load: ?*anyopaque) void;

const testing = std.testing;

test "a PNG decodes to premultiplied pixels" {
    const rgba = [_]u8{ 255, 0, 0, 255, 0, 255, 0, 128, 0, 0, 255, 0, 255, 255, 255, 255 };
    var buf: std.Io.Writer.Allocating = .init(testing.allocator);
    defer buf.deinit();
    try core.png.writeRgba(&buf.writer, 2, 2, &rgba);
    const im = try Image.decode(testing.allocator, buf.written());
    defer im.destroy(testing.allocator);
    try testing.expectEqual(@as(u32, 2), im.width);
    try testing.expectEqual(@as(usize, 1), im.levels.len);
    try testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255, 0, 128, 0, 128, 0, 0, 0, 0, 255, 255, 255, 255 }, im.levels[0].pixels);
    try testing.expectError(error.InvalidImage, Image.decode(testing.allocator, "not an image"));
}

test "copies halve from one that fits a tile, and a box takes the least that covers it" {
    const w = 3000;
    const h = 40;
    const px = try testing.allocator.alloc(u8, w * h * 4);
    defer testing.allocator.free(px);
    // Columns alternate black and white: any copy averages them to grey.
    for (0..h) |y| for (0..w) |x| {
        const v: u8 = if (x % 2 == 0) 0 else 255;
        @memcpy(px[(y * w + x) * 4 ..][0..4], &[4]u8{ v, v, v, 255 });
    };
    const im = try Image.fromRgba(testing.allocator, w, h, px, .straight);
    defer im.destroy(testing.allocator);
    try testing.expectEqual(@as(u32, 3000), im.width);
    try testing.expectEqual(@as(u32, max_tile), im.levels[0].width);
    try testing.expectEqual(@as(u32, 14), im.levels[0].height);
    try testing.expectEqual(@as(u32, 511), im.levels[1].width);
    try testing.expectApproxEqAbs(@as(f32, 128), @as(f32, @floatFromInt(im.levels[2].pixels[400])), 2);
    try testing.expectEqual(@as(u8, 255), im.levels[2].pixels[403]);
    try testing.expectEqual(@as(usize, 2), im.levelFor(200, 3));
    try testing.expectEqual(@as(usize, 0), im.levelFor(2000, 3));
    try testing.expectEqual(@as(usize, 1), im.levelFor(300, 7));
}

test "an area shrink keeps an even color and averages edges by how much they cover" {
    // 3 pixels to 2: the middle one is split between them.
    const src = [_]u8{ 0, 0, 0, 255, 90, 90, 90, 255, 180, 180, 180, 255 };
    const out = try shrink(testing.allocator, &src, 3, 1, 2, 1);
    defer testing.allocator.free(out);
    try testing.expectEqualSlices(u8, &.{ 30, 30, 30, 255, 150, 150, 150, 255 }, out);
}
