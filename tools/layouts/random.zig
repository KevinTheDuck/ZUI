//! Random boxes with every layout property ZUI and a browser share.

const std = @import("std");
const Box = @import("Box.zig");

const Track = @import("zui").style.Track;

pub const Kind = enum { flex, grid, block, inline_boxes, positioned, mixed };

const Gen = struct {
    arena: std.mem.Allocator,
    r: std.Random,
    kind: Kind,
    all: bool,
    props: std.ArrayList(Box.Prop) = .empty,

    fn chance(g: *Gen, percent: u8) bool {
        return g.r.uintLessThan(u8, 100) < percent;
    }

    fn put(g: *Gen, name: Box.Name, value: Box.Value) !void {
        try g.props.append(g.arena, .{ .name = name, .value = value });
    }

    fn word(g: *Gen, name: Box.Name, from: []const []const u8) ![]const u8 {
        const s = from[g.r.uintLessThan(usize, from.len)];
        try g.put(name, .{ .word = s });
        return s;
    }

    fn len(g: *Gen, name: Box.Name, lo: i32, hi: i32, percent: bool) !void {
        try g.put(name, if (percent and g.chance(25)) .{ .pct = g.r.intRangeAtMost(i32, 1, 10) * 10 } else .{ .px = g.r.intRangeAtMost(i32, lo, hi) });
    }

    fn display(g: *Gen, leaf: bool) []const u8 {
        const from: []const []const u8 = switch (g.kind) {
            .flex => &.{"flex"},
            .grid => &.{"grid"},
            .block => &.{"block"},
            .inline_boxes => &.{ "block", "inline_block", "inline_block", "inline_flex" },
            .positioned => &.{ "block", "flex", "grid" },
            .mixed => &.{ "block", "flex", "flex", "grid", "inline_block" },
        };
        if (leaf and g.kind != .inline_boxes) return "block";
        return from[g.r.uintLessThan(usize, from.len)];
    }

    fn box(g: *Gen, depth: u32, parent: []const u8) std.mem.Allocator.Error!Box {
        const leaf = depth >= 3 or (depth > 0 and g.chance(45));
        const outer = g.props;
        g.props = .empty;
        const disp = g.display(leaf);
        try g.put(.display, .{ .word = disp });
        const flex = std.mem.endsWith(u8, disp, "flex");
        const grid = std.mem.eql(u8, disp, "grid");

        if (g.chance(if (leaf) 85 else 35)) try g.len(.width, 5, 180, true);
        if (leaf and g.chance(10) and (g.all or !std.mem.eql(u8, parent, "grid"))) try g.put(.aspect_ratio, .{ .num = 1.5 }) else if (g.chance(if (leaf) 85 else 30)) try g.len(.height, 5, 120, true);
        if (g.chance(15)) try g.len(.min_width, 0, 120, true);
        if (g.chance(15)) try g.len(.max_width, 20, 200, true);
        if (g.chance(10)) try g.len(.min_height, 0, 80, false);
        if (g.chance(10)) try g.len(.max_height, 10, 150, false);
        if (g.chance(25)) try g.len(.padding_left, 0, 20, false);
        if (g.chance(25)) try g.len(.padding_top, 0, 20, false);
        if (g.chance(20)) try g.len(.padding_right, 0, 20, true);
        if (g.chance(10)) try g.len(.padding_bottom, 0, 20, false);
        if (g.chance(20)) try g.len(.margin_left, -10, 20, false) else if (g.chance(10)) try g.put(.margin_left, .auto);
        if (g.chance(20)) try g.len(.margin_top, -10, 20, false) else if (g.chance(5)) try g.put(.margin_top, .auto);
        if (g.chance(15)) try g.len(.margin_bottom, -10, 20, false);
        if (g.chance(10)) try g.put(.margin_right, .auto);
        if (g.chance(10)) try g.put(.border_width, .{ .px = 2 });
        if (g.chance(10)) try g.put(.box_sizing, .{ .word = "content_box" });
        if (g.chance(8)) try g.put(.overflow, .{ .word = "hidden" });

        const spread = [_][]const u8{ "start", "end", "center", "space_between", "space_around", "space_evenly" };
        const lined = [_][]const u8{ "start", "end", "center", "stretch" };
        if (flex) {
            if (g.chance(60)) _ = try g.word(.flex_direction, &.{ "row", "column", "row_reverse", "column_reverse" });
            if (g.chance(40)) _ = try g.word(.flex_wrap, &.{ "wrap", "wrap", "wrap_reverse" });
        }
        if (grid) {
            const tracks = try g.arena.alloc(Track, g.r.intRangeAtMost(usize, 1, 3));
            for (tracks) |*t| t.* = switch (g.r.uintLessThan(u8, 6)) {
                0 => .{ .fr = 1 },
                1 => .{ .fr = 2 },
                2 => .auto,
                3 => .min_content,
                4 => .max_content,
                else => .px(60),
            };
            try g.put(.grid_template_columns, .{ .tracks = tracks });
            if (g.chance(20)) try g.put(.grid_template_rows, .{ .tracks = try g.arena.dupe(Track, &.{ .px(30), .auto }) });
        }
        if (flex or grid) {
            if (g.chance(40)) try g.len(.gap, 0, 16, false);
            if (g.chance(50)) _ = try g.word(.justify_content, &spread);
            if (g.chance(50)) _ = try g.word(.align_items, &lined);
            if (g.chance(20)) _ = try g.word(.align_content, &(spread ++ .{"stretch"}));
            if (grid and g.chance(20)) _ = try g.word(.justify_items, &lined);
        } else if (g.kind == .inline_boxes and g.chance(20)) _ = try g.word(.text_align, &.{ "center", "right" });

        if (std.mem.endsWith(u8, parent, "flex")) {
            if (g.chance(30)) try g.put(.flex_grow, .{ .num = ([_]f32{ 0.5, 1, 2 })[g.r.uintLessThan(usize, 3)] });
            if (g.chance(30)) try g.put(.flex_shrink, .{ .num = ([_]f32{ 0, 0.5, 2 })[g.r.uintLessThan(usize, 3)] });
            if (g.chance(20)) try g.len(.flex_basis, 0, 150, true);
        } else if (std.mem.eql(u8, parent, "grid")) {
            if (g.chance(15)) try g.put(.grid_column_span, .{ .num = 2 });
            if (g.chance(15)) _ = try g.word(.justify_self, &lined);
        }
        if (!std.mem.endsWith(u8, parent, "block") and g.chance(15)) _ = try g.word(.align_self, &lined);
        if (g.kind == .positioned and depth > 0 and g.chance(45)) {
            _ = try g.word(.position, &.{ "absolute", "relative" });
            if (g.chance(50)) try g.len(.left, -10, 60, true);
            if (g.chance(50)) try g.len(.top, -10, 60, true);
            if (g.chance(40)) try g.len(.right, -10, 60, false);
            if (g.chance(40)) try g.len(.bottom, -10, 60, false);
        }
        const props = g.props.items;
        g.props = outer;
        if (leaf) return .{ .props = props };
        const kids = try g.arena.alloc(Box, g.r.intRangeAtMost(usize, 1, 4));
        for (kids) |*k| k.* = try g.box(depth + 1, disp);
        return .{ .props = props, .kids = kids };
    }
};

pub fn box(arena: std.mem.Allocator, kind: Kind, seed: u64, all: bool) !Box {
    var prng: std.Random.DefaultPrng = .init(seed);
    var g: Gen = .{ .arena = arena, .r = prng.random(), .kind = kind, .all = all };
    return g.box(0, "block");
}
