//! Progress bars, spinners, loading placeholders, badges and banners.
//!
//!   kit.progress(cx, .{ .value = self.done / self.total, .label = "Copying" })
//!   if (self.loading) kit.spinner(cx, .{}) else null
//!   kit.badge(cx, .{ .text = "Beta", .kind = .info })
//!   kit.banner(cx, .{ .kind = .warning, .text = "No connection", .description = "Changes are kept here.", .on_close = .on0(cx, self, hide) })

const std = @import("std");
const style = @import("style");
const scene = @import("scene");
const element = @import("element");
const App = @import("app").App;
const Look = @import("Look.zig");
const kit = @import("root.zig");
const classes = @import("state.zig").classes;

const ui = element.ui;
const Element = element.Element;
const Handler = element.Handler;
const RenderCx = App.RenderCx;

pub const Kind = Look.Feedback.Kind;

pub const ProgressOptions = struct {
    /// The progress from 0 to 1, or null if it is unknown.
    value: ?f32 = null,
    /// The accessible name. Copied.
    label: ?[]const u8 = null,
    /// The value as screen readers say it, such as "100%". By default its number or percentage.
    /// Copied.
    value_text: ?[]const u8 = null,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// A progress bar. Displays an indeterminate animation if `value` is null.
pub fn progress(cx: *RenderCx, opts: ProgressOptions) *Element {
    const l = &kit.look(cx).feedback;
    const v: ?f32 = if (opts.value) |x| (if (std.math.isNan(x)) 0 else std.math.clamp(x, 0, 1)) else null;
    return ui.div(cx, .{
        .key = opts.key,
        .class = classes(cx, &.{&l.progress}, opts.class),
        .style = opts.style,
        .a11y = .{ .role = .progress_indicator, .label = opts.label, .value_text = opts.value_text, .range = if (v) |x| .{ .value = x * 100 } else null },
    }).child(ui.div(cx, .{
        // Another box once the value is known, or its width would run from the unknown one's.
        .key = .of(v == null),
        .class = if (v == null) &.{ &l.progress_fill, &l.progress_unknown } else &.{&l.progress_fill},
        .style = if (v) |x| .{ .width = .pct(x * 100) } else null,
    }));
}

pub const SpinnerOptions = struct {
    size: style.Len = .px(16),
    /// The accessible name, announced when the spinner appears. Copied.
    label: []const u8 = "Loading",
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

pub fn spinner(cx: *RenderCx, opts: SpinnerOptions) *Element {
    const l = &kit.look(cx).feedback;
    // As large as its icon wherever it is: stretched, it would turn around the middle of the row.
    var size: style.Style = .{ .width = opts.size, .height = opts.size };
    if (opts.style) |*s| size.merge(s);
    return ui.div(cx, .{
        .key = opts.key,
        .class = classes(cx, &.{&l.spinner}, opts.class),
        .style = size,
        .a11y = .{ .role = .status, .label = opts.label, .live = .polite },
    }).child(ui.icon(cx, .{}, l.spinner_icon, opts.size));
}

pub const SkeletonOptions = struct {
    width: style.Len = .pct(100),
    /// Defaults to the height of a line of text.
    height: ?style.Len = null,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// A placeholder for content that is loading.
pub fn skeleton(cx: *RenderCx, opts: SkeletonOptions) *Element {
    var size: style.Style = .{ .width = opts.width, .height = opts.height };
    if (opts.style) |*s| size.merge(s);
    return ui.div(cx, .{ .key = opts.key, .class = classes(cx, &.{&kit.look(cx).feedback.skeleton}, opts.class), .style = size });
}

pub const BadgeOptions = struct {
    /// The text. When empty, a dot is displayed.
    text: []const u8 = "",
    /// The accessible name of a dot. Copied.
    label: ?[]const u8 = null,
    kind: Kind = .neutral,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// A short label for a status or a count.
pub fn badge(cx: *RenderCx, opts: BadgeOptions) *Element {
    const l = &kit.look(cx).feedback;
    const kind = switch (opts.kind) {
        inline else => |k| &@field(l.badge_kind, @tagName(k)),
    };
    const parts = [_]*const style.Style{ &l.badge, kind, &l.badge_dot };
    const b = ui.div(cx, .{
        .key = opts.key,
        .class = classes(cx, parts[0..if (opts.text.len == 0) 3 else 2], opts.class),
        .style = opts.style,
        .a11y = if (opts.label) |t| .{ .role = .label, .label = t } else null,
    });
    return if (opts.text.len == 0) b else b.child(opts.text);
}

pub const BannerOptions = struct {
    kind: Kind = .info,
    text: []const u8,
    /// A second line of text.
    description: []const u8 = "",
    /// Defaults to the icon of `kind`.
    icon: ?*const scene.Icon = null,
    /// An element at the end of the banner, such as a button.
    action: ?*Element = null,
    /// Displays a close button. Called when it is clicked; the app must stop rendering the banner.
    on_close: ?Handler(element.MouseEvent) = null,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// A persistent message in the page. For temporary messages, use `kit.toast`.
pub fn banner(cx: *RenderCx, opts: BannerOptions) *Element {
    const all = kit.look(cx);
    const l = &all.feedback;
    const kind, const icon_class = switch (opts.kind) {
        inline else => |k| .{ &@field(l.banner_kind, @tagName(k)), &@field(l.banner_icon, @tagName(k)) },
    };
    const icon = opts.icon orelse switch (opts.kind) {
        .neutral, .info => all.info_icon,
        .success => all.success_icon,
        .warning => all.warning_icon,
        .danger => all.error_icon,
    };
    const loud = opts.kind == .danger;
    return ui.div(cx, .{
        .key = opts.key,
        .class = classes(cx, &.{ &l.banner, kind }, opts.class),
        .style = opts.style,
        .a11y = .{ .role = if (loud) .alert else .status, .live = if (loud) .assertive else .polite },
    }).children(.{
        ui.icon(cx, .{ .class = &.{icon_class} }, icon, .px(18)),
        ui.div(cx, .{ .class = &.{&l.banner_text} }).children(.{
            ui.div(cx, .{ .class = if (opts.description.len > 0) &.{&l.banner_title} else &.{} }).child(opts.text),
            if (opts.description.len > 0) ui.div(cx, .{}).child(opts.description) else null,
        }),
        opts.action,
        if (opts.on_close) |h| kit.button(cx, .{ .icon = all.close_icon, .label = "Close", .variant = .ghost, .size = .sm, .on_click = h }) else null,
    });
}
