//! Starts an extension: `site/extension` with a name of its own.
//!
//!   zig build extension -- maps ../zui-maps [GitHub account]

const std = @import("std");

const Allocator = std.mem.Allocator;
const Dir = std.Io.Dir;

const Names = struct {
    /// `maps`, the module, in the package `zui_maps` and the repository `zui-maps`.
    lower: []const u8,
    /// `Maps`, in sentences.
    title: []const u8,
    owner: []const u8,
    version: []const u8,

    fn of(arena: Allocator, name: []const u8, owner: []const u8, version: []const u8) !Names {
        if (name.len == 0 or !std.ascii.isLower(name[0])) return error.BadName;
        for (name) |ch| if (!std.ascii.isLower(ch) and !std.ascii.isDigit(ch) and ch != '_') return error.BadName;
        const title = try arena.dupe(u8, name);
        title[0] = std.ascii.toUpper(title[0]);
        std.mem.replaceScalar(u8, title, '_', ' ');
        return .{ .lower = name, .title = title, .owner = owner, .version = version };
    }

    fn fill(n: Names, arena: Allocator, text: []const u8) ![]const u8 {
        var out = text;
        const dashed = try arena.dupe(u8, n.lower);
        std.mem.replaceScalar(u8, dashed, '_', '-');
        for ([_][2][]const u8{
            .{ "zui-template", try std.mem.concat(arena, u8, &.{ "zui-", dashed }) },
            .{ "template", n.lower },
            .{ "Template", n.title },
            .{ "OWNER", n.owner },
            .{ "0.0.0", n.version },
        }) |r| out = try std.mem.replaceOwned(u8, arena, out, r[0], r[1]);
        return out;
    }
};

/// In the form of one, for `zig fetch` to replace.
const no_hash = "zui-0.0.0-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA";

/// `text` of a `build.zig.zon` with the package's own fingerprint, and ZUI from `url`.
fn manifest(arena: Allocator, text: []const u8, package: []const u8, id: u32, url: []const u8) ![]const u8 {
    const print = @as(u64, std.hash.Crc32.hash(package)) << 32 | id;
    const marked = ".fingerprint = ";
    const at = std.mem.find(u8, text, marked).? + marked.len;
    const end = std.mem.findScalarPos(u8, text, at, ',').?;
    const own = try std.fmt.allocPrint(arena, "{s}0x{x}{s}", .{ text[0..at], print, text[end..] });
    return std.mem.replaceOwned(u8, arena, own, ".path = \"../..\"", try std.fmt.allocPrint(arena, ".url = \"{s}\", .hash = \"{s}\"", .{ url, no_hash }));
}

pub fn main(init: std.process.Init) !void {
    const arena = init.arena.allocator();
    const io = init.io;
    const args = try init.minimal.args.toSlice(arena); // extension <zig> <ZUI> <version> <name> <folder> [owner]
    if (args.len < 6 or args.len > 7) fail("usage: zig build extension -- <name> <folder> [GitHub account]", .{});
    const version = args[3];
    const names = Names.of(arena, args[4], if (args.len == 7) args[6] else "OWNER", version) catch |err| switch (err) {
        error.BadName => fail("{s}: a name has lowercase letters, digits and underscores, and starts with a letter", .{args[4]}),
        else => return err,
    };
    const url = try std.fmt.allocPrint(arena, "git+https://github.com/KevinTheDuck/ZUI#v{s}", .{version});

    const zui = try Dir.cwd().openDir(io, args[2], .{});
    if (Dir.cwd().access(io, args[5], .{})) |_| fail("{s} is there already", .{args[5]}) else |_| {}
    const to = try Dir.cwd().createDirPathOpen(io, args[5], .{});
    const from = try zui.openDir(io, "site/extension", .{ .iterate = true });
    var walker = try from.walkSelectively(arena);
    while (try walker.next(io)) |entry| switch (entry.kind) {
        .directory => if (!built(entry.basename)) try walker.enter(io, entry),
        .file => {
            var text = try names.fill(arena, try from.readFileAlloc(io, entry.path, arena, .limited(1 << 20)));
            if (std.mem.eql(u8, entry.path, "build.zig.zon")) {
                var id: [4]u8 = undefined;
                io.random(&id);
                text = try manifest(arena, text, try std.mem.concat(arena, u8, &.{ "zui_", names.lower }), @bitCast(id), url);
            }
            if (std.fs.path.dirname(entry.path)) |sub| try to.createDirPath(io, sub);
            try to.writeFile(io, .{ .sub_path = entry.path, .data = text });
        },
        else => {},
    };
    try zui.copyFile("LICENSE", to, "LICENSE", io, .{});

    // Fills in the commit and the hash.
    const fetched = try std.process.run(arena, io, .{ .argv = &.{ args[1], "fetch", "--save=zui", url }, .cwd = .{ .dir = to } });
    if (fetched.term != .exited or fetched.term.exited != 0) {
        std.log.warn("could not fetch ZUI. Run this in {s}:\n\n  zig fetch --save=zui {s}\n\n{s}", .{ args[5], url, fetched.stderr });
    }
    std.debug.print(
        \\
        \\{s} is in {s}. Next:
        \\
        \\  cd {s}
        \\  zig build run     # shows the example
        \\  zig build test
        \\
        \\Then write it in src/root.zig, describe it in README.md and put your name in LICENSE.
        \\
    , .{ names.title, args[5], args[5] });
}

fn built(name: []const u8) bool {
    for ([_][]const u8{ "zig-out", ".zig-cache", "zig-pkg" }) |n| if (std.mem.eql(u8, name, n)) return true;
    return false;
}

fn fail(comptime format: []const u8, values: anytype) noreturn {
    std.log.err(format, values);
    std.process.exit(1);
}

const testing = std.testing;

test "an extension has its own name everywhere" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    const names: Names = try .of(a, "date_grid", "you", "1.2.3");
    try testing.expectEqualStrings("you/zui-date-grid .zui_date_grid Date grid date_grid 1.2.3", try names.fill(a, "OWNER/zui-template .zui_template Template template 0.0.0"));
    for ([_][]const u8{ "", "Maps", "my-maps", "2d" }) |bad| try testing.expectError(error.BadName, Names.of(a, bad, "", ""));
}

test "a manifest has its own fingerprint, which Zig checks the name with" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try testing.expectEqualStrings(
        ".fingerprint = 0x488630bc3b10ec84, .zui = .{ .url = \"u\", .hash = \"" ++ no_hash ++ "\", .lazy = true }",
        try manifest(arena.allocator(), ".fingerprint = 0x1, .zui = .{ .path = \"../..\", .lazy = true }", "zui_template", 0x3b10ec84, "u"),
    );
}
