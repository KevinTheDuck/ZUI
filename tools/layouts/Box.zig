//! A box of a random layout: what its style says, once for ZUI and once for a browser.

const std = @import("std");
const zui = @import("zui");

const Style = zui.Style;
const Box = @This();

props: []const Prop,
kids: []const Box = &.{},

pub const Value = union(enum) {
    px: i32,
    pct: i32,
    num: f32,
    auto,
    /// The name of one of the property's enum values.
    word: []const u8,
    tracks: []const zui.style.Track,
};

pub const Name = enum {
    display,
    position,
    left,
    top,
    right,
    bottom,
    width,
    height,
    min_width,
    min_height,
    max_width,
    max_height,
    margin_left,
    margin_top,
    margin_right,
    margin_bottom,
    padding_left,
    padding_top,
    padding_right,
    padding_bottom,
    border_width,
    box_sizing,
    aspect_ratio,
    overflow,
    flex_direction,
    flex_wrap,
    flex_grow,
    flex_shrink,
    flex_basis,
    justify_content,
    align_content,
    align_items,
    align_self,
    justify_items,
    justify_self,
    gap,
    grid_template_columns,
    grid_template_rows,
    grid_column_span,
    text_align,
};

pub const Prop = struct { name: Name, value: Value };

pub fn style(b: Box) Style {
    var s: Style = .{};
    for (b.props) |p| switch (p.name) {
        .left, .top, .right, .bottom => |n| set(&s.inset, side(n), p.value),
        .margin_left, .margin_top, .margin_right, .margin_bottom => |n| set(&s.margin, side(n), p.value),
        .padding_left, .padding_top, .padding_right, .padding_bottom => |n| set(&s.padding, side(n), p.value),
        .border_width => s.border = .all(.px(@floatFromInt(p.value.px)), .of(.black)),
        .grid_column_span => s.grid_column = .{ .span = @trunc(p.value.num) },
        inline else => |n| {
            const T = @typeInfo(@TypeOf(@field(s, @tagName(n)))).optional.child;
            @field(s, @tagName(n)) = switch (@typeInfo(T)) {
                .@"enum" => std.meta.stringToEnum(T, p.value.word).?,
                .float => p.value.num,
                .pointer => p.value.tracks,
                else => length(p.value),
            };
        },
    };
    return s;
}

const Side = enum { left, top, right, bottom };

fn side(n: Name) Side {
    const name = @tagName(n);
    return std.meta.stringToEnum(Side, name[if (std.mem.lastIndexOfScalar(u8, name, '_')) |i| i + 1 else 0..]).?;
}

fn set(edges: anytype, at: Side, v: Value) void {
    switch (at) {
        inline else => |s| @field(edges, @tagName(s)) = length(v),
    }
}

fn length(v: Value) zui.style.Len {
    return switch (v) {
        .px => |n| .px(@floatFromInt(n)),
        .pct => |n| .pct(@floatFromInt(n)),
        .auto => .auto,
        else => unreachable,
    };
}

pub fn writeHtml(b: Box, w: *std.Io.Writer) std.Io.Writer.Error!void {
    return b.writeIn(w, "block");
}

fn isAbsolute(b: Box) bool {
    return for (b.props) |p| {
        if (p.name == .position) break std.mem.eql(u8, p.value.word, "absolute");
    } else false;
}

fn writeIn(b: Box, w: *std.Io.Writer, parent: []const u8) std.Io.Writer.Error!void {
    try w.writeAll("<div style=\"");
    var display: []const u8 = "block";
    for (b.props) |p| {
        if (p.name == .display) display = p.value.word;
    }
    for (b.props) |p| {
        // Browsers take these in blocks too, which ZUI does not.
        const skip = switch (p.name) {
            .justify_self => !std.mem.eql(u8, parent, "grid") and !b.isAbsolute(),
            .justify_items, .align_content => std.mem.endsWith(u8, display, "block"),
            else => false,
        };
        if (skip) continue;
        if (p.name == .grid_column_span) {
            try w.print("grid-column:span {d};", .{p.value.num});
            continue;
        }
        try kebab(w, @tagName(p.name));
        try w.writeByte(':');
        switch (p.value) {
            .px => |n| try w.print("{d}px", .{n}),
            .pct => |n| try w.print("{d}%", .{n}),
            .num => |n| try w.print("{d}", .{n}),
            .auto => try w.writeAll("auto"),
            // ZUI's default, as which it stretches all but boxes with an aspect ratio.
            .word => |s| if (std.mem.eql(u8, s, "stretch") and p.name != .align_content and p.name != .justify_content) try w.writeAll("normal") else {
                // ZUI's are the browser's flex ones, which a grid takes for its own.
                if (std.mem.eql(u8, s, "start") or std.mem.eql(u8, s, "end")) try w.writeAll("flex-");
                try kebab(w, s);
            },
            .tracks => |list| for (list) |t| switch (t) {
                .fr => |f| try w.print("{d}fr ", .{f}),
                .len => |l| try w.print("{d}px ", .{l.calc.px}),
                inline else => |_, tag| {
                    try kebab(w, @tagName(tag));
                    try w.writeByte(' ');
                },
            },
        }
        try w.writeByte(';');
    }
    try w.writeAll("\">");
    for (b.kids) |k| try k.writeIn(w, display);
    try w.writeAll("</div>");
}

fn kebab(w: *std.Io.Writer, name: []const u8) !void {
    for (name) |c| try w.writeByte(if (c == '_') '-' else c);
}

pub fn element(b: Box, cx: *zui.RenderCx) *zui.Element {
    const e = zui.ui.div(cx, .{ .style = b.style() });
    for (b.kids) |k| e.add(k.element(cx));
    return e;
}

/// How much there is to it, for finding the smallest that still shows a difference.
pub fn weight(b: Box) usize {
    var n: usize = 1 + b.props.len;
    for (b.kids) |k| n += k.weight();
    return n;
}

/// Every box one step simpler than this one: without one property, without one child, or one
/// child for itself.
pub fn simpler(b: Box, arena: std.mem.Allocator, out: *std.ArrayList(Box)) std.mem.Allocator.Error!void {
    for (b.kids) |k| try out.append(arena, k);
    for (0..b.kids.len) |i| try out.append(arena, .{ .props = b.props, .kids = try without(Box, arena, b.kids, i) });
    for (0..b.props.len) |i| try out.append(arena, .{ .props = try without(Prop, arena, b.props, i), .kids = b.kids });
    for (b.kids, 0..) |k, i| {
        var inner: std.ArrayList(Box) = .empty;
        try k.simpler(arena, &inner);
        for (inner.items) |x| {
            const kids = try arena.dupe(Box, b.kids);
            kids[i] = x;
            try out.append(arena, .{ .props = b.props, .kids = kids });
        }
    }
}

fn without(comptime T: type, arena: std.mem.Allocator, list: []const T, i: usize) ![]const T {
    return std.mem.concat(arena, T, &.{ list[0..i], list[i + 1 ..] });
}
