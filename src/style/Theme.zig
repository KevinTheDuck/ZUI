//! The values of an app's tokens (its CSS custom properties), indexed by token. An app composes
//! a theme from parts that switch on their own: a palette per pack and mode, radii per corner
//! setting, sizes per font-size setting, and the density factor `--d`.

const core = @import("core");
const anim = @import("anim");
const values = @import("values.zig");

const Theme = @This();

colors: []const core.Color = &.{},
/// Logical pixels.
lengths: []const f32 = &.{},
easings: []const anim.Easing = &.{},
/// Family stacks, as `font-family` lists them.
fonts: []const []const []const u8 = &.{},
shadows: []const []const values.Shadow = &.{},
paints: []const []const values.Paint = &.{},
/// `--d`: the factor `Len.d` lengths scale by.
density: f32 = 1,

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
