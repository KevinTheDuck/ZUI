//! Raster images: decoded from JPEG, PNG, GIF, BMP or TGA with stb_image and WebP with
//! libwebp (GIF and WebP animated too),
//! kept premultiplied at the sizes they draw at, each half the last. A box drawn small takes
//! a small copy, which keeps it sharp where a GPU shrinking it many times would alias. An
//! animation keeps its frames at their own size only, as copies of each would cost too much.

const std = @import("std");
const core = @import("core");

/// The most a copy is on a side: the largest texture every GPU takes, less the border an atlas
/// keeps around it. A larger image keeps one fitted to it.
pub const max_size = 4096 - 2;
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
    /// The copies it draws from, largest first; none larger than `max_size` on a side. An
    /// animation's one is its first frame.
    levels: []Level,
    /// An animation's frames, at its own size; empty for a still image.
    frames: []Frame = &.{},
    /// How many times its frames play before it rests on the last; 0 is on and on.
    plays: u32 = 0,
    /// Names its atlas tiles.
    id: u64,

    var next_id = std.atomic.Value(u64).init(1);

    pub const Frame = struct {
        /// Premultiplied RGBA8.
        pixels: []u8,
        /// How long it shows.
        ms: u32,
    };

    pub const DecodeError = error{ OutOfMemory, InvalidImage };

    /// Decodes an encoded image, turned upright as a JPEG's EXIF orientation says.
    pub fn decode(gpa: std.mem.Allocator, bytes: []const u8) DecodeError!*Image {
        if (bytes.len == 0 or bytes.len > std.math.maxInt(c_int)) return error.InvalidImage;
        if (bytes.len > 6 and std.mem.eql(u8, bytes[0..4], "GIF8")) if (try decodeGif(gpa, bytes)) |im| return im;
        if (bytes.len > 12 and std.mem.eql(u8, bytes[0..4], "RIFF") and std.mem.eql(u8, bytes[8..12], "WEBP")) return decodeWebp(gpa, bytes);
        var w: c_int = 0;
        var h: c_int = 0;
        var comp: c_int = 0;
        const raw = stbi_load_from_memory(bytes.ptr, @intCast(bytes.len), &w, &h, &comp, 4) orelse return error.InvalidImage;
        defer stbi_image_free(raw);
        if (w <= 0 or h <= 0) return error.InvalidImage;
        const n: usize = @as(usize, @intCast(w)) * @as(usize, @intCast(h)) * 4;
        const o = orientation(bytes);
        if (o <= 1) return fromRgba(gpa, @intCast(w), @intCast(h), raw[0..n], .straight);
        const turned = try gpa.alloc(u8, n);
        defer gpa.free(turned);
        const size = orient(raw[0..n], @intCast(w), @intCast(h), o, turned);
        return fromRgba(gpa, size[0], size[1], turned, .straight);
    }

    pub const Alpha = enum { straight, premultiplied };

    /// An image from RGBA8 pixels, row by row; copied. `InvalidImage` when `rgba` is not
    /// `width` × `height` of them, or there are none.
    pub fn fromRgba(gpa: std.mem.Allocator, width: u32, height: u32, rgba: []const u8, alpha: Alpha) DecodeError!*Image {
        const n = std.math.mul(u64, @as(u64, width) * height, 4) catch return error.InvalidImage;
        if (n == 0 or n != rgba.len) return error.InvalidImage;
        var levels: std.ArrayList(Level) = .empty;
        errdefer {
            for (levels.items) |l| gpa.free(l.pixels);
            levels.deinit(gpa);
        }
        const top = fit(width, height, max_size);
        var px = try gpa.alloc(u8, rgba.len);
        @memcpy(px, rgba);
        if (alpha == .straight) premultiply(px);
        if (top[0] != width or top[1] != height) {
            const full = px;
            defer gpa.free(full);
            px = try shrink(gpa, full, width, height, top[0], top[1]);
        }
        levels.append(gpa, .{ .width = top[0], .height = top[1], .pixels = px }) catch |err| {
            gpa.free(px);
            return err;
        };
        while (true) {
            const last = levels.items[levels.items.len - 1];
            if (@max(last.width, last.height) <= min_level or @min(last.width, last.height) <= 1) break;
            const w = @max(1, last.width / 2);
            const h = @max(1, last.height / 2);
            try levels.ensureUnusedCapacity(gpa, 1);
            levels.appendAssumeCapacity(.{ .width = w, .height = h, .pixels = try shrink(gpa, last.pixels, last.width, last.height, w, h) });
        }
        const self = try gpa.create(Image);
        errdefer gpa.destroy(self);
        self.* = .{ .width = width, .height = height, .levels = try levels.toOwnedSlice(gpa), .id = next_id.fetchAdd(1, .monotonic) };
        return self;
    }

    /// The most memory an animation's frames take together; past it only its first shows.
    const max_animation = 512 << 20;

    /// The frames a GIF has, its size and how often it plays, from its blocks alone; null for
    /// no GIF.
    fn gifFrames(bytes: []const u8) ?struct { w: u16, h: u16, count: usize, plays: u32 } {
        if (bytes.len < 13) return null;
        const w = std.mem.readInt(u16, bytes[6..8], .little);
        const h = std.mem.readInt(u16, bytes[8..10], .little);
        var i: usize = 13 + colorTable(bytes[10]);
        var count: usize = 0;
        // Once, unless the Netscape block says how many times more; 0 there is on and on.
        var plays: u32 = 1;
        const netscape = "\x21\xff\x0bNETSCAPE2.0\x03\x01";
        while (i < bytes.len) {
            switch (bytes[i]) {
                0x21 => {
                    if (std.mem.startsWith(u8, bytes[i..], netscape) and bytes.len - i >= netscape.len + 2) {
                        const more = std.mem.readInt(u16, bytes[i + netscape.len ..][0..2], .little);
                        plays = if (more == 0) 0 else @as(u32, more) + 1;
                    }
                    i += 2;
                },
                0x2C => {
                    if (i + 9 >= bytes.len) break;
                    count += 1;
                    i += 11 + colorTable(bytes[i + 9]);
                },
                else => break,
            }
            // Its data, in blocks that say how long they are, until an empty one.
            while (i < bytes.len and bytes[i] != 0) i += @as(usize, bytes[i]) + 1;
            i += 1;
        }
        return .{ .w = w, .h = h, .count = count, .plays = plays };
    }

    fn colorTable(flags: u8) usize {
        return if (flags & 0x80 != 0) @as(usize, 3) << @intCast((flags & 7) + 1) else 0;
    }

    /// An animated GIF; null for one of a single frame, or too large to keep each of.
    fn decodeGif(gpa: std.mem.Allocator, bytes: []const u8) DecodeError!?*Image {
        const g = gifFrames(bytes) orelse return null;
        if (g.count <= 1 or g.w > max_size or g.h > max_size or @as(u64, g.w) * g.h * 4 * g.count > max_animation) return null;
        var delays: ?[*]c_int = null;
        var w: c_int = 0;
        var h: c_int = 0;
        var z: c_int = 0;
        var comp: c_int = 0;
        const raw = stbi_load_gif_from_memory(bytes.ptr, @intCast(bytes.len), &delays, &w, &h, &z, &comp, 4) orelse return error.InvalidImage;
        defer stbi_image_free(raw);
        defer if (delays) |d| stbi_image_free(d);
        if (w <= 0 or h <= 0 or z <= 1 or w > max_size or h > max_size) return null;
        return try animation(gpa, raw, @intCast(w), @intCast(h), @intCast(z), delays, g.plays);
    }

    /// A WebP, still or animated.
    fn decodeWebp(gpa: std.mem.Allocator, bytes: []const u8) DecodeError!*Image {
        var w: c_int = 0;
        var h: c_int = 0;
        var px: ?[*]u8 = null;
        var delays: ?[*]c_int = null;
        var plays: c_int = 0;
        const z = zui_webp_decode(bytes.ptr, bytes.len, &w, &h, &px, &delays, &plays);
        defer zui_webp_free(px);
        defer zui_webp_free(delays);
        if (z < 0) return error.OutOfMemory;
        if (z == 0 or w <= 0 or h <= 0) return error.InvalidImage;
        const n: usize = @as(usize, @intCast(w)) * @as(usize, @intCast(h)) * 4;
        if (z == 1 or w > max_size or h > max_size) return fromRgba(gpa, @intCast(w), @intCast(h), px.?[0..n], .straight);
        return animation(gpa, px.?, @intCast(w), @intCast(h), @intCast(z), delays, @intCast(@max(plays, 0)));
    }

    /// An animation from `count` straight RGBA frames one after another, and their delays.
    fn animation(gpa: std.mem.Allocator, raw: [*]const u8, w: u32, h: u32, count: usize, delays: ?[*]c_int, plays: u32) error{OutOfMemory}!*Image {
        const n: usize = @as(usize, w) * h * 4;
        const frames = try gpa.alloc(Frame, count);
        var made: usize = 0;
        errdefer {
            for (frames[0..made]) |f| gpa.free(f.pixels);
            gpa.free(frames);
        }
        for (frames, 0..) |*f, i| {
            const px = try gpa.dupe(u8, raw[i * n ..][0..n]);
            premultiply(px);
            // As browsers do, a delay under 20 ms shows for 100.
            const d: c_int = if (delays) |ds| ds[i] else 0;
            f.* = .{ .pixels = px, .ms = if (d < 20) 100 else @intCast(d) };
            made += 1;
        }
        const levels = try gpa.alloc(Level, 1);
        errdefer gpa.free(levels);
        levels[0] = .{ .width = w, .height = h, .pixels = frames[0].pixels };
        const self = try gpa.create(Image);
        self.* = .{ .width = w, .height = h, .levels = levels, .frames = frames, .plays = plays, .id = next_id.fetchAdd(1, .monotonic) };
        return self;
    }

    pub fn destroy(self: *Image, gpa: std.mem.Allocator) void {
        if (self.frames.len > 0) {
            for (self.frames) |f| gpa.free(f.pixels);
            gpa.free(self.frames);
        } else for (self.levels) |l| gpa.free(l.pixels);
        gpa.free(self.levels);
        gpa.destroy(self);
    }

    /// The frame showing `t` ms into the animation, and how long until the next one; null when
    /// it rests there.
    pub fn frameAt(self: *const Image, t: i64) struct { index: usize, left_ms: ?i64 } {
        var total: i64 = 0;
        for (self.frames) |f| total += f.ms;
        if (total <= 0) return .{ .index = 0, .left_ms = null };
        if (self.plays > 0 and t >= total *| self.plays) return .{ .index = self.frames.len - 1, .left_ms = null };
        var at = @mod(t, total);
        for (self.frames, 0..) |f, i| {
            if (at < f.ms) return .{ .index = i, .left_ms = f.ms - at };
            at -= f.ms;
        }
        return .{ .index = 0, .left_ms = self.frames[0].ms };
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
        if (self.frames.len > 0) {
            for (self.frames) |f| n += f.pixels.len;
        } else for (self.levels) |l| n += l.pixels.len;
        return n;
    }
};

/// Where an image comes from.
pub const Source = union(enum) {
    /// A file, read and decoded on a thread.
    path: []const u8,
    /// An encoded image the app keeps alive while it shows, as `@embedFile` gives one;
    /// decoded on a thread, from a copy.
    bytes: []const u8,
    /// One the app decoded or made, which it keeps alive while it shows.
    image: *const Image,

    /// Names it in the app's images: a file by its path, bytes by where they are and a
    /// sample of them, as other bytes may come to be there, and images by where they are.
    pub fn key(self: Source) u64 {
        return switch (self) {
            .path => |p| std.hash.Wyhash.hash(1, p),
            .bytes => |b| blk: {
                var h = std.hash.Wyhash.init(2);
                h.update(std.mem.asBytes(&[2]usize{ @intFromPtr(b.ptr), b.len }));
                if (b.len <= 1024) h.update(b) else for ([_]usize{ 0, b.len / 2, b.len - 128 }) |at| h.update(b[at..][0..128]);
                break :blk h.final();
            },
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
    /// Its own size once it has loaded, kept while it is let go to save memory.
    natural: ?[2]f32 = null,
    /// When it was last drawn or asked for.
    used_ms: i64 = 0,
    /// When an animation first showed, which its frames count from.
    started_ms: ?i64 = null,
    /// Asks for it again after it was let go; set by whoever keeps it.
    reload: ?Reload = null,

    pub const State = enum { loading, ready, failed };
    pub const Reload = struct { ctx: *anyopaque, f: *const fn (ctx: *anyopaque, entry: *Entry) void };

    /// Its own size in logical pixels, once it has loaded.
    pub fn size(self: *const Entry) ?[2]f32 {
        return self.natural;
    }

    /// Notes it was drawn at `now_ms`, loading it again if it was let go.
    pub fn touch(self: *const Entry, now_ms: i64) void {
        const e: *Entry = @constCast(self);
        e.used_ms = now_ms;
        if (e.started_ms == null and e.state == .ready) e.started_ms = now_ms;
        if (e.state == .loading and e.natural != null) if (e.reload) |r| r.f(r.ctx, e);
    }
};

/// A JPEG's EXIF orientation, 1 to 8; 1 (as stored) when it has none.
pub fn orientation(bytes: []const u8) u8 {
    if (bytes.len < 4 or bytes[0] != 0xff or bytes[1] != 0xd8) return 1;
    var i: usize = 2;
    while (i + 4 <= bytes.len) {
        if (bytes[i] != 0xff) return 1;
        // A marker may follow any number of 0xff fill bytes.
        while (i + 1 < bytes.len and bytes[i + 1] == 0xff) i += 1;
        if (i + 4 > bytes.len) return 1;
        const marker = bytes[i + 1];
        // Restarts and TEM stand alone, with no length after them.
        if (marker == 0x01 or marker >= 0xd0 and marker <= 0xd7) {
            i += 2;
            continue;
        }
        // Image data starts: no EXIF came before it.
        if (marker == 0xda or marker == 0xd9) return 1;
        const len = std.mem.readInt(u16, bytes[i + 2 ..][0..2], .big);
        if (len < 2 or i + 2 + len > bytes.len) return 1;
        const seg = bytes[i + 4 .. i + 2 + len];
        if (marker == 0xe1 and seg.len > 14 and std.mem.eql(u8, seg[0..6], "Exif\x00\x00")) return tiffOrientation(seg[6..]);
        i += 2 + len;
    }
    return 1;
}

fn tiffOrientation(t: []const u8) u8 {
    if (t.len < 8) return 1;
    const endian: std.builtin.Endian = if (std.mem.eql(u8, t[0..2], "II")) .little else if (std.mem.eql(u8, t[0..2], "MM")) .big else return 1;
    // Offsets come from the file: as usize, so a huge one cannot wrap past the checks.
    const ifd: usize = std.mem.readInt(u32, t[4..8], endian);
    if (ifd > t.len or t.len - ifd < 2) return 1;
    const count = std.mem.readInt(u16, t[ifd..][0..2], endian);
    for (0..count) |k| {
        const e = ifd + 2 + k * 12;
        if (e > t.len or t.len - e < 12) return 1;
        if (std.mem.readInt(u16, t[e..][0..2], endian) != 0x0112) continue;
        // Its value is a short, as the first two bytes after its type and count.
        if (std.mem.readInt(u16, t[e + 2 ..][0..2], endian) != 3) return 1;
        const v = std.mem.readInt(u16, t[e + 8 ..][0..2], endian);
        return if (v >= 1 and v <= 8) @intCast(v) else 1;
    }
    return 1;
}

/// `src`, `w` × `h`, turned upright by EXIF orientation `o` into `out`; its new size.
fn orient(src: []const u8, w: u32, h: u32, o: u8, out: []u8) [2]u32 {
    const swap = o >= 5;
    const ow = if (swap) h else w;
    const oh = if (swap) w else h;
    for (0..oh) |y| for (0..ow) |x| {
        const sx: usize, const sy: usize = switch (o) {
            2 => .{ w - 1 - x, y },
            3 => .{ w - 1 - x, h - 1 - y },
            4 => .{ x, h - 1 - y },
            5 => .{ y, x },
            6 => .{ y, h - 1 - x },
            7 => .{ w - 1 - y, h - 1 - x },
            8 => .{ w - 1 - y, x },
            else => .{ x, y },
        };
        @memcpy(out[(y * ow + x) * 4 ..][0..4], src[(sy * w + sx) * 4 ..][0..4]);
    };
    return .{ ow, oh };
}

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
    // Which source pixels each of a row's takes, and how much of them: the same for each row.
    const Part = struct { to: u32, from: u32, weight: f32 };
    var parts: std.ArrayList(Part) = .empty;
    defer parts.deinit(gpa);
    for (0..dw) |x| {
        const x0 = @as(f32, @floatFromInt(x)) * kx;
        const x1 = x0 + kx;
        var j: usize = @intFromFloat(@floor(x0));
        while (j < sw and @as(f32, @floatFromInt(j)) < x1) : (j += 1) {
            const fj: f32 = @floatFromInt(j);
            const wgt = (@min(x1, fj + 1) - @max(x0, fj)) / kx;
            if (wgt > 0) try parts.append(gpa, .{ .to = @intCast(x * 4), .from = @intCast(j * 4), .weight = wgt });
        }
    }
    for (0..sh) |y| {
        const from = src[y * sw * 4 ..][0 .. sw * 4];
        const to = across[y * dw * 4 ..][0 .. dw * 4];
        for (parts.items) |q| {
            inline for (0..4) |c| to[q.to + c] += @as(f32, @floatFromInt(from[q.from + c])) * q.weight;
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

/// Small images for tests.
pub const testdata = struct {
    /// 4 × 4, three frames: red for 100 ms, green for 200, blue for 300.
    pub const three_gif = @embedFile("testdata/three.gif");
    /// As `three_gif`, as an animated WebP.
    pub const three_webp = @embedFile("testdata/three.webp");
    /// 4 × 4 red at half alpha, lossless.
    pub const half_webp = @embedFile("testdata/half.webp");
};

extern fn stbi_load_from_memory(buffer: [*]const u8, len: c_int, x: *c_int, y: *c_int, comp: *c_int, req_comp: c_int) ?[*]u8;
extern fn stbi_image_free(retval_from_stbi_load: ?*anyopaque) void;
extern fn zui_webp_decode(data: [*]const u8, size: usize, w: *c_int, h: *c_int, pixels: *?[*]u8, delays: *?[*]c_int, plays: *c_int) c_int;
extern fn zui_webp_free(p: ?*anyopaque) void;
extern fn stbi_load_gif_from_memory(buffer: [*]const u8, len: c_int, delays: *?[*]c_int, x: *c_int, y: *c_int, z: *c_int, comp: *c_int, req_comp: c_int) ?[*]u8;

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

test "copies halve from one that fits a texture, and a box takes the least that covers it" {
    const w = 6000;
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
    try testing.expectEqual(@as(u32, 6000), im.width);
    try testing.expectEqual(@as(u32, max_size), im.levels[0].width);
    try testing.expectEqual(@as(u32, 27), im.levels[0].height);
    try testing.expectEqual(@as(u32, max_size / 2), im.levels[1].width);
    try testing.expectApproxEqAbs(@as(f32, 128), @as(f32, @floatFromInt(im.levels[2].pixels[400])), 6);
    try testing.expectEqual(@as(u8, 255), im.levels[2].pixels[403]);
    try testing.expectEqual(@as(usize, 3), im.levelFor(500, 3));
    try testing.expectEqual(@as(usize, 0), im.levelFor(5000, 3));
    try testing.expectEqual(@as(usize, 1), im.levelFor(1500, 13));
}

test "an animation's frames take turns by their delays" {
    const px = try testing.allocator.alloc(u8, 4);
    const px2 = try testing.allocator.alloc(u8, 4);
    const frames = try testing.allocator.alloc(Image.Frame, 2);
    frames[0] = .{ .pixels = px, .ms = 100 };
    frames[1] = .{ .pixels = px2, .ms = 50 };
    const levels = try testing.allocator.alloc(Level, 1);
    levels[0] = .{ .width = 1, .height = 1, .pixels = px };
    const im = try testing.allocator.create(Image);
    im.* = .{ .width = 1, .height = 1, .levels = levels, .frames = frames, .id = 1 };
    defer im.destroy(testing.allocator);
    try testing.expectEqual(@as(usize, 0), im.frameAt(30).index);
    try testing.expectEqual(@as(i64, 70), im.frameAt(30).left_ms);
    try testing.expectEqual(@as(usize, 1), im.frameAt(120).index);
    try testing.expectEqual(@as(i64, 30), im.frameAt(120).left_ms);
    try testing.expectEqual(@as(usize, 0), im.frameAt(160).index);
    // Played out, it rests on its last frame.
    im.plays = 2;
    try testing.expectEqual(@as(usize, 0), im.frameAt(160).index);
    try testing.expectEqual(@as(usize, 1), im.frameAt(300).index);
    try testing.expectEqual(null, im.frameAt(300).left_ms);
}

test "a GIF plays as often as its Netscape block says, once without one" {
    const plays = struct {
        fn of(more: u8) !u32 {
            var bytes: [testdata.three_gif.len]u8 = testdata.three_gif.*;
            const at = std.mem.indexOf(u8, &bytes, "NETSCAPE2.0").? + "NETSCAPE2.0".len + 2;
            bytes[at] = more;
            const im = try Image.decode(testing.allocator, &bytes);
            defer im.destroy(testing.allocator);
            return im.plays;
        }
    }.of;
    try testing.expectEqual(@as(u32, 0), try plays(0));
    try testing.expectEqual(@as(u32, 4), try plays(3));
    var none: [testdata.three_gif.len]u8 = testdata.three_gif.*;
    none[std.mem.indexOf(u8, &none, "NETSCAPE2.0").?] = 'X';
    const im = try Image.decode(testing.allocator, &none);
    defer im.destroy(testing.allocator);
    try testing.expectEqual(@as(u32, 1), im.plays);
}

test "an animated GIF decodes each frame with its delay" {
    const im = try Image.decode(testing.allocator, testdata.three_gif);
    defer im.destroy(testing.allocator);
    try testing.expectEqual(@as(usize, 3), im.frames.len);
    try testing.expectEqual(@as(u32, 4), im.width);
    try testing.expectEqual(@as(u32, 100), im.frames[0].ms);
    try testing.expectEqual(@as(u32, 300), im.frames[2].ms);
    try testing.expectEqualSlices(u8, &.{ 255, 0, 0, 255 }, im.frames[0].pixels[0..4]);
    try testing.expectEqualSlices(u8, &.{ 0, 0, 255, 255 }, im.frames[2].pixels[0..4]);
    try testing.expectEqual(@as(usize, 1), im.levels.len);
    try testing.expectEqual(@as(usize, 4 * 4 * 4 * 3), im.memory());
}

test "a WebP decodes, still and premultiplied, or animated with its delays" {
    const still = try Image.decode(testing.allocator, testdata.half_webp);
    defer still.destroy(testing.allocator);
    try testing.expectEqual(@as(usize, 0), still.frames.len);
    try testing.expectEqual(@as(u32, 4), still.width);
    try testing.expectApproxEqAbs(@as(f32, 128), @as(f32, @floatFromInt(still.levels[0].pixels[0])), 1);
    try testing.expectApproxEqAbs(@as(f32, 128), @as(f32, @floatFromInt(still.levels[0].pixels[3])), 1);
    const anim = try Image.decode(testing.allocator, testdata.three_webp);
    defer anim.destroy(testing.allocator);
    try testing.expectEqual(@as(usize, 3), anim.frames.len);
    try testing.expectEqual(@as(u32, 200), anim.frames[1].ms);
    try testing.expectEqualSlices(u8, &.{ 0, 255, 0, 255 }, anim.frames[1].pixels[0..4]);
    try testing.expectError(error.InvalidImage, Image.decode(testing.allocator, "RIFF\x10\x00\x00\x00WEBPVP8 nope"));
}

test "EXIF orientation is read from a JPEG's APP1, and turns pixels upright" {
    // SOI, then APP1: "Exif", a big-endian TIFF header, one IFD entry: orientation 6.
    const jpeg = "\xff\xd8\xff\xe1\x00\x22Exif\x00\x00MM\x00\x2a\x00\x00\x00\x08\x00\x01\x01\x12\x00\x03\x00\x00\x00\x01\x00\x06\x00\x00\x00\x00\xff\xda";
    try testing.expectEqual(@as(u8, 6), orientation(jpeg));
    try testing.expectEqual(@as(u8, 1), orientation("\xff\xd8\xff\xda"));
    try testing.expectEqual(@as(u8, 1), orientation("not a jpeg"));
    // 2 × 1, a then b: turned a quarter clockwise it stands 1 × 2, a on top.
    const src = [_]u8{ 1, 1, 1, 1, 2, 2, 2, 2 };
    var out: [8]u8 = undefined;
    try testing.expectEqual([2]u32{ 1, 2 }, orient(&src, 2, 1, 6, &out));
    try testing.expectEqualSlices(u8, &src, &out);
    try testing.expectEqual([2]u32{ 1, 2 }, orient(&src, 2, 1, 8, &out));
    try testing.expectEqualSlices(u8, &.{ 2, 2, 2, 2, 1, 1, 1, 1 }, &out);
    try testing.expectEqual([2]u32{ 2, 1 }, orient(&src, 2, 1, 2, &out));
    try testing.expectEqualSlices(u8, &.{ 2, 2, 2, 2, 1, 1, 1, 1 }, &out);
}

test "an area shrink keeps an even color and averages edges by how much they cover" {
    // 3 pixels to 2: the middle one is split between them.
    const src = [_]u8{ 0, 0, 0, 255, 90, 90, 90, 255, 180, 180, 180, 255 };
    const out = try shrink(testing.allocator, &src, 3, 1, 2, 1);
    defer testing.allocator.free(out);
    try testing.expectEqualSlices(u8, &.{ 30, 30, 30, 255, 150, 150, 150, 255 }, out);
}

test "pixels that do not make an image are refused, and running out of memory leaks none" {
    try testing.expectError(error.InvalidImage, Image.fromRgba(testing.allocator, 0x8000_0000, 0x8000_0000, &.{}, .straight));
    try testing.expectError(error.InvalidImage, Image.fromRgba(testing.allocator, 6000, 0, &.{}, .straight));
    try testing.expectError(error.InvalidImage, Image.fromRgba(testing.allocator, 2, 1, &.{ 1, 2, 3, 4 }, .straight));
    const px = try testing.allocator.alloc(u8, 200 * 200 * 4);
    defer testing.allocator.free(px);
    @memset(px, 9);
    try testing.checkAllAllocationFailures(testing.allocator, struct {
        fn f(gpa: std.mem.Allocator, p: []const u8) !void {
            (try Image.fromRgba(gpa, 200, 200, p, .straight)).destroy(gpa);
        }
    }.f, .{px});
}

test "a GIF whose frames would take too much memory shows its first alone" {
    // 4096 × 4096, two color table entries, then 100 frames of one block each.
    var gif: std.ArrayList(u8) = .empty;
    defer gif.deinit(testing.allocator);
    try gif.appendSlice(testing.allocator, "GIF89a\x00\x10\x00\x10\x80\x00\x00" ++ "\x00\x00\x00\xff\xff\xff");
    for (0..100) |_| try gif.appendSlice(testing.allocator, "\x2c\x00\x00\x00\x00\x01\x00\x01\x00\x00" ++ "\x02\x02\x44\x01\x00");
    try gif.append(testing.allocator, 0x3b);
    const got = Image.gifFrames(gif.items).?;
    try testing.expectEqual(@as(usize, 100), got.count);
    try testing.expectEqual(null, try Image.decodeGif(testing.allocator, gif.items));
}
