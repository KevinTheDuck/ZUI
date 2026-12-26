//! The values CSS transitions interpolate, one group per `Transition.Props` flag: read from a
//! `Computed`, mixed between two snapshots, and written back into a copy of one.

const std = @import("std");
const core = @import("core");
const v = @import("values.zig");
const Computed = @import("Computed.zig");
const Style = @import("Style.zig");
const Color = core.Color;
const Length = v.Length;
const Sides = Computed.Sides;

const Animated = @This();

pub const Prop = enum { background, border, color, opacity, visibility, transform, shadow, width, height, inset, padding, margin, gap, radius, dash_offset, flex_grow, flex_shrink, display };
pub const count = @typeInfo(Prop).@"enum".field_names.len;

/// Whether `p` changes layout while it moves, rather than only paint.
pub fn affectsLayout(p: Prop) bool {
    return switch (p) {
        .border, .width, .height, .inset, .padding, .margin, .gap, .flex_grow, .flex_shrink, .display => true,
        else => false,
    };
}

/// The properties a style sets, as a keyframe gives them.
pub fn specified(s: *const Style) std.EnumSet(Prop) {
    var out: std.EnumSet(Prop) = .empty;
    if (s.background != null) out.insert(.background);
    if (anySet(s.border.width) or anySet(s.border.color)) out.insert(.border);
    if (s.color != null) out.insert(.color);
    if (s.opacity != null) out.insert(.opacity);
    if (s.visibility != null) out.insert(.visibility);
    if (s.stroke_dashoffset != null) out.insert(.dash_offset);
    if (s.transform != null) out.insert(.transform);
    if (s.shadow != null) out.insert(.shadow);
    if (s.width != null) out.insert(.width);
    if (s.height != null) out.insert(.height);
    if (anySet(s.inset)) out.insert(.inset);
    if (anySet(s.padding)) out.insert(.padding);
    if (anySet(s.margin)) out.insert(.margin);
    if (s.gap != null or s.row_gap != null or s.column_gap != null) out.insert(.gap);
    if (anySet(s.radius)) out.insert(.radius);
    if (s.flex_grow != null) out.insert(.flex_grow);
    if (s.flex_shrink != null) out.insert(.flex_shrink);
    if (s.display != null) out.insert(.display);
    return out;
}

fn anySet(x: anytype) bool {
    inline for (@typeInfo(@TypeOf(x)).@"struct".field_names) |name| if (@field(x, name) != null) return true;
    return false;
}

pub fn covers(props: v.Transition.Props, p: Prop) bool {
    return switch (p) {
        inline else => |t| @field(props, @tagName(t)),
    };
}

pub const max_layers = 8;
pub const max_shadows = 8;

/// The colors of a background's solid layers. Gradient and image layers do not interpolate,
/// as `background-image` does not in CSS; the target's are shown.
pub const Fills = struct {
    n: u8 = 0,
    solid: u8 = 0,
    colors: [max_layers]Color = @splat(.transparent),
};

pub const Shadows = struct {
    /// More than `max_shadows`: they jump instead of moving, and only the first ones show
    /// until the motion is over.
    n: u8 = 0,
    items: [max_shadows]Computed.Shadow = @splat(.{ .x = 0, .y = 0, .blur = 0, .spread = 0, .color = .transparent, .inset = false }),
};

pub const Border = struct {
    width: Sides(f32) = .all(0),
    color: Sides(Color) = .all(.transparent),
};

background: Fills = .{},
border: Border = .{},
color: Color = .transparent,
opacity: f32 = 1,
visibility: v.Visibility = .visible,
dash_offset: f32 = 0,
transform: Computed.Transform = .{},
shadow: Shadows = .{},
width: Length = .auto_,
height: Length = .auto_,
inset: Sides(Length) = .all(.auto_),
padding: Sides(Length) = .all(.zero),
margin: Sides(Length) = .all(.zero),
gap: [2]Length = .{ .zero, .zero },
radius: [4]Length = @splat(.zero),
flex_grow: f32 = 0,
flex_shrink: f32 = 1,
display: v.Display = .block,

pub fn of(c: *const Computed) Animated {
    var a: Animated = .{
        .border = .{ .width = c.border, .color = c.border_color },
        .color = c.color,
        .opacity = c.opacity,
        .visibility = c.visibility,
        .dash_offset = c.stroke_dashoffset,
        .transform = c.transform,
        .width = c.width,
        .height = c.height,
        .inset = c.inset,
        .padding = c.padding,
        .margin = c.margin,
        .gap = .{ c.row_gap, c.column_gap },
        .radius = c.radius,
        .flex_grow = c.flex_grow,
        .flex_shrink = c.flex_shrink,
        .display = c.display,
    };
    if (c.background.len <= max_layers) {
        a.background.n = @intCast(c.background.len);
        for (c.background, 0..) |f, i| if (f == .solid) {
            a.background.solid |= @as(u8, 1) << @intCast(i);
            a.background.colors[i] = f.solid;
        };
    } else a.background.n = max_layers + 1;
    if (c.shadows.len <= max_shadows) {
        a.shadow.n = @intCast(c.shadows.len);
        @memcpy(a.shadow.items[0..c.shadows.len], c.shadows);
    } else {
        a.shadow.n = max_shadows + 1;
        a.shadow.items = c.shadows[0..max_shadows].*;
    }
    return a;
}

pub fn eql(p: Prop, a: *const Animated, b: *const Animated) bool {
    return switch (p) {
        inline else => |t| std.meta.eql(@field(a, @tagName(t)), @field(b, @tagName(t))),
    };
}

/// Whether `p` can move between `a` and `b` rather than jump: `auto` lengths, different
/// background layers and unmatched inset shadows jump, as they do in CSS.
pub fn interpolable(p: Prop, a: *const Animated, b: *const Animated) bool {
    return switch (p) {
        inline else => |t| canMix(@TypeOf(@field(a, @tagName(t))), @field(a, @tagName(t)), @field(b, @tagName(t))),
    };
}

/// Sets `p` of `out` to `a` mixed toward `b` by `t`, which may overshoot 0 and 1.
pub fn mix(p: Prop, out: *Animated, a: *const Animated, b: *const Animated, t: f32) void {
    switch (p) {
        inline else => |tag| {
            const name = @tagName(tag);
            @field(out, name) = mixValue(@TypeOf(@field(a, name)), @field(a, name), @field(b, name), t);
        },
    }
}

pub fn copyProp(p: Prop, out: *Animated, from: *const Animated) void {
    switch (p) {
        inline else => |tag| @field(out, @tagName(tag)) = @field(from, @tagName(tag)),
    }
}

/// Writes `p` of `a` into `c`. Backgrounds and shadows are new slices from `arena`.
pub fn apply(p: Prop, a: *const Animated, c: *Computed, arena: std.mem.Allocator) error{OutOfMemory}!void {
    switch (p) {
        .background => {
            const fills = try arena.dupe(Computed.Fill, c.background);
            for (fills, 0..) |*f, i| if (i < max_layers and a.background.solid & (@as(u8, 1) << @intCast(i)) != 0 and f.* == .solid) {
                f.* = .{ .solid = a.background.colors[i] };
            };
            c.background = fills;
        },
        .border => {
            c.border = a.border.width;
            inline for (.{ "top", "right", "bottom", "left" }) |side| @field(c.border, side) = Computed.borderWidth(@field(c.border, side), c.scale);
            c.border_color = a.border.color;
        },
        .color => c.color = a.color,
        .opacity => c.opacity = std.math.clamp(a.opacity, 0, 1),
        .visibility => c.visibility = a.visibility,
        .dash_offset => c.stroke_dashoffset = a.dash_offset,
        .transform => c.transform = a.transform,
        .shadow => {
            const shadows = try arena.dupe(Computed.Shadow, a.shadow.items[0..@min(a.shadow.n, max_shadows)]);
            for (shadows) |*s| s.blur = @max(0, s.blur);
            c.shadows = shadows;
        },
        .width => c.width = notNegative(a.width),
        .height => c.height = notNegative(a.height),
        .inset => c.inset = a.inset,
        .padding => {
            c.padding = a.padding;
            inline for (.{ "top", "right", "bottom", "left" }) |side| @field(c.padding, side) = notNegative(@field(c.padding, side));
        },
        .margin => c.margin = a.margin,
        .gap => {
            c.row_gap = notNegative(a.gap[0]);
            c.column_gap = notNegative(a.gap[1]);
        },
        .radius => for (a.radius, &c.radius) |r, *out| {
            out.* = notNegative(r);
        },
        .flex_grow => c.flex_grow = @max(0, a.flex_grow),
        .flex_shrink => c.flex_shrink = @max(0, a.flex_shrink),
        .display => c.display = a.display,
    }
}

/// An overshooting ease passes the ends; a size it takes below zero is zero.
fn notNegative(l: Length) Length {
    if (l.auto or l.content != .none or l.rel) return l;
    var out = l;
    out.px = @max(0, l.px);
    return out;
}

fn canMix(comptime T: type, a: T, b: T) bool {
    if (T == Length) return !a.auto and !b.auto and a.content == .none and b.content == .none;
    if (T == Fills) return a.n <= max_layers and a.n == b.n and a.solid == b.solid;
    if (T == Shadows) {
        if (a.n > max_shadows or b.n > max_shadows) return false;
        for (0..@min(a.n, b.n)) |i| if (a.items[i].inset != b.items[i].inset) return false;
        return true;
    }
    return switch (@typeInfo(T)) {
        .@"struct" => |s| {
            inline for (s.field_names, s.field_types) |name, F| if (!canMix(F, @field(a, name), @field(b, name))) return false;
            return true;
        },
        .array => {
            for (a, b) |x, y| if (!canMix(@TypeOf(x), x, y)) return false;
            return true;
        },
        else => true,
    };
}

fn mixValue(comptime T: type, a: T, b: T, t: f32) T {
    if (T == f32) return a + (b - a) * t;
    if (T == Color) return mixColor(a, b, t);
    if (T == bool) return if (t < 0.5) a else b;
    // Visible all the way between a visible end and a hidden one, so a box fades out before
    // it hides and shows before it fades in.
    if (T == v.Visibility) return if (t <= 0) a else if (t >= 1) b else if (a == .visible or b == .visible) .visible else a;
    // Shown from the start when it comes from `none`, and until the end when it goes to it.
    if (T == v.Display) {
        if (a == .none) return b;
        if (b == .none) return if (t >= 1) b else a;
        return if (t < 0.5) a else b;
    }
    if (T == Length) return .{ .px = mixValue(f32, a.px, b.px, t), .pct = mixValue(f32, a.pct, b.pct, t), .rel = a.rel or b.rel, .content = if (t < 0.5) a.content else b.content };
    if (T == Fills) {
        var out = b;
        for (0..b.n) |i| out.colors[i] = mixColor(a.colors[i], b.colors[i], t);
        return out;
    }
    if (T == Shadows) {
        // A missing shadow is a transparent one at zero, of the other's kind.
        var out: Shadows = .{ .n = @max(a.n, b.n) };
        for (0..out.n) |i| {
            const x = if (i < a.n) a.items[i] else none(b.items[i]);
            const y = if (i < b.n) b.items[i] else none(a.items[i]);
            out.items[i] = mixValue(Computed.Shadow, x, y, t);
        }
        return out;
    }
    return switch (@typeInfo(T)) {
        .@"struct" => |s| blk: {
            var out: T = undefined;
            inline for (s.field_names, s.field_types) |name, F| @field(out, name) = mixValue(F, @field(a, name), @field(b, name), t);
            break :blk out;
        },
        .array => |arr| blk: {
            var out: T = undefined;
            for (0..arr.len) |i| out[i] = mixValue(arr.child, a[i], b[i], t);
            break :blk out;
        },
        else => @compileError("no interpolation for " ++ @typeName(T)),
    };
}

fn none(like: Computed.Shadow) Computed.Shadow {
    return .{ .x = 0, .y = 0, .blur = 0, .spread = 0, .color = .transparent, .inset = like.inset };
}

/// Premultiplied, as CSS interpolates colors; extrapolation past the ends stays in gamut.
fn mixColor(a: Color, b: Color, t: f32) Color {
    const pa = [4]f32{ a.r * a.a, a.g * a.a, a.b * a.a, a.a };
    const pb = [4]f32{ b.r * b.a, b.g * b.a, b.b * b.a, b.a };
    var m: [4]f32 = undefined;
    for (0..4) |i| m[i] = std.math.clamp(pa[i] + (pb[i] - pa[i]) * t, 0, 1);
    if (m[3] <= 0) return .transparent;
    return .{ .r = @min(1, m[0] / m[3]), .g = @min(1, m[1] / m[3]), .b = @min(1, m[2] / m[3]), .a = m[3] };
}

const testing = std.testing;

test "lengths, colors, transforms and shadows move; auto and mismatched layers jump" {
    var a: Computed = .{ .width = .{ .px = 100 }, .opacity = 0, .color = .hex("#000000"), .transform = .{ .sx = 0.5 } };
    var b: Computed = .{ .width = .{ .px = 200 }, .opacity = 1, .color = .hex("#ffffff"), .transform = .{ .sx = 1 } };
    a.shadows = &.{.{ .x = 0, .y = 4, .blur = 8, .spread = 0, .color = .hex("#000000"), .inset = false }};
    const sa = Animated.of(&a);
    const sb = Animated.of(&b);
    var out = sa;
    for ([_]Prop{ .width, .opacity, .color, .transform, .shadow }) |p| {
        try testing.expect(interpolable(p, &sa, &sb));
        mix(p, &out, &sa, &sb, 0.5);
    }
    try testing.expectEqual(@as(f32, 150), out.width.px);
    try testing.expectEqual(@as(f32, 0.5), out.opacity);
    try testing.expectApproxEqAbs(@as(f32, 0.5), out.color.r, 1e-6);
    try testing.expectEqual(@as(f32, 0.75), out.transform.sx);
    try testing.expectEqual(@as(u8, 1), out.shadow.n);
    try testing.expectEqual(@as(f32, 2), out.shadow.items[0].y);
    try testing.expectEqual(@as(f32, 0.5), out.shadow.items[0].color.a);

    // Fading from transparent keeps the hue, premultiplied.
    const clear = Animated{ .color = .transparent };
    const red = Animated{ .color = .hex("#ff0000") };
    mix(.color, &out, &clear, &red, 0.5);
    try testing.expectEqual(@as(f32, 1), out.color.r);
    try testing.expectEqual(@as(f32, 0.5), out.color.a);

    var c: Computed = .{};
    const auto = Animated.of(&c);
    try testing.expect(!interpolable(.width, &auto, &sb));
    c.background = &.{ .{ .linear = .{ .deg = 0, .stops = &.{}, .repeating = false } }, .{ .solid = .hex("#000000") } };
    const two = Animated.of(&c);
    try testing.expect(!interpolable(.background, &two, &sb));
}

test "a background's solid layers move under unchanged gradients" {
    const sheen: Computed.Fill = .{ .linear = .{ .deg = 180, .stops = &.{}, .repeating = false } };
    var a: Computed = .{ .background = &.{ sheen, .{ .solid = .hex("#000000") } } };
    const b: Computed = .{ .background = &.{ sheen, .{ .solid = .hex("#ffffff") } } };
    const sa = Animated.of(&a);
    const sb = Animated.of(&b);
    try testing.expect(interpolable(.background, &sa, &sb));
    var out = sa;
    mix(.background, &out, &sa, &sb, 0.25);
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    try apply(.background, &out, &a, arena.allocator());
    try testing.expect(a.background[0] == .linear);
    try testing.expectApproxEqAbs(@as(f32, 0.25), a.background[1].solid.r, 1e-6);
}

test "visibility shows all the way between a visible end and a hidden one" {
    const shown: Animated = .{ .visibility = .visible };
    const hidden: Animated = .{ .visibility = .hidden };
    var out: Animated = .{};
    for ([_]f32{ 0.01, 0.5, 0.99 }) |t| {
        mix(.visibility, &out, &shown, &hidden, t);
        try testing.expectEqual(v.Visibility.visible, out.visibility);
        mix(.visibility, &out, &hidden, &shown, t);
        try testing.expectEqual(v.Visibility.visible, out.visibility);
    }
    mix(.visibility, &out, &shown, &hidden, 1);
    try testing.expectEqual(v.Visibility.hidden, out.visibility);
    mix(.visibility, &out, &hidden, &shown, 0);
    try testing.expectEqual(v.Visibility.hidden, out.visibility);
}

test "display shows all the way from none and to none, and flips halfway otherwise" {
    const shown: Animated = .{ .display = .flex };
    const gone: Animated = .{ .display = .none };
    var out: Animated = .{};
    for ([_]f32{ 0, 0.01, 0.5, 0.99 }) |t| {
        mix(.display, &out, &gone, &shown, t);
        try testing.expectEqual(v.Display.flex, out.display);
        mix(.display, &out, &shown, &gone, t);
        try testing.expectEqual(v.Display.flex, out.display);
    }
    mix(.display, &out, &shown, &gone, 1);
    try testing.expectEqual(v.Display.none, out.display);
    const grid: Animated = .{ .display = .grid };
    mix(.display, &out, &shown, &grid, 0.4);
    try testing.expectEqual(v.Display.flex, out.display);
    mix(.display, &out, &shown, &grid, 0.6);
    try testing.expectEqual(v.Display.grid, out.display);
}

test "an ease that overshoots takes no size, border or opacity below zero" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const big: Computed = .{ .width = .{ .px = 10 }, .opacity = 1, .border = .{ .top = 2, .right = 2, .bottom = 2, .left = 2 } };
    const none_left: Computed = .{ .width = .{ .px = 0 }, .opacity = 0, .border = .{ .top = 0, .right = 0, .bottom = 0, .left = 0 } };
    const from = Animated.of(&big);
    const to = Animated.of(&none_left);
    var out = to;
    var c: Computed = .{};
    for ([_]Prop{ .width, .opacity, .border }) |p| {
        mix(p, &out, &from, &to, 1.3);
        try apply(p, &out, &c, arena.allocator());
    }
    try testing.expectEqual(@as(f32, 0), c.width.px);
    try testing.expectEqual(@as(f32, 0), c.opacity);
    try testing.expectEqual(@as(f32, 0), c.border.top);
}
