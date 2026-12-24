//! A PNG encoder for pictures of a window (8-bit RGBA) and a decoder for non-interlaced images
//! of any color type and bit depth, as color emoji fonts embed.

const std = @import("std");
const Crc32 = std.hash.Crc32;
const Writer = std.Io.Writer;
const flate = std.compress.flate;

pub fn writeRgba(w: *Writer, width: u32, height: u32, rgba: []const u8) Writer.Error!void {
    std.debug.assert(rgba.len == @as(usize, width) * height * 4);
    try w.writeAll("\x89PNG\r\n\x1a\n");

    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8..13].* = .{ 8, 6, 0, 0, 0 };
    try chunk(w, "IHDR", &ihdr);

    var data: Idat = undefined;
    data.init(w);
    var window: [flate.max_window_len]u8 = undefined;
    var packer: flate.Compress = try .init(&data.writer, &window, .zlib, .default);
    const stride = @as(usize, width) * 4;
    for (0..height) |y| {
        const row = rgba[y * stride ..][0..stride];
        const above: ?[]const u8 = if (y > 0) rgba[(y - 1) * stride ..][0..stride] else null;
        const filter = bestFilter(row, above);
        try packer.writer.writeByte(@backingInt(filter));
        for (0..stride) |x| try packer.writer.writeByte(filter.of(row, above, x));
    }
    try packer.finish();
    try data.writer.flush();
    try chunk(w, "IEND", "");
}

const Filter = enum(u8) {
    none,
    left,
    up,

    fn of(f: Filter, row: []const u8, above: ?[]const u8, x: usize) u8 {
        return switch (f) {
            .none => row[x],
            .left => row[x] -% if (x >= 4) row[x - 4] else 0,
            .up => row[x] -% if (above) |a| a[x] else 0,
        };
    }
};

/// The filter that leaves the smallest differences, which pack best.
fn bestFilter(row: []const u8, above: ?[]const u8) Filter {
    var best: Filter = .none;
    var least: u64 = std.math.maxInt(u64);
    for ([_]Filter{ .up, .left, .none }) |f| {
        var sum: u64 = 0;
        for (0..row.len) |x| sum += @abs(@as(i8, @bitCast(f.of(row, above, x))));
        if (sum < least) {
            least = sum;
            best = f;
        }
    }
    return best;
}

/// Writes what comes to it as IDAT chunks.
const Idat = struct {
    out: *Writer,
    writer: Writer,
    buffer: [32 << 10]u8,

    fn init(self: *Idat, out: *Writer) void {
        self.out = out;
        self.writer = .{ .buffer = &self.buffer, .vtable = &.{ .drain = drain } };
    }

    fn drain(w: *Writer, data: []const []const u8, splat: usize) Writer.Error!usize {
        const self: *Idat = @alignCast(@fieldParentPtr("writer", w));
        if (w.end > 0) try chunk(self.out, "IDAT", w.buffered());
        w.end = 0;
        for (data, 0..) |bytes, i| {
            if (bytes.len == 0 or (i == data.len - 1 and splat == 0)) continue;
            const n = @min(bytes.len, w.buffer.len);
            @memcpy(w.buffer[0..n], bytes[0..n]);
            w.end = n;
            return n;
        }
        return 0;
    }
};

fn chunk(w: *Writer, comptime kind: *const [4]u8, data: []const u8) Writer.Error!void {
    try w.writeInt(u32, @intCast(data.len), .big);
    var crc: Crc32 = .init();
    try put(w, &crc, kind);
    try put(w, &crc, data);
    try w.writeInt(u32, crc.final(), .big);
}

fn put(w: *Writer, crc: *Crc32, bytes: []const u8) Writer.Error!void {
    crc.update(bytes);
    try w.writeAll(bytes);
}

test "a file starts and ends as PNGs do" {
    var buf: [128]u8 = undefined;
    var w: Writer = .fixed(&buf);
    try writeRgba(&w, 2, 1, &.{ 255, 0, 0, 255, 0, 0, 255, 128 });
    const out = w.buffered();
    try std.testing.expectEqualSlices(u8, "\x89PNG\r\n\x1a\n\x00\x00\x00\x0dIHDR", out[0..16]);
    try std.testing.expectEqualSlices(u8, "\x00\x00\x00\x00IEND\xae\x42\x60\x82", out[out.len - 12 ..]);
}

pub const Image = struct {
    width: u32,
    height: u32,
    /// RGBA8, not premultiplied; owned by the caller.
    pixels: []u8,
};

pub const DecodeError = error{ InvalidPng, UnsupportedPng, OutOfMemory };

pub fn decode(gpa: std.mem.Allocator, bytes: []const u8) DecodeError!Image {
    if (bytes.len < 8 or !std.mem.eql(u8, bytes[0..8], "\x89PNG\r\n\x1a\n")) return error.InvalidPng;
    var width: u32 = 0;
    var height: u32 = 0;
    var depth: u8 = 0;
    var color: u8 = 0;
    var palette: []const u8 = &.{};
    var trns: []const u8 = &.{};
    var idat: std.ArrayList(u8) = .empty;
    defer idat.deinit(gpa);
    var i: usize = 8;
    while (i + 12 <= bytes.len) {
        const len = std.mem.readInt(u32, bytes[i..][0..4], .big);
        const kind = bytes[i + 4 ..][0..4];
        if (len > bytes.len - i - 12) return error.InvalidPng;
        const data = bytes[i + 8 ..][0..len];
        i += 12 + len;
        if (std.mem.eql(u8, kind, "IHDR")) {
            if (len != 13) return error.InvalidPng;
            width = std.mem.readInt(u32, data[0..4], .big);
            height = std.mem.readInt(u32, data[4..8], .big);
            depth = data[8];
            color = data[9];
            if (data[10] != 0 or data[11] != 0) return error.InvalidPng;
            if (data[12] != 0) return error.UnsupportedPng;
        } else if (std.mem.eql(u8, kind, "PLTE")) {
            palette = data;
        } else if (std.mem.eql(u8, kind, "tRNS")) {
            trns = data;
        } else if (std.mem.eql(u8, kind, "IDAT")) {
            try idat.appendSlice(gpa, data);
        } else if (std.mem.eql(u8, kind, "IEND")) break;
    }
    const channels: u32 = switch (color) {
        0 => 1,
        2 => 3,
        3 => 1,
        4 => 2,
        6 => 4,
        else => return error.InvalidPng,
    };
    if (width == 0 or height == 0 or width > 1 << 14 or height > 1 << 14) return error.InvalidPng;
    // The depths each color type comes in.
    if (switch (color) {
        0 => depth != 1 and depth != 2 and depth != 4 and depth != 8 and depth != 16,
        3 => depth != 1 and depth != 2 and depth != 4 and depth != 8,
        else => depth != 8 and depth != 16,
    }) return error.InvalidPng;
    const bits = channels * depth;
    const stride = (@as(usize, width) * bits + 7) / 8;
    const bpp = @max(1, bits / 8);

    // Deflate makes at most 1032 bytes of one: a small file that claims a huge image is none.
    if ((stride + 1) * height / 1032 > idat.items.len) return error.InvalidPng;
    const raw = try gpa.alloc(u8, (stride + 1) * height);
    defer gpa.free(raw);
    const window = try gpa.alloc(u8, std.compress.flate.max_window_len);
    defer gpa.free(window);
    var in: std.Io.Reader = .fixed(idat.items);
    var inflate: std.compress.flate.Decompress = .init(&in, .zlib, window);
    inflate.reader.readSliceAll(raw) catch return error.InvalidPng;

    // Undo the per-row filters in place, each row against the one above.
    for (0..height) |y| {
        const row = raw[y * (stride + 1) + 1 ..][0..stride];
        const prev: ?[]const u8 = if (y > 0) raw[(y - 1) * (stride + 1) + 1 ..][0..stride] else null;
        const filter = raw[y * (stride + 1)];
        for (row, 0..) |*b, x| {
            const a: u8 = if (x >= bpp) row[x - bpp] else 0;
            const up: u8 = if (prev) |p| p[x] else 0;
            const ul: u8 = if (prev != null and x >= bpp) prev.?[x - bpp] else 0;
            b.* +%= switch (filter) {
                0 => 0,
                1 => a,
                2 => up,
                3 => @intCast((@as(u16, a) + up) / 2),
                4 => paeth(a, up, ul),
                else => return error.InvalidPng,
            };
        }
    }

    const out = try gpa.alloc(u8, @as(usize, width) * height * 4);
    errdefer gpa.free(out);
    for (0..height) |y| {
        const row = raw[y * (stride + 1) + 1 ..][0..stride];
        for (0..width) |x| {
            const d = out[(y * width + x) * 4 ..][0..4];
            d.* = switch (color) {
                0 => blk: {
                    const v = sample(row, x, 0, 1, depth);
                    const t = trns.len >= 2 and std.mem.readInt(u16, trns[0..2], .big) == rawSample(row, x, 0, 1, depth);
                    break :blk .{ v, v, v, if (t) 0 else 255 };
                },
                2 => blk: {
                    var t = trns.len >= 6;
                    if (t) for (0..3) |ch| {
                        if (std.mem.readInt(u16, trns[ch * 2 ..][0..2], .big) != rawSample(row, x, @intCast(ch), 3, depth)) t = false;
                    };
                    break :blk .{ sample(row, x, 0, 3, depth), sample(row, x, 1, 3, depth), sample(row, x, 2, 3, depth), if (t) 0 else 255 };
                },
                3 => blk: {
                    const idx: usize = rawSample(row, x, 0, 1, depth);
                    if (idx * 3 + 2 >= palette.len) return error.InvalidPng;
                    break :blk .{ palette[idx * 3], palette[idx * 3 + 1], palette[idx * 3 + 2], if (idx < trns.len) trns[idx] else 255 };
                },
                4 => blk: {
                    const v = sample(row, x, 0, 2, depth);
                    break :blk .{ v, v, v, sample(row, x, 1, 2, depth) };
                },
                else => .{ sample(row, x, 0, 4, depth), sample(row, x, 1, 4, depth), sample(row, x, 2, 4, depth), sample(row, x, 3, 4, depth) },
            };
        }
    }
    return .{ .width = width, .height = height, .pixels = out };
}

fn paeth(a: u8, b: u8, c: u8) u8 {
    const p = @as(i16, a) + b - c;
    const pa = @abs(p - a);
    const pb = @abs(p - b);
    const pc = @abs(p - c);
    return if (pa <= pb and pa <= pc) a else if (pb <= pc) b else c;
}

/// Channel `ch` of pixel `x` at its stored depth.
fn rawSample(row: []const u8, x: usize, ch: u32, channels: u32, depth: u8) u16 {
    const index = x * channels + ch;
    return switch (depth) {
        16 => std.mem.readInt(u16, row[index * 2 ..][0..2], .big),
        8 => row[index],
        else => blk: {
            const bit = index * depth;
            const shift: u3 = @intCast(8 - depth - bit % 8);
            break :blk (row[bit / 8] >> shift) & ((@as(u16, 1) << @intCast(depth)) - 1);
        },
    };
}

/// Channel `ch` of pixel `x` scaled to 8 bits.
fn sample(row: []const u8, x: usize, ch: u32, channels: u32, depth: u8) u8 {
    const v = rawSample(row, x, ch, channels, depth);
    return switch (depth) {
        16 => @intCast(v >> 8),
        8 => @intCast(v),
        else => @intCast(v * 255 / ((@as(u16, 1) << @intCast(depth)) - 1)),
    };
}

test "a large flat picture packs small, and decodes to what it was" {
    const gpa = std.testing.allocator;
    const w = 300;
    const h = 200;
    const pixels = try gpa.alloc(u8, w * h * 4);
    defer gpa.free(pixels);
    var random: std.Random.DefaultPrng = .init(1);
    // Half of it flat, half noise, which fills several chunks.
    @memset(pixels, 0x20);
    random.random().bytes(pixels[0 .. pixels.len / 2]);
    var out: Writer.Allocating = .init(gpa);
    defer out.deinit();
    try writeRgba(&out.writer, w, h, pixels);
    try std.testing.expect(out.written().len < pixels.len * 11 / 20);
    const img = try decode(gpa, out.written());
    defer gpa.free(img.pixels);
    try std.testing.expectEqualSlices(u8, pixels, img.pixels);
}

test "decodes what it encodes" {
    const gpa = std.testing.allocator;
    const pixels = [_]u8{ 255, 0, 0, 255, 0, 255, 0, 128, 0, 0, 255, 0, 10, 20, 30, 40 };
    var out: Writer.Allocating = .init(gpa);
    defer out.deinit();
    try writeRgba(&out.writer, 2, 2, &pixels);
    const img = try decode(gpa, out.written());
    defer gpa.free(img.pixels);
    try std.testing.expectEqual(@as(u32, 2), img.width);
    try std.testing.expectEqualSlices(u8, &pixels, img.pixels);
}

test "an image with no rows is still a whole PNG, and bad headers are refused" {
    const gpa = std.testing.allocator;
    var out: Writer.Allocating = .init(gpa);
    defer out.deinit();
    try writeRgba(&out.writer, 2, 0, &.{});
    // Signature and header, then an IDAT as long as it says, then IEND.
    const len = std.mem.readInt(u32, out.written()[33..][0..4], .big);
    try std.testing.expectEqual(@as(usize, 33 + 12 + len + 12), out.written().len);

    out.clearRetainingCapacity();
    try writeRgba(&out.writer, 2, 1, &.{ 1, 2, 3, 4, 5, 6, 7, 8 });
    const bytes = out.written();
    // A chunk that says it is longer than the file, and an image larger than its data makes.
    var bad: [128]u8 = undefined;
    @memcpy(bad[0..bytes.len], bytes);
    std.mem.writeInt(u32, bad[33..][0..4], 0xffff_ffff, .big);
    try std.testing.expectError(error.InvalidPng, decode(gpa, bad[0..bytes.len]));
    @memcpy(bad[0..bytes.len], bytes);
    std.mem.writeInt(u32, bad[16..][0..4], 1 << 14, .big);
    std.mem.writeInt(u32, bad[20..][0..4], 1 << 14, .big);
    try std.testing.expectError(error.InvalidPng, decode(gpa, bad[0..bytes.len]));
}
