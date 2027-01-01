//! The types of `Style` properties: lengths, colors, paints, shadows, transforms, transitions and
//! keywords.

const std = @import("std");
const core = @import("core");
const scene = @import("scene");
const anim = @import("anim");
const text = @import("text");
const Color = core.Color;

/// References to values of a `Theme`. Declare constants (`pub const panel_2: ColorToken =
/// @enumFromInt(3)`) or map an enum with `ColorToken.from(MyColor.panel)` and `Theme.enumValues`.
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

/// A CSS length: a sum of px, density-scaled px, em, percentage and viewport units, and at most one
/// length token. Used for all lengths of styles and of the options of elements and components.
pub const Len = union(enum) {
    auto,
    calc: Calc,
    /// The smallest size that fits the content without overflow.
    min_content,
    /// The preferred size of the content without wrapping.
    max_content,
    /// The available size, limited to the minimum and maximum content size.
    fit_content,
    /// `fit_content` with an upper limit.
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
        /// Whether the length has a percentage term, including `0%`.
        rel: bool = false,

        /// Mixes in which terms are set, then those alone: styles hold many lengths of one term.
        pub fn hashInto(c: Calc, h: anytype) void {
            const terms = [_]f32{ c.px, c.d, c.em, c.rem, c.pct, c.vw, c.vh };
            var set: u64 = @intFromBool(c.rel);
            for (terms, 1..) |t, i| set |= @as(u64, @intFromBool(t != 0)) << @intCast(i);
            if (c.token) |t| set |= (@as(u64, @backingInt(t)) << 16) | (1 << 15);
            h.word(set);
            for (terms) |t| if (t != 0) h.word(@as(u32, @bitCast(t)));
        }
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
    /// Returns `fit-content(l)`.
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

/// A resolved length in pixels, with an optional percentage that is resolved during layout.
pub const Length = struct {
    px: f32 = 0,
    pct: f32 = 0,
    auto: bool = false,
    /// Whether the length has a percentage term, including `0%`. It is indefinite if the reference
    /// size is unknown.
    rel: bool = false,
    /// A size determined by the content.
    content: Content = .none,

    pub const Content = enum(u8) {
        none,
        min,
        max,
        fit,
        /// `fit`, limited to `px` and `pct`.
        fit_to,
    };

    pub const auto_: Length = .{ .auto = true };
    pub const zero: Length = .{};

    /// Returns the length for the reference size `basis`.
    pub fn of(self: Length, basis: f32) f32 {
        return self.px + self.pct * basis / 100;
    }

    /// Returns whether the length has a percentage term.
    pub fn relative(self: Length) bool {
        return self.rel or self.pct != 0;
    }

    /// Returns the length, or null if it is automatic or depends on an unknown reference size.
    pub fn definite(self: Length, basis: ?f32) ?f32 {
        if (self.auto or self.content != .none) return null;
        if (self.pct == 0 and !self.rel) return self.px;
        return if (basis) |b| self.of(b) else null;
    }
};

/// The names of the theme colors.
pub const ColorName = Color.Name;

/// A value for each theme color.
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

    /// References a theme color token: `.background = .tok(tokens.panel)`.
    pub fn tok(t: ColorToken) ColorRef {
        return .{ .token = t };
    }

    pub fn rgba8(r: u8, g: u8, b: u8, a: f32) ColorRef {
        return .{ .color = .rgba8(r, g, b, a) };
    }

    /// Returns `color-mix(in srgb, a p%, b)`.
    pub fn mixed(comptime a: ColorRef, comptime p: f32, comptime b: ColorRef) ColorRef {
        return .{ .mix = &.{ .a = a, .a_pct = p, .b = b } };
    }
};

/// `color-mix(in srgb, a a_pct%, b b_pct%)`. If `b_pct` is null, `b` uses the remainder.
pub const Mix = struct {
    a: ColorRef,
    a_pct: f32,
    b: ColorRef,
    b_pct: ?f32 = null,
};

pub const Stop = struct {
    color: ColorRef,
    /// The position along the gradient line. Stops without a position are spaced evenly.
    at: ?Len = null,
};

/// A background layer.
pub const Paint = union(enum) {
    solid: ColorRef,
    linear: Linear,
    radial: Radial,
    /// An SVG image, repeated from the corner of the padding box. Uses its intrinsic size unless
    /// `background_size` is set.
    svg: *const scene.Svg,
    token: PaintToken,

    pub const Linear = struct {
        /// The angle in degrees. 180 points down, as in CSS.
        deg: f32 = 180,
        stops: []const Stop,
        repeating: bool = false,
    };

    pub const Radial = struct {
        circle: bool = false,
        /// The radii. Null extends the gradient to the farthest corner.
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

/// The background of an element: a color, `.background = .hex("#151515")`, a gradient, an image, or
/// a list of layers with the first on top: `.background = .{ .layers = &.{ ... } }`.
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

    /// References a theme color token.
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
    x: Len = .zero,
    y: Len = .zero,
    blur: Len = .zero,
    spread: Len = .zero,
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
    /// A list of font families in order of preference.
    stack: []const []const u8,
};

pub const EaseRef = union(enum) {
    easing: anim.Easing,
    token: EaseToken,
};

/// A transform composed of `translate(x, y) scale(sx, sy) rotate(deg)`, relative to
/// `transform_origin`.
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
    /// An additional delay multiplied by the element's index.
    delay_per_index_ms: f32 = 0,
    ease: EaseRef = .{ .easing = .ease },

    /// Overrides the delay of every transition of the element.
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
        /// Transitions `display`. The element is displayed for the entire transition to or from
        /// `none`. Not included in `all`. Equivalent to `allow-discrete`.
        display: bool = false,
        _: u14 = 0,

        pub const all: Props = @bitCast(@as(u32, 0x1ffff));
        /// All properties, including `display`.
        pub const all_discrete: Props = @bitCast(@as(u32, 0x3ffff));
    };
};

/// Hidden elements occupy space but are not painted and receive no input. Descendants can be made
/// visible. Inherited.
pub const Visibility = enum { visible, hidden };

/// A value for each side.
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
        /// The same length in pixels on all sides: `.padding = .px(8)`.
        pub fn px(v: f32) Self {
            return .all(.px(v));
        }
        /// The same length on all sides, scaled by the density of the theme.
        pub fn d(v: f32) Self {
            return .all(.d(v));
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
        /// The same radius in pixels at all corners: `.radius = .px(6)`.
        pub fn px(v: f32) Self {
            return .all(.px(v));
        }
    };
}

pub const BorderStyle = enum { solid, dashed, dotted, double };

/// CSS `clip-path` with a basic shape. Clips the element and its descendants, and limits pointer
/// events to the bounds of the shape. Percentages refer to the border box. A null radius extends to
/// the closest side.
pub const ClipPath = union(enum) {
    none,
    inset: struct { edges: Edges(Len) = .{}, radius: Corners(Len) = .{} },
    circle: struct { r: ?Len = null, at: [2]Len = center },
    ellipse: struct { r: [2]?Len = .{ null, null }, at: [2]Len = center },
    polygon: []const [2]Len,

    const center: [2]Len = .{ .pct(50), .pct(50) };
};

pub const Border = struct {
    width: Edges(Len) = .{},
    color: Edges(ColorRef) = .{},
    style: Edges(BorderStyle) = .{},

    pub fn all(width: Len, color: ColorRef) Border {
        return .{ .width = .all(width), .color = .all(color) };
    }
};

/// CSS `outline`: a ring outside the border box that does not affect layout and follows the corner
/// radius. Defaults to the text color.
pub const Outline = struct {
    width: ?Len = null,
    color: ?ColorRef = null,
    offset: ?Len = null,
};

pub const LineHeight = union(enum) {
    normal,
    factor: f32,
    len: Len,
};

/// A grid track size: a length, `fr`, `auto`, `min-content`, `max-content` or `minmax()`.
pub const Track = union(enum) {
    len: Len,
    fr: f32,
    auto,
    min_content,
    max_content,
    minmax: struct { min: Sizing, max: Sizing },
    /// `auto` with an upper limit. Equivalent to `fit-content(l)`.
    fit_content: Len,
    /// Distributes space as in a table column: between the minimum and maximum content size, in
    /// proportion to the difference.
    table,

    pub const Sizing = union(enum) { len: Len, fr: f32, auto, min_content, max_content };

    pub fn px(v: f32) Track {
        return .{ .len = .px(v) };
    }
    pub fn fraction(v: f32) Track {
        return .{ .fr = v };
    }
};

/// `grid-column` or `grid-row`. Lines start at 1, negative lines count from the end, and 0 is
/// `auto`. If a line is not set, `span` determines the size.
pub const Place = struct {
    start: i16 = 0,
    end: i16 = 0,
    span: u16 = 1,
};

pub const GridAutoFlow = enum { row, column };

pub const Display = enum { block, inline_block, flex, inline_flex, grid, inline_grid, none };
/// `sticky` positions the element as `relative` and keeps it within its scroll container by its
/// insets while its parent is visible.
pub const Position = enum { static, relative, absolute, fixed, sticky };
/// Whether `width` and `height` include the padding and border.
pub const BoxSizing = enum { border_box, content_box };
pub const Overflow = enum {
    visible,
    hidden,
    clip,
    auto,
    scroll,

    /// Returns whether the element can scroll on this axis: by the user for `auto` and `scroll`,
    /// and by code for `hidden`.
    pub fn scrolls(o: Overflow) bool {
        return o == .hidden or o == .auto or o == .scroll;
    }
};

/// The style of a scrollbar: a gutter with a track and a rounded thumb. Equivalent to
/// `::-webkit-scrollbar`. Fields that are not set are not painted.
pub const Scrollbar = struct {
    /// The thickness of the gutter.
    size: Len = .px(10),
    track: ColorRef = .transparent,
    thumb: ColorRef = .of(.{ .r = 0.5, .g = 0.5, .b = 0.5, .a = 0.5 }),
    thumb_inset: Len = .zero,
    thumb_radius: Len = .zero,
    buttons: Len = .zero,
    arrow: ColorRef = .transparent,
    thumb_pressed: ?ColorRef = null,
    arrow_pressed: ?ColorRef = null,
    /// Displays the scrollbars above the content instead of reserving space for them.
    overlay: bool = false,
    /// Displays the scrollbars only while scrolling or while the pointer moves over the element.
    auto_hide: bool = false,
};
pub const FlexDirection = enum { row, row_reverse, column, column_reverse };
pub const FlexWrap = enum { nowrap, wrap, wrap_reverse };
/// `align-*`, `justify-items` and `justify-self`. `auto` uses the value of the container. `normal`
/// is `stretch`.
pub const Align = enum { auto, start, end, center, stretch, baseline };
/// `justify-content` and `align-content`. `stretch` behaves as `normal`: `start` in flexbox, and
/// stretched automatic tracks in grid.
pub const Justify = enum { start, end, center, space_between, space_around, space_evenly, stretch };
/// `start` depends on the paragraph direction: left for left-to-right text and right for
/// right-to-left text.
pub const TextAlign = @import("text").Layout.Align;
/// The direction of text. `auto` is determined by the first strong character of each paragraph.
pub const Direction = @import("text").Layout.Direction;
pub const TextOverflow = enum { clip, ellipsis };
/// CSS `object-fit`: how an image is sized within its box.
pub const ObjectFit = enum { fill, contain, cover, none, scale_down };

/// CSS `field-sizing`: whether an input has a fixed default size or fits its text.
pub const FieldSizing = enum { fixed, content };
/// CSS `touch-action`: how touch input on the element is handled. `auto` scrolls. `none` sends all
/// input to the element. `pan_x` and `pan_y` scroll along one axis and send movement along the
/// other to the element.
pub const TouchAction = enum { auto, none, pan_x, pan_y };
pub const TextTransform = enum { none, uppercase, lowercase, capitalize };

/// CSS `writing-mode` for text. `vertical_rl` rotates lines clockwise and `sideways_lr`
/// counterclockwise. Inherited. Does not affect the layout of boxes.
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
