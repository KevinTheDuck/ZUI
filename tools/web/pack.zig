//! Puts the page's scripts in one file, without comments and indentation:
//! pack <out> <script>... <main script>. Only the main one exports from it.
//!
//! It knows the ways these scripts import and export, and refuses others.

const std = @import("std");

pub fn main(init: std.process.Init) !void {
    const a = init.arena.allocator();
    const args = try init.minimal.args.toSlice(a);
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(a, "// ZUI, https://github.com/KevinTheDuck/ZUI, MIT License\n");
    const cwd = std.Io.Dir.cwd();
    for (args[2..], 3..) |path, n| {
        const text = try cwd.readFileAlloc(init.io, path, a, .unlimited);
        pack(a, &out, std.fs.path.stem(path), text, n == args.len) catch |err| switch (err) {
            error.Unknown => {
                std.debug.print("{s}: an import or export that pack.zig does not know\n", .{path});
                std.process.exit(1);
            },
            else => return err,
        };
    }
    try cwd.writeFile(init.io, .{ .sub_path = args[1], .data = out.items });
}

const Error = error{ OutOfMemory, Unknown };

fn pack(a: std.mem.Allocator, out: *std.ArrayList(u8), name: []const u8, text: []const u8, is_main: bool) Error!void {
    var given: std.ArrayList([]const u8) = .empty;
    if (!is_main) try out.print(a, "const ${s} = (() => {{\n", .{name});
    var in_template = false;
    // Within an exported `const` of several lines.
    var in_const = false;
    var lines = std.mem.splitScalar(u8, text, '\n');
    while (lines.next()) |whole| {
        var line = if (in_template) whole else std.mem.trim(u8, whole, " \r");
        if (!in_template) {
            if (line.len == 0 or std.mem.startsWith(u8, line, "//")) continue;
            if (std.mem.startsWith(u8, line, "import ")) {
                try import(a, out, line);
                continue;
            }
            if (std.mem.cutPrefix(u8, line, "export ")) |rest| {
                if (!is_main) line = rest;
                if (std.mem.startsWith(u8, rest, "const ")) {
                    in_const = true;
                    if (!is_main) try constants(a, &given, rest["const ".len..]);
                } else try given.append(a, try declared(rest));
            } else if (in_const and !is_main) try constants(a, &given, line);
            if (in_const and std.mem.endsWith(u8, line, ";")) in_const = false;
        }
        in_template = endsIn(line, in_template);
        try out.print(a, "{s}\n", .{line});
    }
    if (in_template or in_const) return error.Unknown;
    if (!is_main) try out.print(a, "return {{ {s} }};\n}})();\n", .{try std.mem.join(a, ", ", given.items)});
}

/// `import { a, b as c } from "./x.js";` or `import * as x from "./x.js";`
fn import(a: std.mem.Allocator, out: *std.ArrayList(u8), line: []const u8) Error!void {
    const what, const from = std.mem.cut(u8, line["import ".len..], " from \"./") orelse return error.Unknown;
    const module = std.mem.cutSuffix(u8, from, ".js\";") orelse return error.Unknown;
    if (std.mem.cutPrefix(u8, what, "* as ")) |as| return out.print(a, "const {s} = ${s};\n", .{ as, module });
    if (what[0] != '{') return error.Unknown;
    const names = try std.mem.replaceOwned(u8, a, what, " as ", ": ");
    try out.print(a, "const {s} = ${s};\n", .{ names, module });
}

/// Whether a line ends within a template, when it starts within one or not.
fn endsIn(line: []const u8, template: bool) bool {
    var quote: u8 = if (template) '`' else 0;
    var i: usize = 0;
    while (i < line.len) : (i += 1) switch (line[i]) {
        '\\' => i += 1,
        '"', '`' => |c| quote = if (quote == 0) c else if (quote == c) 0 else quote,
        else => {},
    };
    return quote == '`';
}

/// The name of a function or class.
fn declared(text: []const u8) Error![]const u8 {
    for ([_][]const u8{ "function ", "async function ", "class " }) |kind| {
        const rest = std.mem.cutPrefix(u8, text, kind) orelse continue;
        return rest[0 .. std.mem.findAny(u8, rest, "( {") orelse return error.Unknown];
    }
    return error.Unknown;
}

/// The names of `a = 1, b = 2,`, whose values have no commas.
fn constants(a: std.mem.Allocator, given: *std.ArrayList([]const u8), text: []const u8) Error!void {
    var parts = std.mem.splitScalar(u8, std.mem.trim(u8, text, ",;"), ',');
    while (parts.next()) |part| {
        const name, _ = std.mem.cut(u8, std.mem.trim(u8, part, " "), " = ") orelse return error.Unknown;
        for (name) |c| if (!std.ascii.isAlphanumeric(c) and c != '_') return error.Unknown;
        try given.append(a, name);
    }
}

test "scripts become one" {
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    const a = arena.allocator();
    var out: std.ArrayList(u8) = .empty;
    try pack(a, &out, "one",
        \\// What it does.
        \\export const first = 1, second = 2,
        \\  third = 3;
        \\const own = `a
        \\  // kept`;
        \\export function go(x) {
        \\  // Why.
        \\  return x === "`";
        \\}
    , false);
    try pack(a, &out, "main",
        \\import * as one from "./one.js";
        \\import { go as run, first } from "./one.js";
        \\export class Failed extends Error {}
    , true);
    try std.testing.expectEqualStrings(
        \\const $one = (() => {
        \\const first = 1, second = 2,
        \\third = 3;
        \\const own = `a
        \\  // kept`;
        \\function go(x) {
        \\return x === "`";
        \\}
        \\return { first, second, third, go };
        \\})();
        \\const one = $one;
        \\const { go: run, first } = $one;
        \\export class Failed extends Error {}
        \\
    , out.items);
    try std.testing.expectError(error.Unknown, pack(a, &out, "bad", "export default 1;", false));
    try std.testing.expectError(error.Unknown, pack(a, &out, "bad", "import \"other\";", false));
}
