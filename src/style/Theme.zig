//! The values of an app's tokens (its CSS custom properties), indexed by token. An app composes
//! a theme from parts that switch on their own: a palette per pack and mode, radii per corner
//! setting, sizes per font-size setting, and the density factor `--d`.

const std = @import("std");
const core = @import("core");
const anim = @import("anim");
const values = @import("values.zig");

const Theme = @This();

/// The theme colors of an app that sets none.
pub const light: values.Colors = .{
    .background = .hex("#f7f7f8"),
    .text = .hex("#1b1b1f"),
    .muted = .hex("#6b6b75"),
    .surface = .hex("#ffffff"),
    .border = .hex("#d4d4da"),
    .accent = .hex("#2f63d1"),
    .on_accent = .hex("#ffffff"),
    .danger = .hex("#c93636"),
    .success = .hex("#3fae6a"),
    .warning = .hex("#d99a2b"),
};
pub const dark: values.Colors = .{
    .background = .hex("#121215"),
    .text = .hex("#e8e8ea"),
    .muted = .hex("#9a9aa3"),
    .surface = .hex("#1d1d22"),
    .border = .hex("#34343c"),
    .accent = .hex("#4f7fe0"),
    .on_accent = .hex("#ffffff"),
    .danger = .hex("#d84a4a"),
    .success = .hex("#3fae6a"),
    .warning = .hex("#d99a2b"),
};

/// What the lists hold is not copied: it must outlive the theme's use, as constants do.
colors: []const core.Color = &.{},
/// Logical pixels.
lengths: []const f32 = &.{},
easings: []const anim.Easing = &.{},
/// Family stacks, as `font-family` lists them.
fonts: []const []const []const u8 = &.{},
shadows: []const []const values.Shadow = &.{},
paints: []const []const values.Paint = &.{},
/// What `.color = .muted` and the like are now.
named: std.EnumArray(values.ColorName, core.Color) = .init(blk: {
    var out: std.enums.EnumFieldStruct(values.ColorName, core.Color, null) = undefined;
    for (std.enums.values(values.ColorName)) |n| @field(out, @tagName(n)) = @field(light, @tagName(n)).color;
    break :blk out;
}),
/// `--d`: the factor `Len.d` lengths scale by.
density: f32 = 1,
/// Optional viewport scrollbar styling overriding the built-in default.
viewport_scrollbar: ?values.Scrollbar = null,

/// Comptime-checked array mapping every enum variant in `Enum` to a value `V` in tag order,
/// suitable for initializing `colors`, `lengths`, etc. without brittle manual indexing.
pub fn enumValues(comptime Enum: type, comptime V: type, init: std.enums.EnumFieldStruct(Enum, V, null)) [std.EnumArray(Enum, V).len]V {
    return std.EnumArray(Enum, V).init(init).values;
}

/// Token values that replace a theme's, as a root attribute rule (`.app[data-theme='light']`)
/// replaces custom properties; `tools/csszig` writes them.
pub const Overlay = struct {
    colors: []const struct { values.ColorToken, core.Color } = &.{},
    lengths: []const struct { values.LenToken, f32 } = &.{},
    easings: []const struct { values.EaseToken, anim.Easing } = &.{},
    fonts: []const struct { values.FontToken, []const []const u8 } = &.{},
    shadows: []const struct { values.ShadowToken, []const values.Shadow } = &.{},
    paints: []const struct { values.PaintToken, []const values.Paint } = &.{},
    density: ?f32 = null,
};

pub fn color(self: *const Theme, t: values.ColorToken) core.Color {
    return self.colors[@backingInt(t)];
}

pub fn length(self: *const Theme, t: values.LenToken) f32 {
    return self.lengths[@backingInt(t)];
}

pub fn easing(self: *const Theme, t: values.EaseToken) anim.Easing {
    return self.easings[@backingInt(t)];
}

pub fn font(self: *const Theme, t: values.FontToken) []const []const u8 {
    return self.fonts[@backingInt(t)];
}

pub fn shadow(self: *const Theme, t: values.ShadowToken) []const values.Shadow {
    return self.shadows[@backingInt(t)];
}

pub fn paint(self: *const Theme, t: values.PaintToken) []const values.Paint {
    return self.paints[@backingInt(t)];
}

test "enumValues maps enum tokens safely at comptime" {
    const MyColors = enum(u16) { bg, panel, accent };
    const table = Theme.enumValues(MyColors, core.Color, .{
        .accent = .hex("#4080ff"),
        .bg = .hex("#101010"),
        .panel = .hex("#202020"),
    });
    const t: Theme = .{ .colors = &table };
    try std.testing.expect(t.color(.from(MyColors.bg)).eql8(.hex("#101010")));
    try std.testing.expect(t.color(.from(MyColors.accent)).eql8(.hex("#4080ff")));
}
