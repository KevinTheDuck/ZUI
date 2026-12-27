//! How what tells the user of something looks: progress, spinners, skeletons, badges, banners.

const style = @import("style");
const scene = @import("scene");
const Look = @import("../Look.zig");

const Style = style.Style;
const ColorRef = style.ColorRef;

const Feedback = @This();

progress: Style,
progress_fill: Style,
/// What the fill adds while how far along it is is not known: it runs along the track.
progress_unknown: Style,
spinner: Style,
/// A 16-unit icon, turning.
spinner_icon: *const scene.Icon = &arc,
skeleton: Style,
badge: Style,
/// What a badge adds by kind.
badge_kind: Kinds,
/// A round badge with no text.
badge_dot: Style,
banner: Style,
/// What a banner adds by kind, and its icon.
banner_kind: Kinds,
banner_icon: Kinds,
banner_text: Style,
banner_title: Style,

pub const Kind = enum { neutral, info, success, warning, danger };
pub const Kinds = struct { neutral: Style, info: Style, success: Style, warning: Style, danger: Style };

const arc: scene.Icon = .{ .view = 16, .parts = &.{.{ .d = "M8 2a6 6 0 0 1 6 6", .stroke = 2 }} };

pub fn make(comptime p: Look.Palette) Feedback {
    const r = p.radius;
    const tints: [5]ColorRef = .{ p.muted, p.info, p.success, p.warning, p.danger };
    var badges: Kinds = undefined;
    var banners: Kinds = undefined;
    var icons: Kinds = undefined;
    for (@typeInfo(Kinds).@"struct".field_names, tints) |name, t| {
        @field(badges, name) = .{ .background = .color(ColorRef.mixed(t, 18, .transparent)), .color = .mixed(t, 80, p.text) };
        @field(banners, name) = .{ .background = .color(ColorRef.mixed(t, 9, p.surface)), .border = .all(.px(1), ColorRef.mixed(t, 35, p.border)) };
        @field(icons, name) = .{ .color = t, .flex_shrink = 0, .margin = .{ .top = .px(5) } };
    }
    return .{
        .progress = .{
            .name = "kit-progress",
            .position = .relative,
            .height = .px(6),
            .min_width = .px(40),
            .radius = .px(3),
            .overflow_x = .hidden,
            .overflow_y = .hidden,
            .background = .color(p.border),
        },
        .progress_fill = .{
            .position = .absolute,
            .inset = .{ .left = .px(0), .top = .px(0), .bottom = .px(0) },
            .radius = .px(3),
            .background = .color(p.accent),
            .transition = &.{.{ .props = .{ .width = true }, .ms = 200, .ease = .{ .easing = .ease_out } }},
        },
        .progress_unknown = .{
            .width = .pct(35),
            .animation = &.{.{
                .keyframes = &.{ .{ .at = 0, .style = .{ .transform = .translate(.pct(-100), .zero) } }, .{ .at = 1, .style = .{ .transform = .translate(.pct(286), .zero) } } },
                .ms = 1300,
                .ease = .{ .easing = .ease_in_out },
                .iterations = style.Animation.infinite,
            }},
        },
        .spinner = .{
            .name = "kit-spinner",
            .display = .inline_flex,
            .flex_shrink = 0,
            .color = p.accent,
            .animation = &.{.{
                .keyframes = &.{ .{ .at = 0, .style = .{ .transform = .rotate(0) } }, .{ .at = 1, .style = .{ .transform = .rotate(360) } } },
                .ms = 800,
                .ease = .{ .easing = .linear },
                .iterations = style.Animation.infinite,
            }},
        },
        .skeleton = .{
            .name = "kit-skeleton",
            .height = .em(1),
            .radius = .all(r.plus(.px(-2))),
            .background = .color(ColorRef.mixed(p.text, 10, .transparent)),
            .animation = &.{.{
                .keyframes = &.{ .{ .at = 0, .style = .{ .opacity = 1 } }, .{ .at = 1, .style = .{ .opacity = 0.45 } } },
                .ms = 900,
                .ease = .{ .easing = .ease_in_out },
                .iterations = style.Animation.infinite,
                .direction = .alternate,
            }},
        },
        .badge = .{
            .name = "kit-badge",
            .display = .inline_flex,
            .align_items = .center,
            .justify_content = .center,
            .gap = .px(4),
            .flex_shrink = 0,
            .min_width = .px(20),
            .height = .px(20),
            .padding = .xy(.px(7), .px(0)),
            .radius = .px(10),
            .font_size = .px(12),
            .font_weight = 500,
            .white_space = .nowrap,
        },
        .badge_kind = badges,
        .badge_dot = .{ .min_width = .px(8), .width = .px(8), .height = .px(8), .padding = .px(0), .background = .color(.current) },
        .banner = .{
            .name = "kit-banner",
            .display = .flex,
            .align_items = .start,
            .gap = .px(10),
            .padding = .{ .left = .px(14), .right = .px(10), .top = .px(6), .bottom = .px(6) },
            .radius = .all(r.plus(.px(2))),
            .color = p.text,
            .font_size = .px(14),
        },
        .banner_kind = banners,
        .banner_icon = icons,
        // The icon and the first line are level with the buttons, which are 28 high.
        .banner_text = .{ .display = .flex, .flex_direction = .column, .gap = .px(2), .flex_grow = 1, .min_width = .px(0), .flex_basis = .px(0), .line_height = .{ .len = .px(20) }, .padding = .xy(.px(0), .px(4)) },
        .banner_title = .{ .font_weight = 600 },
    };
}
