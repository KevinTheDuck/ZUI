//! What a drag gives, as other apps on Linux ask for it.

const std = @import("std");
const DragOut = @import("core").event.DragOut;

/// `out`'s files as a `text/uri-list`: a `file://` address a line. A path not from the root is
/// taken from the working directory.
pub fn list(gpa: std.mem.Allocator, out: DragOut) error{OutOfMemory}![]u8 {
    var s: std.ArrayList(u8) = .empty;
    errdefer s.deinit(gpa);
    var buf: [4096]u8 = undefined;
    for (out.files) |path| {
        try s.appendSlice(gpa, "file://");
        if (path.len == 0 or path[0] != '/') if (std.c.getcwd(&buf, buf.len)) |dir| {
            try escape(gpa, &s, std.mem.sliceTo(dir[0..buf.len], 0));
            try s.append(gpa, '/');
        };
        try escape(gpa, &s, path);
        try s.appendSlice(gpa, "\r\n");
    }
    return s.toOwnedSlice(gpa);
}

fn escape(gpa: std.mem.Allocator, s: *std.ArrayList(u8), path: []const u8) error{OutOfMemory}!void {
    const hex = "0123456789ABCDEF";
    for (path) |ch| switch (ch) {
        'a'...'z', 'A'...'Z', '0'...'9', '/', '-', '.', '_', '~' => try s.append(gpa, ch),
        else => try s.appendSlice(gpa, &.{ '%', hex[ch >> 4], hex[ch & 15] }),
    };
}

/// `out` as text: its own, or its files' paths, a line each.
pub fn text(gpa: std.mem.Allocator, out: DragOut) error{OutOfMemory}![]u8 {
    if (out.text.len > 0) return gpa.dupe(u8, out.text);
    return std.mem.join(gpa, "\n", out.files);
}

test "files are given as addresses, and as paths to what takes text" {
    const gpa = std.testing.allocator;
    const out: DragOut = .{ .files = &.{ "/tmp/a b.txt", "/tmp/é#1" } };
    const uris = try list(gpa, out);
    defer gpa.free(uris);
    try std.testing.expectEqualStrings("file:///tmp/a%20b.txt\r\nfile:///tmp/%C3%A9%231\r\n", uris);
    const t = try text(gpa, out);
    defer gpa.free(t);
    try std.testing.expectEqualStrings("/tmp/a b.txt\n/tmp/é#1", t);

    const from_here = try list(gpa, .{ .files = &.{"x"} });
    defer gpa.free(from_here);
    try std.testing.expect(std.mem.startsWith(u8, from_here, "file:///") and std.mem.endsWith(u8, from_here, "/x\r\n"));
}
