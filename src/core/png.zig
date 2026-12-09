//! A minimal PNG encoder for snapshots: 8-bit RGBA, stored (uncompressed) deflate blocks.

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
