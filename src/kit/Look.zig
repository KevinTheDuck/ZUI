//! How the kit's components look: a style for each part, made from a palette at comptime.
//! A palette can name the app's theme tokens (`.accent = .{ .token = .from(C.accent) }`), so
//! components follow the app's theme and its transitions. Install one with `kit.use`; until
//! then components look as `Look.dark`.

const style = @import("style");
const scene = @import("scene");

const Style = style.Style;
const ColorRef = style.ColorRef;
const Len = style.Len;

const Look = @This();

button: Style,
variant: Variants,
size: Sizes,
/// What `size` adds to a button that holds only an icon: square.
icon_size: Sizes,
check: Style,
check_box: Style,
radio_dot: Style,
switch_track: Style,
switch_thumb: Style,
segmented: Style,
segment: Style,
/// The 16-unit icons inside a checkbox, checked and mixed.
check_icon: *const scene.Icon = &check_mark,
mixed_icon: *const scene.Icon = &dash,

pub const Variant = enum { primary, secondary, ghost, danger };
pub const Size = enum { sm, md, lg };
pub const Variants = struct { primary: Style, secondary: Style, ghost: Style, danger: Style };
pub const Sizes = struct { sm: Style, md: Style, lg: Style };

pub const Palette = struct {
    text: ColorRef,
    muted: ColorRef,
    /// A control's fill and its border.
    surface: ColorRef,
    border: ColorRef,
    /// An unchecked switch's track, and a segmented control's.
    track: ColorRef,
    /// What sits on a track: a segmented control's picked segment.
    raised: ColorRef,
    accent: ColorRef,
    on_accent: ColorRef,
    danger: ColorRef,
    on_danger: ColorRef,
    /// The focus ring.
    focus: ColorRef,
    shadow: ColorRef = .of(.rgba8(0, 0, 0, 0.3)),
    radius: f32 = 6,
};

pub const dark: Look = .make(.{
    .text = .hex("#e8e8ea"),
    .muted = .hex("#9a9aa3"),
    .surface = .hex("#1d1d22"),
    .border = .hex("#34343c"),
    .track = .hex("#16161a"),
    .raised = .hex("#2c2c33"),
    .accent = .hex("#4f7fe0"),
    .on_accent = .hex("#ffffff"),
    .danger = .hex("#d84a4a"),
    .on_danger = .hex("#ffffff"),
    .focus = .hex("#7aa7ff"),
    .shadow = .of(.rgba8(0, 0, 0, 0.45)),
});

pub const light: Look = .make(.{
    .text = .hex("#1b1b1f"),
    .muted = .hex("#6b6b75"),
    .surface = .hex("#ffffff"),
    .border = .hex("#d4d4da"),
    .track = .hex("#e6e6ea"),
    .raised = .hex("#ffffff"),
    .accent = .hex("#2f63d1"),
    .on_accent = .hex("#ffffff"),
    .danger = .hex("#c93636"),
    .on_danger = .hex("#ffffff"),
    .focus = .hex("#2f63d1"),
    .shadow = .of(.rgba8(0, 0, 0, 0.15)),
});

pub fn make(comptime p: Palette) Look {
    const r = p.radius;
    const quick: []const style.Transition = &.{.{ .props = .{ .background = true, .border = true, .color = true, .shadow = true }, .ms = 120 }};
    const sliding: []const style.Transition = &.{.{ .props = .{ .background = true, .border = true, .transform = true }, .ms = 160, .ease = .{ .easing = .ease_out } }};
    const ring: style.Outline = .{ .width = 2, .color = p.focus, .offset = 2 };
    const focus_ring: *const Style = &.{ .outline = ring };
    const disabled: *const Style = &.{ .opacity = 0.5, .cursor = .not_allowed };
    const strong_border = ColorRef.mixed(p.border, 70, p.muted);
    return .{
        .button = .{
            .name = "kit-button",
            .display = .inline_flex,
            .align_items = .center,
            .justify_content = .center,
            .flex_shrink = 0,
            .radius = .all(.px(r)),
            .border = .all(1, .transparent),
            .weight = 500,
            .white_space = .nowrap,
            .user_select = false,
            .cursor = .pointer,
            .transition = quick,
            .focus_visible = focus_ring,
            .disabled = disabled,
            // A pressed toggle button, whatever its variant.
            .selected = &.{ .background = &.{.color(ColorRef.mixed(p.accent, 22, p.surface))}, .border = .all(1, ColorRef.mixed(p.accent, 55, p.border)), .color = p.text },
        },
        .variant = .{
            .primary = fill(p.accent, p.on_accent, p.accent),
            .secondary = fill(p.surface, p.text, p.border),
            .ghost = .{
                .color = p.text,
                .hover = &.{ .background = &.{.color(ColorRef.mixed(p.text, 8, .transparent))} },
                .active = &.{ .background = &.{.color(ColorRef.mixed(p.text, 14, .transparent))} },
            },
            .danger = fill(p.danger, p.on_danger, p.danger),
        },
        .size = .{
            .sm = .{ .height = .px(28), .padding = .{ .left = .px(10), .right = .px(10) }, .gap = .px(6), .font_size = .px(13) },
            .md = .{ .height = .px(32), .padding = .{ .left = .px(12), .right = .px(12) }, .gap = .px(8), .font_size = .px(14) },
            .lg = .{ .height = .px(40), .padding = .{ .left = .px(16), .right = .px(16) }, .gap = .px(8), .font_size = .px(15) },
        },
        .icon_size = .{
            .sm = .{ .width = .px(28), .padding = .{ .left = .px(0), .right = .px(0) } },
            .md = .{ .width = .px(32), .padding = .{ .left = .px(0), .right = .px(0) } },
            .lg = .{ .width = .px(40), .padding = .{ .left = .px(0), .right = .px(0) } },
        },
        .check = .{
            .name = "kit-check",
            .display = .inline_flex,
            .align_items = .center,
            .gap = .px(8),
            .radius = .all(.px(4)),
            .color = p.text,
            .user_select = false,
            .cursor = .pointer,
            .focus_visible = focus_ring,
            .disabled = disabled,
        },
        .check_box = .{
            .display = .flex,
            .align_items = .center,
            .justify_content = .center,
            .flex_shrink = 0,
            .width = .px(16),
            .height = .px(16),
            .radius = .all(.px(4)),
            .border = .all(1, strong_border),
            .background = &.{.color(p.surface)},
            .color = p.on_accent,
            .transition = quick,
            .selected = &.{ .background = &.{.color(p.accent)}, .border = .all(1, p.accent) },
        },
        .radio_dot = .{
            .width = .px(6),
            .height = .px(6),
            .radius = .all(.px(3)),
            .background = &.{.color(p.on_accent)},
            .transform = .scale(0),
            .transition = sliding,
            .selected = &.{ .transform = .scale(1) },
        },
        .switch_track = .{
            .display = .flex,
            .align_items = .center,
            .flex_shrink = 0,
            .width = .px(32),
            .height = .px(18),
            .padding = .all(.px(2)),
            .radius = .all(.px(9)),
            .background = &.{.color(p.track)},
            .border = .all(1, strong_border),
            .transition = sliding,
            .selected = &.{ .background = &.{.color(p.accent)}, .border = .all(1, p.accent) },
        },
        .switch_thumb = .{
            .width = .px(12),
            .height = .px(12),
            .radius = .all(.px(6)),
            .background = &.{.color(ColorRef.mixed(p.on_accent, 85, p.muted))},
            .shadow = .{ .list = &.{.{ .y = 1, .blur = 2, .color = p.shadow }} },
            .transition = sliding,
            .selected = &.{ .transform = .translate(.px(14), .zero), .background = &.{.color(p.on_accent)} },
        },
        .segmented = .{
            .name = "kit-segmented",
            .display = .inline_flex,
            .flex_shrink = 0,
            .padding = .all(.px(2)),
            .gap = .px(2),
            .radius = .all(.px(r)),
            .background = &.{.color(p.track)},
            .border = .all(1, p.border),
        },
        .segment = .{
            .display = .flex,
            .align_items = .center,
            .justify_content = .center,
            .flex_grow = 1,
            .height = .px(28),
            .padding = .{ .left = .px(12), .right = .px(12) },
            .radius = .all(.px(@max(0, r - 2))),
            .color = p.muted,
            .weight = 500,
            .white_space = .nowrap,
            .user_select = false,
            .cursor = .pointer,
            .transition = quick,
            .hover = &.{ .color = p.text },
            .selected = &.{ .color = p.text, .background = &.{.color(p.raised)}, .shadow = .{ .list = &.{.{ .y = 1, .blur = 3, .color = p.shadow }} } },
            .focus_visible = focus_ring,
            .disabled = disabled,
        },
    };
}

/// A filled variant whose hover and press darken or lighten it toward its text.
fn fill(comptime bg: ColorRef, comptime fg: ColorRef, comptime border: ColorRef) Style {
    return .{
        .background = &.{.color(bg)},
        .color = fg,
        .border = .all(1, border),
        .hover = &.{ .background = &.{.color(ColorRef.mixed(bg, 90, fg))} },
        .active = &.{ .background = &.{.color(ColorRef.mixed(bg, 82, fg))} },
    };
}

const check_mark: scene.Icon = .{ .view = 16, .parts = &.{.{ .d = "M3.5 8.5 6.5 11.5 12.5 4.5", .stroke = 2 }} };
const dash: scene.Icon = .{ .view = 16, .parts = &.{.{ .d = "M4 8h8", .stroke = 2 }} };
