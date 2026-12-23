//! Input as a file cut short, corrupted or written by hand has it: a good one with a few of its
//! bytes changed, dropped, repeated, or replaced by pieces that mean something.

const std = @import("std");

pub fn damaged(arena: std.mem.Allocator, r: std.Random, good: []const u8, pieces: []const []const u8) ![]u8 {
    var out: std.ArrayList(u8) = .empty;
    try out.appendSlice(arena, good);
    for (0..r.intRangeAtMost(usize, 1, 6)) |_| {
        const n = out.items.len;
        if (n == 0) {
            try out.appendSlice(arena, pieces[r.uintLessThan(usize, pieces.len)]);
            continue;
        }
        const at = r.uintLessThan(usize, n);
        const len = r.uintAtMost(usize, @min(n - at, 40));
        switch (r.uintLessThan(u8, 6)) {
            0 => out.items[at] = r.int(u8),
            1 => out.shrinkRetainingCapacity(at),
            2 => try out.insertSlice(arena, at, pieces[r.uintLessThan(usize, pieces.len)]),
            3 => out.items[at] ^= @as(u8, 1) << r.int(u3),
            4 => try out.insertSlice(arena, r.uintAtMost(usize, n), try arena.dupe(u8, out.items[at..][0..len])),
            else => try out.replaceRange(arena, at, len, ""),
        }
    }
    return out.items;
}

pub const markdown = "# Hi *there*\n\n> [!NOTE]\n> a **b** `c`\n\n1. x\n   - [ ] y\n\n| a | b |\n|:-|-:|\n| 1 | 2 |\n\n```zig\nconst x = 1;\n```\n\n<a href=\"x\">k</a> [l](u \"t\") ![i](p) www.a.com ~~s~~ -- \"q\"\n\n***\n&amp; é 日本 👩‍👩‍👧\n";
pub const markdown_pieces = [_][]const u8{ "**", "`", "```", "|", "\n", "> ", "- ", "[", "](", "<", "\t", "\\", "&#x110000;", "&#0;", "\r", "\x00", "\xff", "$$", "[^1]", "~~~", "    ", "1. " };

pub const svg = "<svg viewBox=\"0 0 24 24\" width=\"2em\"><style>.a>b,#c{fill:red;stroke:rgb(1,2,3)}</style><defs><g id=\"c\"><path class=\"a\" d=\"" ++ path ++ "\"/></g></defs><use href=\"#c\" x=\"3\"/><rect x=\"1\" y=\"2\" width=\"3\" height=\"4\" rx=\"1\" transform=\"rotate(3 1 2) scale(2) matrix(1 0 0 1 2 3)\"/><circle r=\"3\" style=\"opacity:.5\"/><polygon points=\"1,2 3,4 5,6\"/><text x=\"1\" dy=\"1em\">a<tspan>b</tspan></text></svg>";
pub const path = "M1 1l2 2h3v4c1 1 2 2 3 3s1 1 2 2q1 1 2 2t1 1a5 5 0 1 0 3 3z";
pub const svg_pieces = [_][]const u8{ "<g>", "</g>", "<use href=\"#c\"/>", "id=\"c\"", "1e39", "-1e-39", "nan", "inf", "99999999999999999999", "\"", "<!--", "<![CDATA[", "&#x110000;", "&", "%", "var(--x)", "calc(", "<svg", "transform=\"scale(0)\"", "stroke-dasharray=\"0 0\"", "stroke-dasharray=\"1e-9\"" };

pub const code = "const std = @import(\"std\"); // c\nfn a(x: u32) !void { return 'a' ++ \"\\n\" ++ 0x1f; }\n/* b */ `t${x}` <a b=\"c\">d</a> \"\"\"py\"\"\" #inc r#\"x\"# @x { color: #fff }\n";
pub const code_pieces = [_][]const u8{ "\"", "'", "`", "/*", "*/", "\"\"\"", "${", "}", "\\", "r#\"", "<!--", "\n", "\x00", "\xff", "é" };

pub const images = [_][]const u8{ @embedFile("seeds/a.png"), @embedFile("seeds/a.jpg"), @embedFile("seeds/a.bmp"), @embedFile("seeds/a.tga"), @embedFile("seeds/three.gif"), @embedFile("seeds/three.webp"), @embedFile("seeds/half.webp") };
pub const image_pieces = [_][]const u8{ "\xff\xd9", "\x00\x00\x00\x00", "\xff\xff" };

pub const colors = [_][]const u8{ "#aabbcc", "rgb(1, 2, 3 / 50%)", "hsl(120deg 50% 50%)", "rgba(1,2,3,.5)", "oklch(50% 0.1 20)", "color-mix(in srgb, red 20%, blue)" };
pub const color_pieces = [_][]const u8{ "(", ")", "%", ",", "1e99", "nan", "-" };
pub const keys = [_][]const u8{ "ctrl-shift-f12", "alt-é", "cmd-space" };
pub const key_pieces = [_][]const u8{ "-", "f99", "é", "f", "space" };

/// Text as people type and paste it, and as broken programs send it.
pub const typed = [_][]const u8{ "a", " ", "é", "e\u{301}", "👩‍👩‍👧", "🇫🇷", "日本", "\n", "\r\n", "\t", "word word", "a longer run of words that wraps", "שלום", "\xff", "\xe2\x82", "" };
