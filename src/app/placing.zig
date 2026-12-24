//! Where a window was when it closed, kept in a small file of the app's between runs.

const std = @import("std");
const platform = @import("platform");

pub const Place = struct {
    /// The desktop's units; null where the system does not say, as on Wayland.
    at: ?[2]i32 = null,
    /// Logical pixels, of the window when neither maximized nor full screen.
    size: [2]u32,
    state: platform.Window.State = .normal,
};

const header = "zui-window 1";
const longest = 256;

/// The file window `name` of app `id` keeps its place in, owned by the caller; null when the
/// system gives the app no folder.
fn pathOf(gpa: std.mem.Allocator, id: [:0]const u8, name: []const u8) error{OutOfMemory}!?[:0]u8 {
    const dir = try platform.Platform.dataDir(gpa, id) orelse return null;
    defer gpa.free(dir);
    const path = try std.fmt.allocPrintSentinel(gpa, "{s}window-{s}.txt", .{ dir, name }, 0);
    for (path[dir.len..]) |*ch| if (!std.ascii.isAlphanumeric(ch.*) and std.mem.findScalar(u8, "-_.", ch.*) == null) {
        ch.* = '_';
    };
    return path;
}

pub fn load(gpa: std.mem.Allocator, id: [:0]const u8, name: []const u8) error{OutOfMemory}!?Place {
    const path = try pathOf(gpa, id, name) orelse return null;
    defer gpa.free(path);
    const bytes = try platform.Platform.loadFile(gpa, path) orelse return null;
    defer gpa.free(bytes);
    return parse(bytes);
}

/// Whether it was kept.
pub fn save(gpa: std.mem.Allocator, id: [:0]const u8, name: []const u8, place: Place) error{OutOfMemory}!bool {
    const path = try pathOf(gpa, id, name) orelse return false;
    defer gpa.free(path);
    var buf: [longest]u8 = undefined;
    return platform.Platform.saveFile(path, format(&buf, place));
}

fn format(buf: *[longest]u8, p: Place) []const u8 {
    var w: std.Io.Writer = .fixed(buf);
    w.print(header ++ "\nsize {d} {d}\nstate {s}\n", .{ p.size[0], p.size[1], @tagName(p.state) }) catch unreachable;
    if (p.at) |at| w.print("at {d} {d}\n", .{ at[0], at[1] }) catch unreachable;
    return w.buffered();
}

/// Null for what is not a place, as after another program wrote the file.
fn parse(bytes: []const u8) ?Place {
    var lines = std.mem.tokenizeAny(u8, bytes, "\r\n");
    if (!std.mem.eql(u8, lines.next() orelse return null, header)) return null;
    var out: Place = .{ .size = .{ 0, 0 } };
    while (lines.next()) |line| {
        var words = std.mem.tokenizeScalar(u8, line, ' ');
        const key = words.next() orelse continue;
        if (std.mem.eql(u8, key, "state")) {
            out.state = std.meta.stringToEnum(platform.Window.State, words.next() orelse return null) orelse return null;
        } else if (std.mem.eql(u8, key, "size")) {
            for (&out.size) |*v| v.* = std.fmt.parseInt(u32, words.next() orelse return null, 10) catch return null;
        } else if (std.mem.eql(u8, key, "at")) {
            var at: [2]i32 = undefined;
            for (&at) |*v| v.* = std.fmt.parseInt(i32, words.next() orelse return null, 10) catch return null;
            out.at = at;
        }
    }
    const biggest = 1 << 15;
    if (out.size[0] == 0 or out.size[1] == 0 or out.size[0] > biggest or out.size[1] > biggest) return null;
    return out;
}

test "a place reads back as written, and what is not one is refused" {
    var buf: [longest]u8 = undefined;
    for ([_]Place{
        .{ .size = .{ 960, 640 } },
        .{ .size = .{ 1, 2 }, .at = .{ -1920, 40 }, .state = .maximized },
        .{ .size = .{ 32768, 32768 }, .at = .{ std.math.minInt(i32), std.math.maxInt(i32) }, .state = .full_screen },
    }) |p| try std.testing.expectEqual(p, parse(format(&buf, p)).?);
    for ([_][]const u8{
        "",
        "size 9 9",
        header,
        header ++ "\nsize 0 10",
        header ++ "\nsize 10",
        header ++ "\nsize 99999999999 10",
        header ++ "\nsize -4 10",
        header ++ "\nsize 10 10\nstate gone",
        header ++ "\nsize 10 10\nat 4",
        "\xff\x00\n\n",
    }) |bad| try std.testing.expectEqual(@as(?Place, null), parse(bad));
    // What a later version adds is passed over.
    try std.testing.expectEqual(Place{ .size = .{ 5, 6 } }, parse(header ++ "\r\nmood fine\r\nsize 5 6\r\n").?);
}
