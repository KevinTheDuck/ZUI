//! The values a `Style` holds: CSS lengths, colors, paints, shadows, transforms, transitions and
//! the keyword properties, with references to theme tokens where the CSS used `var()`.

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const anim = @import("anim");
const text = @import("text");
const Color = core.Color;

/// Theme tokens, one index space per kind; an app names them (`pub const panel_2: ColorToken =
/// @enumFromInt(3)`) or maps enums via `ColorToken.from(MyColor.panel)` and `Theme.enumValues`.
pub const ColorToken = enum(u16) {
    _,
    pub fn from(e: anytype) ColorToken {
        return @fromBackingInt(@backingInt(e));
    }
};
pub const LenToken = enum(u16) {
    _,
    pub fn from(e: anytype) LenToken {
        return @fromBackingInt(@backingInt(e));
    }
};
pub const EaseToken = enum(u16) {
    _,
    pub fn from(e: anytype) EaseToken {
        return @fromBackingInt(@backingInt(e));
    }
};
pub const FontToken = enum(u16) {
    _,
    pub fn from(e: anytype) FontToken {
        return @fromBackingInt(@backingInt(e));
    }
};
pub const ShadowToken = enum(u16) {
    _,
    pub fn from(e: anytype) ShadowToken {
        return @fromBackingInt(@backingInt(e));
    }
};
pub const PaintToken = enum(u16) {
    _,
    pub fn from(e: anytype) PaintToken {
        return @fromBackingInt(@backingInt(e));
    }
};

/// A CSS length: a `calc()` sum of px, density-scaled px (`calc(Npx * var(--d))`), em, % and
/// viewport units, plus at most one length token.
pub const Len = union(enum) {
    auto,
    calc: Calc,
    /// As small as the content goes without overflowing: its longest word, for text.
    min_content,
    /// As large as the content wants: text on one line.
    max_content,
    /// The room there is, within the content's min and max: a shrink-to-fit width.
    fit_content,
    /// As `fit_content`, at most this.
    fit_content_to: Calc,

    pub const Calc = struct {
        px: f32 = 0,
        d: f32 = 0,
        em: f32 = 0,
        rem: f32 = 0,
        pct: f32 = 0,
        vw: f32 = 0,
        vh: f32 = 0,
        token: ?LenToken = null,
        /// Has a percentage term, even `0%`: unknown until layout knows what it refers to.
        rel: bool = false,
    };

    pub const zero: Len = .{ .calc = .{} };

    pub fn px(v: f32) Len {
        return .{ .calc = .{ .px = v } };
    }
    pub fn d(v: f32) Len {
        return .{ .calc = .{ .d = v } };
    }
    pub fn em(v: f32) Len {
        return .{ .calc = .{ .em = v } };
    }
    pub fn rem(v: f32) Len {
        return .{ .calc = .{ .rem = v } };
    }
    pub fn pct(v: f32) Len {
        return .{ .calc = .{ .pct = v, .rel = true } };
    }
    pub fn vw(v: f32) Len {
        return .{ .calc = .{ .vw = v } };
    }
    pub fn vh(v: f32) Len {
        return .{ .calc = .{ .vh = v } };
    }
    pub fn token(t: LenToken) Len {
        return .{ .calc = .{ .token = t } };
    }
    /// `fit-content(l)`.
    pub fn fitTo(l: Len) Len {
        return .{ .fit_content_to = l.calc };
    }

    pub fn plus(a: Len, b: Len) Len {
        const x = a.calc;
        const y = b.calc;
        std.debug.assert(x.token == null or y.token == null);
        return .{ .calc = .{
            .px = x.px + y.px,
            .d = x.d + y.d,
            .em = x.em + y.em,
            .rem = x.rem + y.rem,
            .pct = x.pct + y.pct,
            .vw = x.vw + y.vw,
            .vh = x.vh + y.vh,
            .token = x.token orelse y.token,
            .rel = x.rel or y.rel,
        } };
    }
};

/// A computed length: px, plus a percentage of a size only layout knows.
pub const Length = struct {
    px: f32 = 0,
    pct: f32 = 0,
    auto: bool = false,
    /// Has a percentage term, even `0%`, which is indefinite against an unknown size.
    rel: bool = false,
    /// A size from the content's, which layout works out: never definite.
    content: Content = .none,

    pub const Content = enum(u8) {
        none,
        min,
        max,
        fit,
        /// `fit`, at most `px` and `pct`.
        fit_to,
    };

    pub const auto_: Length = .{ .auto = true };
    pub const zero: Length = .{};

    /// The length against `basis`, the size percentages refer to.
    pub fn of(self: Length, basis: f32) f32 {
        return self.px + self.pct * basis / 100;
    }

    /// Whether it is, in part, a percentage.
    pub fn relative(self: Length) bool {
        return self.rel or self.pct != 0;
    }

    /// The length if it is known: not auto, and without a percentage of an unknown basis.
    pub fn definite(self: Length, basis: ?f32) ?f32 {
        if (self.auto or self.content != .none) return null;
        if (self.pct == 0 and !self.rel) return self.px;
        return if (basis) |b| self.of(b) else null;
    }
};

/// The colors every look has, which styles take by name; what they are in light and in dark is
/// the app's to say, or `kit.use`'s.
pub const ColorName = enum {
    /// A window's.
    background,
    text,
    /// Quieter text.
    muted,
    /// A box that stands on the background, as a card or a control.
    surface,
    border,
    accent,
    /// Text on the accent.
    on_accent,
    danger,
    success,
    warning,
};

/// One color for each name.
pub const Colors = std.enums.EnumFieldStruct(ColorName, ColorRef, null);

pub const ColorRef = union(enum) {
    color: Color,
    token: ColorToken,
    named: ColorName,
    mix: *const Mix,
    /// `currentColor`.
    current,

    // The look's, light or dark as the app is: `.color = .muted`.
    pub const background: ColorRef = .{ .named = .background };
    pub const text: ColorRef = .{ .named = .text };
    pub const muted: ColorRef = .{ .named = .muted };
    pub const surface: ColorRef = .{ .named = .surface };
    pub const border: ColorRef = .{ .named = .border };
    pub const accent: ColorRef = .{ .named = .accent };
    pub const on_accent: ColorRef = .{ .named = .on_accent };
    pub const danger: ColorRef = .{ .named = .danger };
    pub const success: ColorRef = .{ .named = .success };
    pub const warning: ColorRef = .{ .named = .warning };

    pub const transparent: ColorRef = .{ .color = .transparent };
    pub const white: ColorRef = .of(.white);
    pub const black: ColorRef = .of(.black);
    pub const red: ColorRef = .of(.red);
    pub const orange: ColorRef = .of(.orange);
    pub const yellow: ColorRef = .of(.yellow);
    pub const green: ColorRef = .of(.green);
    pub const teal: ColorRef = .of(.teal);
    pub const blue: ColorRef = .of(.blue);
    pub const purple: ColorRef = .of(.purple);
    pub const pink: ColorRef = .of(.pink);
    pub const gray: ColorRef = .of(.gray);

    pub fn hex(comptime s: []const u8) ColorRef {
        return .{ .color = .hex(s) };
    }

    pub fn of(c: Color) ColorRef {
        return .{ .color = c };
    }

    /// The theme's color `t`: `.background = .tok(tokens.panel)`.
    pub fn tok(t: ColorToken) ColorRef {
        return .{ .token = t };
    }

    pub fn rgba8(r: u8, g: u8, b: u8, a: f32) ColorRef {
        return .{ .color = .rgba8(r, g, b, a) };
    }

    /// `color-mix(in srgb, a p%, b)`.
    pub fn mixed(comptime a: ColorRef, comptime p: f32, comptime b: ColorRef) ColorRef {
        return .{ .mix = &.{ .a = a, .a_pct = p, .b = b } };
    }
};

/// `color-mix(in srgb, a a_pct%, b b_pct%)`; without `b_pct`, b takes the rest.
pub const Mix = struct {
    a: ColorRef,
    a_pct: f32,
    b: ColorRef,
    b_pct: ?f32 = null,
};

pub const Stop = struct {
    color: ColorRef,
    /// A length or percentage along the gradient line; null spaces stops evenly.
    at: ?Len = null,
};

/// A background layer.
pub const Paint = union(enum) {
    solid: ColorRef,
    linear: Linear,
    radial: Radial,
    /// An SVG image, tiled from the padding box's corner at its intrinsic size unless
    /// `background-size` says otherwise.
    svg: *const scene.Svg,
    token: PaintToken,

    pub const Linear = struct {
        /// CSS angle: 180 points down.
        deg: f32 = 180,
        stops: []const Stop,
        repeating: bool = false,
    };

    pub const Radial = struct {
        circle: bool = false,
        /// Radii; null reaches the farthest corner.
        size: ?[2]Len = null,
        at: [2]Len = .{ .pct(50), .pct(50) },
        stops: []const Stop,
        repeating: bool = false,
    };

    pub fn color(c: ColorRef) Paint {
        return .{ .solid = c };
    }

    pub fn hex(comptime s: []const u8) Paint {
        return .{ .solid = .hex(s) };
    }

    pub fn tok(t: ColorToken) Paint {
        return .{ .solid = .{ .token = t } };
    }

    pub fn of(c: Color) Paint {
        return .{ .solid = .of(c) };
    }
};

/// What is painted behind a box: a color, `.background = .hex("#151515")`, one gradient or
/// picture, or several, the first on top: `.background = .{ .layers = &.{ ... } }`.
pub const Background = union(enum) {
    one: Paint,
    layers: []const Paint,

    pub const background: Background = .color(.background);
    pub const text: Background = .color(.text);
    pub const muted: Background = .color(.muted);
    pub const surface: Background = .color(.surface);
    pub const border: Background = .color(.border);
    pub const accent: Background = .color(.accent);
    pub const on_accent: Background = .color(.on_accent);
    pub const danger: Background = .color(.danger);
    pub const success: Background = .color(.success);
    pub const warning: Background = .color(.warning);
    pub const transparent: Background = .of(.transparent);
    pub const white: Background = .of(.white);
    pub const black: Background = .of(.black);
    pub const red: Background = .of(.red);
    pub const orange: Background = .of(.orange);
    pub const yellow: Background = .of(.yellow);
    pub const green: Background = .of(.green);
    pub const teal: Background = .of(.teal);
    pub const blue: Background = .of(.blue);
    pub const purple: Background = .of(.purple);
    pub const pink: Background = .of(.pink);
    pub const gray: Background = .of(.gray);

    pub fn hex(comptime s: []const u8) Background {
        return .{ .one = .hex(s) };
    }

    pub fn of(c: Color) Background {
        return .{ .one = .of(c) };
    }

    /// The theme's color `t`.
    pub fn tok(t: ColorToken) Background {
        return .{ .one = .tok(t) };
    }

    pub fn color(c: ColorRef) Background {
        return .{ .one = .color(c) };
    }

    pub fn linear(g: Paint.Linear) Background {
        return .{ .one = .{ .linear = g } };
    }

    pub fn radial(g: Paint.Radial) Background {
        return .{ .one = .{ .radial = g } };
    }

    pub fn svg(picture: *const scene.Svg) Background {
        return .{ .one = .{ .svg = picture } };
    }

    pub fn paints(b: *const Background) []const Paint {
        return switch (b.*) {
            .one => |*p| p[0..1],
            .layers => |l| l,
        };
    }
};

pub const Shadow = struct {
    x: f32 = 0,
    y: f32 = 0,
    blur: f32 = 0,
    spread: f32 = 0,
    color: ColorRef,
    inset: bool = false,
};

pub const Shadows = union(enum) {
    list: []const Shadow,
    token: ShadowToken,

    pub const none: Shadows = .{ .list = &.{} };
};

pub const FontRef = union(enum) {
    token: FontToken,
    /// Family names in `font-family` order.
    stack: []const []const u8,
};

pub const EaseRef = union(enum) {
    easing: anim.Easing,
    token: EaseToken,
};

/// CSS `transform` in one order: `translate(x, y) scale(sx, sy) rotate(deg)`, applied
/// in that order around the box's center.
pub const Transform = struct {
    x: Len = .zero,
    y: Len = .zero,
    sx: f32 = 1,
    sy: f32 = 1,
    deg: f32 = 0,

    pub const identity: Transform = .{};

    pub fn translate(x: Len, y: Len) Transform {
        return .{ .x = x, .y = y };
    }
    pub fn scale(s: f32) Transform {
        return .{ .sx = s, .sy = s };
    }
    pub fn rotate(deg: f32) Transform {
        return .{ .deg = deg };
    }
    pub fn scaled(t: Transform, s: f32) Transform {
        var out = t;
        out.sx = s;
        out.sy = s;
        return out;
    }
};

pub const Transition = struct {
    props: Props,
    ms: f32,
    delay_ms: f32 = 0,
    /// Added once per sibling index (`transition-delay: calc(var(--i) * 32ms + 90ms)`).
    delay_per_index_ms: f32 = 0,
    ease: EaseRef = .{ .easing = .ease },

    /// `transition-delay`, set apart from `transition`: it replaces the delay of every
    /// transition the box has, whichever rule set them.
    pub const Delay = struct {
        ms: f32 = 0,
        per_index_ms: f32 = 0,
    };

    pub const Props = packed struct(u32) {
        visibility: bool = false,
        background: bool = false,
        border: bool = false,
        color: bool = false,
        opacity: bool = false,
        transform: bool = false,
        shadow: bool = false,
        width: bool = false,
        height: bool = false,
        inset: bool = false,
        padding: bool = false,
        margin: bool = false,
        gap: bool = false,
        radius: bool = false,
        dash_offset: bool = false,
        flex_grow: bool = false,
        flex_shrink: bool = false,
        /// Discrete, as CSS's `allow-discrete`: between `none` and a shown value the box
        /// shows the whole time, so it fades in from and out to `none`. Not in `all`.
        display: bool = false,
        _: u14 = 0,

        pub const all: Props = @bitCast(@as(u32, 0x1ffff));
        /// `all` with `display`, as `transition: all allow-discrete`.
        pub const all_discrete: Props = @bitCast(@as(u32, 0x3ffff));
    };
};

/// Hidden boxes keep their place but paint nothing and take no pointer or focus; their
/// children may show themselves again. Inherited.
pub const Visibility = enum { visible, hidden };

/// One side per field, each set on its own, so `padding-top` after `padding` overrides one side.
pub fn Edges(comptime T: type) type {
    return struct {
        const Self = @This();
        top: ?T = null,
        right: ?T = null,
        bottom: ?T = null,
        left: ?T = null,

        pub fn all(v: T) Self {
            return .{ .top = v, .right = v, .bottom = v, .left = v };
        }
        /// The same on all sides, in pixels: `.padding = .px(8)`.
        pub fn px(v: f32) Self {
            return .all(.px(v));
        }
        pub fn xy(x: T, y: T) Self {
            return .{ .top = y, .right = x, .bottom = y, .left = x };
        }
        pub fn sides(top: T, right: T, bottom: T, left: T) Self {
            return .{ .top = top, .right = right, .bottom = bottom, .left = left };
        }
    };
}

pub fn Corners(comptime T: type) type {
    return struct {
        const Self = @This();
        top_left: ?T = null,
        top_right: ?T = null,
        bottom_right: ?T = null,
        bottom_left: ?T = null,

        pub fn all(v: T) Self {
            return .{ .top_left = v, .top_right = v, .bottom_right = v, .bottom_left = v };
        }
        /// The same at all corners, in pixels: `.radius = .px(6)`.
        pub fn px(v: f32) Self {
            return .all(.px(v));
        }
    };
}

pub const BorderStyle = enum { solid, dashed, dotted, double };

/// CSS `clip-path` with a basic shape in the border box: only what is inside shows, of the
/// box and all it holds, and only that takes the pointer (by the shape's bounds). Percentages
/// are of the box's width across and its height down; a circle's radius, of its diagonal
/// over √2. A null radius reaches the closest side, as CSS `closest-side`.
pub const ClipPath = union(enum) {
    none,
    inset: struct { edges: Edges(Len) = .{}, radius: Corners(Len) = .{} },
    circle: struct { r: ?Len = null, at: [2]Len = center },
    ellipse: struct { r: [2]?Len = .{ null, null }, at: [2]Len = center },
    polygon: []const [2]Len,

    const center: [2]Len = .{ .pct(50), .pct(50) };
};

pub const Border = struct {
    width: Edges(f32) = .{},
    color: Edges(ColorRef) = .{},
    style: Edges(BorderStyle) = .{},

    pub fn all(width: f32, color: ColorRef) Border {
        return .{ .width = .all(width), .color = .all(color) };
    }
};

/// CSS `outline`: a ring outside the border box (`offset` away) that takes no space and
/// follows the corner radii. The color defaults to the text color.
pub const Outline = struct {
    width: ?f32 = null,
    color: ?ColorRef = null,
    offset: ?f32 = null,
};

pub const LineHeight = union(enum) {
    normal,
    factor: f32,
    len: Len,
};

/// A grid track: `px`/`%`/`em` lengths, `fr`, `auto`, `min-content`, `max-content` and
/// `minmax()`. `repeat()` is expanded where the style is written.
pub const Track = union(enum) {
    len: Len,
    fr: f32,
    auto,
    min_content,
    max_content,
    minmax: struct { min: Sizing, max: Sizing },
    /// `fit-content(l)`: as `auto`, at most `l`.
    fit_content: Len,
    /// As a table's columns: between their min and max content, each gets room by how much
    /// more it could use, and past that by its size.
    table,

    pub const Sizing = union(enum) { len: Len, fr: f32, auto, min_content, max_content };

    pub fn px(v: f32) Track {
        return .{ .len = .px(v) };
    }
    pub fn fraction(v: f32) Track {
        return .{ .fr = v };
    }
};

/// `grid-column` / `grid-row`: lines count from 1, negative ones from the end (-1 is the last
/// explicit line), 0 is auto. Without both lines, the span sets the extent.
pub const Place = struct {
    start: i16 = 0,
    end: i16 = 0,
    span: u16 = 1,
};

pub const GridAutoFlow = enum { row, column };

pub const Display = enum { block, inline_block, flex, inline_flex, grid, inline_grid, none };
/// `sticky` lays out as `relative` does, then keeps inside its scrollport by its insets as
/// the content scrolls, without leaving its parent.
pub const Position = enum { static, relative, absolute, fixed, sticky };
/// Which box `width`, `height` and their limits size: the border box, or the content box
/// with the padding and border around it.
pub const BoxSizing = enum { border_box, content_box };
pub const Overflow = enum {
    visible,
    hidden,
    clip,
    auto,
    scroll,

    /// Whether the box scrolls on this axis: by the user for `auto` and `scroll`, by the app
    /// for `hidden`.
    pub fn scrolls(o: Overflow) bool {
        return o == .hidden or o == .auto or o == .scroll;
    }
};

/// A classic scrollbar, as `::-webkit-scrollbar` styles one: a gutter beside the content
/// with a track, and a thumb inset from the gutter's sides as a transparent border with
/// `background-clip: padding-box` does, rounded. What it leaves out is plain, as in a
/// `::-webkit-scrollbar` rule: the bars of a box with no `scrollbar` are not these defaults.
pub const Scrollbar = struct {
    /// The gutter's thickness.
    size: f32 = 10,
    track: ColorRef = .transparent,
    thumb: ColorRef = .of(.{ .r = 0.5, .g = 0.5, .b = 0.5, .a = 0.5 }),
    thumb_inset: f32 = 0,
    thumb_radius: f32 = 0,
    buttons: f32 = 0,
    arrow: ColorRef = .transparent,
    thumb_pressed: ?ColorRef = null,
    arrow_pressed: ?ColorRef = null,
    /// The bars lie over the content and take no room from it.
    overlay: bool = false,
    /// The bars show while the content scrolls or the pointer moves over the box, and fade
    /// away when idle.
    auto_hide: bool = false,
};
pub const FlexDirection = enum { row, row_reverse, column, column_reverse };
pub const FlexWrap = enum { nowrap, wrap, wrap_reverse };
/// `align-*` and `justify-items/self`; `auto` defers to the container, `normal` is stretch.
pub const Align = enum { auto, start, end, center, stretch, baseline };
/// `justify-content` and `align-content`; `stretch` is also `normal`, which flexbox treats as
/// start and grid as stretching auto tracks.
pub const Justify = enum { start, end, center, space_between, space_around, space_evenly, stretch };
/// `start` is where a paragraph starts reading: the right for Arabic and Hebrew.
pub const TextAlign = @import("text").Layout.Align;
/// Which way text runs: each paragraph as its first letter does, or all of it one way.
pub const Direction = @import("text").Layout.Direction;
pub const TextOverflow = enum { clip, ellipsis };
/// How an image fills its box, as CSS `object-fit`: stretched to it, whole inside it keeping
/// its aspect, covering it keeping its aspect (cropped), at its own size, or as `none` but
/// shrunk to fit.
pub const ObjectFit = enum { fill, contain, cover, none, scale_down };

/// How an input sizes, as CSS `field-sizing`: `fixed` whatever it holds (a line 20
/// characters wide, a text area two lines tall), or `content` to fit its text, within its
/// min and max sizes.
pub const FieldSizing = enum { fixed, content };
/// What a finger moving on a box does, as CSS `touch-action`: `auto` scrolls what it is in;
/// `none` goes to the box, as a press of the primary button that moves; `pan_x` and `pan_y`
/// scroll along that axis alone, the other going to the box.
pub const TouchAction = enum { auto, none, pan_x, pan_y };
pub const TextTransform = enum { none, uppercase, lowercase, capitalize };

/// CSS `writing-mode` for text, inherited: `vertical_rl` turns its lines a quarter clockwise,
/// reading down with the next line to the left (as `vertical-rl` and `sideways-rl` set Latin
/// text); `sideways_lr`, a quarter the other way, reading up. A text box swaps its width and
/// height to fit; boxes around it still flow across.
pub const WritingMode = enum { horizontal_tb, vertical_rl, sideways_lr };
pub const FontStyle = text.Fonts.Slant;
pub const FontFeature = text.Fonts.Feature;
pub const TextDecoration = packed struct(u8) {
    under: bool = false,
    through: bool = false,
    over: bool = false,
    _: u5 = 0,

    pub const none: TextDecoration = .{};
    pub const underline: TextDecoration = .{ .under = true };
    pub const line_through: TextDecoration = .{ .through = true };
    pub const overline: TextDecoration = .{ .over = true };

    pub fn any(self: TextDecoration) bool {
        return self.under or self.through or self.over;
    }
};
pub const WhiteSpace = text.Layout.WhiteSpace;
pub const Cursor = core.event.Cursor;

test "calc lengths add per unit" {
    const l: Len = Len.pct(-100).plus(.px(-14));
    try std.testing.expectEqual(@as(f32, -100), l.calc.pct);
    try std.testing.expectEqual(@as(f32, -14), l.calc.px);
    const m: Length = .{ .px = -14, .pct = -100 };
    try std.testing.expectEqual(@as(f32, -64), m.of(50));
    try std.testing.expectEqual(null, m.definite(null));
}
