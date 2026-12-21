//! A minimal PNG encoder for snapshots (8-bit RGBA, stored deflate blocks) and a decoder for
//! non-interlaced images of any color type and bit depth, as color emoji fonts embed.

const std = @import("std");
const Crc32 = std.hash.Crc32;
const Adler32 = std.hash.Adler32;
const Writer = std.Io.Writer;

const max_block = 65535;

pub fn writeRgba(w: *Writer, width: u32, height: u32, rgba: []const u8) Writer.Error!void {
    std.debug.assert(rgba.len == @as(usize, width) * height * 4);
    try w.writeAll("\x89PNG\r\n\x1a\n");

    var ihdr: [13]u8 = undefined;
    std.mem.writeInt(u32, ihdr[0..4], width, .big);
    std.mem.writeInt(u32, ihdr[4..8], height, .big);
    ihdr[8..13].* = .{ 8, 6, 0, 0, 0 };
    try chunk(w, "IHDR", &ihdr);

    const stride = @as(usize, width) * 4;
    const raw = (stride + 1) * height;
    const blocks = @max(1, (raw + max_block - 1) / max_block);
    try w.writeInt(u32, @intCast(2 + blocks * 5 + raw + 4), .big);
    var crc: Crc32 = .init();
    var adler: Adler32 = .{};
    try put(w, &crc, "IDAT\x78\x01");
    var left = raw;
    var in_block: usize = 0;
    // Without a row, one empty block still ends the data.
    if (raw == 0) try put(w, &crc, &.{ 1, 0, 0, 0xff, 0xff });
    for (0..height) |y| {
        const pieces = [2][]const u8{ &.{0}, rgba[y * stride ..][0..stride] };
        for (pieces) |piece| {
            var rest = piece;
            while (rest.len > 0) {
                if (in_block == 0) {
                    const n = @min(left, max_block);
                    left -= n;
                    in_block = n;
                    var header: [5]u8 = undefined;
                    header[0] = @intFromBool(left == 0);
                    std.mem.writeInt(u16, header[1..3], @intCast(n), .little);
                    std.mem.writeInt(u16, header[3..5], ~@as(u16, @intCast(n)), .little);
                    try put(w, &crc, &header);
                }
                const take = @min(rest.len, in_block);
                try put(w, &crc, rest[0..take]);
                adler.update(rest[0..take]);
                rest = rest[take..];
                in_block -= take;
            }
        }
    }
    var sum: [4]u8 = undefined;
    std.mem.writeInt(u32, &sum, adler.adler, .big);
    try put(w, &crc, &sum);
    try w.writeInt(u32, crc.final(), .big);
    try chunk(w, "IEND", "");
}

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

test "a 2x1 image has the expected size and trailer" {
    var buf: [128]u8 = undefined;
    var w: Writer = .fixed(&buf);
    try writeRgba(&w, 2, 1, &.{ 255, 0, 0, 255, 0, 0, 255, 128 });
    const out = w.buffered();
    try std.testing.expectEqual(@as(usize, 8 + 25 + 12 + 2 + 5 + 9 + 4 + 12), out.len);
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
