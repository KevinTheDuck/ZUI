//! System fonts, by family name and for characters no registered family has, found as Chromium
//! finds them on each system: fontconfig on Linux, CoreText on macOS, DirectWrite on Windows.
//! Each is opened at run time; other systems find nothing.

const std = @import("std");
const builtin = @import("builtin");

pub const Match = struct {
    /// Owned by the caller.
    family: []u8,
    path: [:0]u8,
    index: u32,
    /// For a collection whose face index the system does not give: the face's PostScript name,
    /// owned by the caller.
    postscript: ?[]u8 = null,
    /// Owned font file bytes when the backend reads the stream directly (e.g. DirectWrite on
    /// Windows, avoiding ANSI `CreateFileA` path limits in HarfBuzz).
    data: ?[]u8 = null,

    pub fn deinit(m: Match, gpa: std.mem.Allocator) void {
        gpa.free(m.family);
        gpa.free(m.path);
        if (m.postscript) |p| gpa.free(p);
        if (m.data) |d| gpa.free(d);
    }
};

/// What a character is wanted for: text, an emoji drawn as text (Emoji property, no emoji
/// presentation asked for), or an emoji drawn in color.
pub const Kind = enum { text, emoji_text, emoji };

pub const Lookup = switch (builtin.os.tag) {
    .linux => @import("backend/fontconfig/Fontconfig.zig"),
    .macos => @import("backend/coretext/CoreText.zig"),
    .windows => @import("backend/directwrite/DirectWrite.zig"),
    else => None,
};

const None = struct {
    pub fn open() ?None {
        return null;
    }
    pub fn close(_: *None) void {}
    pub fn find(_: *None, _: std.mem.Allocator, _: u21, _: Kind, _: u16) !?Match {
        return null;
    }
    pub fn family(_: *None, _: std.mem.Allocator, _: []const u8, _: u16) !?Match {
        return null;
    }
};

/// The generic families CSS names, which take the system's pick rather than an installed family.
pub fn generic(name: []const u8) bool {
    for ([_][]const u8{ "sans-serif", "serif", "monospace", "system-ui", "cursive", "fantasy" }) |g| {
        if (std.ascii.eqlIgnoreCase(name, g)) return true;
    }
    return false;
}

test {
    std.testing.refAllDecls(Lookup);
}

test "the system finds a font for a character when present" {
    var lookup = Lookup.open() orelse return error.SkipZigTest;
    defer lookup.close();
    const gpa = std.testing.allocator;
    const m = try lookup.find(gpa, 'A', .text, 400) orelse return error.SkipZigTest;
    defer m.deinit(gpa);
    try std.testing.expect(m.path.len > 0);
}

test "a named family must be installed while a generic takes the system's pick" {
    var lookup = Lookup.open() orelse return error.SkipZigTest;
    defer lookup.close();
    const gpa = std.testing.allocator;
    try std.testing.expectEqual(null, try lookup.family(gpa, "No Such Family Anywhere", 400));
    const m = try lookup.family(gpa, "sans-serif", 400) orelse return error.SkipZigTest;
    m.deinit(gpa);
}

test "opening the system's fonts again keeps nothing more of them" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const S = struct {
        fn maps() !usize {
            const s = try std.Io.Dir.cwd().readFileAlloc(std.testing.io, "/proc/self/maps", gpa, .limited(16 << 20));
            defer gpa.free(s);
            return std.mem.count(u8, s, "fontconfig");
        }
        fn use() !void {
            var lookup = Lookup.open() orelse return error.SkipZigTest;
            defer lookup.close();
            if (try lookup.find(gpa, 'A', .text, 400)) |m| m.deinit(gpa);
        }
    };
    try S.use();
    const once = try S.maps();
    for (0..5) |_| try S.use();
    try std.testing.expectEqual(once, try S.maps());
}
