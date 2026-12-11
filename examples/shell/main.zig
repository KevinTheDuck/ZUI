//! The B2Course shell (side rail, top bar, status bar) over an empty Library, styled by classes
//! csszig generates from B2Course's CSS in `css/` (`reference.html` is the same screen in the
//! browser). The theme button switches dark and light; `t` cycles the theme packs, `d` the
//! densities, `r` the corner radii; the last rail button hides the rail and the top bar's
//! first button shows it again.
//! `--out shell.png --scale 2` renders headless for `parity.sh`; `--set theme=light,pack=moss-light`
//! renders other settings; `--dump` prints the laid-out tree.

const std = @import("std");
const builtin = @import("builtin");
const zui = @import("zui");
const styles = @import("styles");

const cls = styles.cls;
const tok = styles.tok;
const rooted = styles.rooted;
const attr = styles.attr;
const Style = zui.Style;
const Element = zui.Element;
const Icon = zui.Icon;
const ui = zui.ui;
const Build = ui.Build;

const default_size = [2]u32{ 1280, 800 };
/// B2Course's `(max-width: 900px)`, where the rail turns into a drawer.
const narrow_width = 900;

fn c(t: zui.style.ColorToken) zui.style.ColorRef {
    return .{ .token = t };
}

/// Rules under descendant selectors, written as classes.
const local = struct {
    /// `.rail-btn:not(.on):hover`
    const rail_btn_idle: Style = .{ .hover = &.{ .background = &.{.color(c(tok.hover))} } };
    /// `.rail-btn.theme-btn .ti`
    const ti: Style = .{ .position = .absolute, .display = .inline_flex };
    /// `.tb-search .tb-label`, and the labels the narrow layouts shed.
    const search_label: Style = .{
        .flex_grow = 1,
        .text_align = .left,
        .media = &.{.{ .max_width = 1280, .style = &.{ .display = .none } }},
    };
    const tb_label: Style = .{ .media = &.{.{ .max_width = 1040, .style = &.{ .display = .none } }} };
    /// `.tb-search .keys`
    const keys: Style = .{
        .display = .inline_flex,
        .gap = .px(3),
        .media = &.{.{ .max_width = 1040, .style = &.{ .display = .none } }},
    };
    /// `.rail-shell[data-open='false']` and what it does to the rail.
    const rail_shell_closed: Style = .{ .width = .zero };
    const rail_closed: Style = .{
        .transform = .{ .x = .{ .calc = .{ .pct = -100, .px = -14 } }, .sx = 0.96, .sy = 0.96 },
        .opacity = 0,
        .pointer_events = false,
    };
    /// `.crumbs > :not(:last-child)`, which narrow windows shed.
    const crumb_lead: Style = .{ .media = &.{.{ .max_width = 760, .style = &.{ .display = .none } }} };
    /// `.shell[data-rail='closed'] .topbar`
    const topbar_closed: Style = .{ .padding = .{ .left = .px(14) } };
    /// The same on narrow windows, whose rule comes later.
    const topbar_narrow: Style = .{ .padding = .{ .left = .px(12) } };
    const title_row: Style = .{ .display = .flex, .align_items = .baseline, .gap = .px(12), .flex_wrap = .wrap };
    const empty_pad: Style = .{ .padding = .all(.px(32)) };
};

const icons = struct {
    fn rect(comptime x: f32, comptime y: f32, comptime w: f32, comptime h: f32, comptime r: f32) []const u8 {
        return std.fmt.comptimePrint("M{d} {d}h{d}a{d} {d} 0 0 1 {d} {d}v{d}a{d} {d} 0 0 1 {d} {d}h{d}a{d} {d} 0 0 1 {d} {d}v{d}a{d} {d} 0 0 1 {d} {d}z", .{
            x + r, y, w - 2 * r, r, r, r, r, h - 2 * r, r, r, -r, r, -(w - 2 * r), r, r, -r, -r, -(h - 2 * r), r, r, r, -r,
        });
    }
    fn circle(comptime x: f32, comptime y: f32, comptime r: f32) []const u8 {
        return std.fmt.comptimePrint("M{d} {d}a{d} {d} 0 1 0 {d} 0a{d} {d} 0 1 0 {d} 0z", .{ x - r, y, r, r, 2 * r, r, r, -2 * r });
    }
    fn line(comptime ds: []const []const u8) Icon {
        comptime var parts: [ds.len]Icon.Part = undefined;
        inline for (ds, 0..) |d, i| parts[i] = .{ .d = d, .stroke = 1.7 };
        const final = parts;
        return .{ .parts = &final };
    }

    const logo: Icon = .{ .view = 32, .parts = &.{
        .{ .d = "M15 9.6C11.6 7.6 8 7.1 4.6 7.7v16.8c3.4-.6 7 0 10.4 2z", .fill = true, .stroke = 1.6 },
        .{ .d = "M18.6 9.4 27.6 16.9 18.6 24.4z", .fill = true, .stroke = 2.6 },
        .{ .d = "M8 13.1c1.5-.2 3 .1 4.4.8M8 17.1c1.5-.2 3 .1 4.4.8", .stroke = 1.6, .cut = true },
    } };
    const library = line(&.{ rect(4, 4, 6.5, 6.5, 1.6), rect(13.5, 4, 6.5, 6.5, 1.6), rect(4, 13.5, 6.5, 6.5, 1.6), rect(13.5, 13.5, 6.5, 6.5, 3.25) });
    const layers = line(&.{ "M12 3.5l8.5 4.5-8.5 4.5L3.5 8 12 3.5z", "M3.5 12.2l8.5 4.5 8.5-4.5M3.5 16.2l8.5 4.5 8.5-4.5" });
    const code = line(&.{"M8 8l-4 4 4 4M16 8l4 4-4 4M14 5l-4 14"});
    const plug = line(&.{"M9 3v4.5M15 3v4.5M6.5 7.5h11V11a5.5 5.5 0 0 1-11 0V7.5zM12 16.5V21"});
    const quill = line(&.{ "M20 4C13 4 7.5 8.5 6 15.5L4.5 20", "M6.6 13.5H12c4.2-1.6 6.8-5 8-9.5", "M8.5 10h6" });
    const eye_off = line(&.{"M3 3l18 18M10.6 10.6a2 2 0 0 0 2.8 2.8M9.9 5.1A10.4 10.4 0 0 1 12 5c6 0 9.5 7 9.5 7a16.8 16.8 0 0 1-3.1 4.3M6.6 6.6C4.2 8.3 2.5 12 2.5 12s3.5 7 9.5 7c1.4 0 2.7-.3 3.9-.8"});
    const sun = line(&.{ circle(12, 12, 4), "M12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4" });
    const moon = line(&.{"M20 14.5A8 8 0 0 1 9.5 4a8 8 0 1 0 10.5 10.5z"});
    const gear = line(&.{ circle(12, 12, 3), "M19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.8-.3 1.7 1.7 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.7 1.7 0 0 0 .3-1.8 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.8l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.8.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.8V9a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z" });
    const panel_close = line(&.{ rect(3, 4, 18, 16, 2.5), "M9 4v16M16 9.5 13.5 12l2.5 2.5" });
    const panel_open = line(&.{ rect(3, 4, 18, 16, 2.5), "M9 4v16M13.5 9.5 16 12l-2.5 2.5" });
    const spark = line(&.{ "M12 3l1.8 5.2L19 10l-5.2 1.8L12 17l-1.8-5.2L5 10l5.2-1.8L12 3z", "M19 16l.7 2.3L22 19l-2.3.7L19 22l-.7-2.3L16 19l2.3-.7L19 16z" });
    const search = line(&.{ circle(11, 11, 7), "M20 20l-3.5-3.5" });
    const win_min = line(&.{"M6 12h12"});
    const win_max = line(&.{rect(6, 6, 12, 12, 2)});
    const win_restore = line(&.{ rect(5, 9, 10, 10, 2), "M9 5h8a2 2 0 0 1 2 2v8" });
    const close = line(&.{"M6 6l12 12M18 6L6 18"});
    const upload = line(&.{"M12 20V9M7 14l5-5 5 5M5 4h14"});
    const plus = line(&.{"M12 5v14M5 12h14"});
    const arrow = line(&.{"M5 12h14M13 6l6 6-6 6"});
    const chevron: Icon = .{ .view = 12, .parts = &.{.{ .d = "M3 4.5L6 7.5L9 4.5", .stroke = 1.5 }} };
};

const Page = enum { library, course, studio, plugins, author };

const nav = [_]struct { page: Page, label: []const u8, icon: *const Icon }{
    .{ .page = .library, .label = "Library", .icon = &icons.library },
    .{ .page = .course, .label = "Course", .icon = &icons.layers },
    .{ .page = .studio, .label = "Studio", .icon = &icons.code },
    .{ .page = .plugins, .label = "Plugins", .icon = &icons.plug },
    .{ .page = .author, .label = "Author", .icon = &icons.quill },
};

const Pack = struct { id: ?attr.theme_pack, name: []const u8, stops: [4]zui.Color };

const packs = [_]Pack{
    .{ .id = null, .name = "Studio Mono", .stops = .{ .hex("#0D0D0D"), .hex("#1B1B1B"), .hex("#2E2E2E"), .hex("#8E8E8E") } },
    .{ .id = .@"moon-haze", .name = "Moon Haze", .stops = .{ .hex("#3A404E"), .hex("#A19E99"), .hex("#E2D8C7"), .hex("#747883") } },
    .{ .id = .@"moss-light", .name = "Moss Light", .stops = .{ .hex("#DFE3D3"), .hex("#A6B79C"), .hex("#5D765D"), .hex("#223225") } },
    .{ .id = .@"cedar-smoke", .name = "Cedar Smoke", .stops = .{ .hex("#1E1A17"), .hex("#3A312A"), .hex("#685B50"), .hex("#A09487") } },
    .{ .id = .@"snow-country", .name = "Snow Country", .stops = .{ .hex("#D6DADF"), .hex("#C7CDD4"), .hex("#9BA2AC"), .hex("#59606B") } },
    .{ .id = .@"fuji-morning", .name = "Fuji Morning", .stops = .{ .hex("#F4EAE2"), .hex("#ECC8B8"), .hex("#C0B7BE"), .hex("#7989A7") } },
    .{ .id = .@"lantern-dusk", .name = "Lantern Dusk", .stops = .{ .hex("#28344F"), .hex("#65637A"), .hex("#C1AC9A"), .hex("#BDA5A3") } },
    .{ .id = .@"shrine-gate", .name = "Shrine Gate", .stops = .{ .hex("#10121E"), .hex("#2D1827"), .hex("#7C2D32"), .hex("#C57B71") } },
    .{ .id = .@"red-horizon", .name = "Red Horizon", .stops = .{ .hex("#0C0B0C"), .hex("#7A2621"), .hex("#D7585E"), .hex("#EEB0BD") } },
};

/// The theme pack button's color stops, one style each, with `.tp-pill span`.
const pill_stops = blk: {
    var out: [packs.len][4]Style = undefined;
    for (packs, 0..) |p, i| {
        for (p.stops, 0..) |stop, j| out[i][j] = .{ .height = .pct(100), .background = &.{.color(.of(stop))} };
    }
    break :blk out;
};

/// Styles of rules under the root's attributes, for the current attributes.
const Rooted = struct {
    bg_grid: Style,
    ti_sun: Style,
    ti_moon: Style,
    rail_shell: Style,
    rail: Style,
    rail_stag: Style,
    rail_ind: Style,
    topbar_shell: Style,
    topbar_inner: Style,
    topbar: Style,
    tb_rail_btn: Style,
    page: Style,
    page_header: Style,

    fn of(a: styles.Attrs) Rooted {
        var r: Rooted = undefined;
        inline for (@typeInfo(Rooted).@"struct".field_names) |name| @field(r, name) = @field(rooted, name)(a);
        return r;
    }
};

const ToggleTheme = struct {};
const NextPack = struct {};
const NextDensity = struct {};
const NextRadius = struct {};

const Shell = struct {
    app: *zui.App,
    attrs: styles.Attrs = .{ .theme = .dark, .grid = .on },
    pack: usize = 0,
    composed: styles.Composed = .{},
    theme: zui.Theme = .{},
    rooted: Rooted = undefined,
    page: Page = .library,
    /// The rail on wide windows, a preference.
    rail_open: bool = true,
    /// The rail on narrow ones, a drawer over the page that starts closed.
    drawer_open: bool = false,
    narrow: ?bool = null,
    /// Whether the rail shows, of the two, in this render.
    rail_shown: bool = true,
    /// Copies of the empty-state box after the first, to give the page something to scroll.
    fill: u32 = 0,
    content_scroll: zui.element.Scroll = .{},
    /// Where the page itself starts scrolled, on windows narrow enough that it scrolls.
    page_scroll: f32 = 0,
    /// Draws minimize, maximize and close: the window has no system title bar.
    controls: bool = true,
    maximized: bool = false,

    /// Applies `attrs`: the theme the view draws with and the rooted styles.
    fn apply(self: *Shell) void {
        self.composed = styles.compose(self.attrs);
        self.theme = self.composed.theme();
        self.rooted = .of(self.attrs);
        self.app.setTheme(&self.theme);
    }

    fn changed(self: *Shell, cx: *zui.EventCx) void {
        self.apply();
        cx.notify();
    }

    fn toggleTheme(self: *Shell, cx: *zui.EventCx, _: *const ToggleTheme) void {
        self.attrs.theme = if (self.attrs.theme == .light) .dark else .light;
        self.changed(cx);
    }
    fn nextPack(self: *Shell, cx: *zui.EventCx, _: *const NextPack) void {
        self.pack = (self.pack + 1) % packs.len;
        self.attrs.theme_pack = packs[self.pack].id;
        self.changed(cx);
    }
    fn nextDensity(self: *Shell, cx: *zui.EventCx, _: *const NextDensity) void {
        self.attrs.density = if (self.attrs.density) |d| switch (d) {
            .compact => .spacious,
            .spacious => null,
        } else .compact;
        self.changed(cx);
    }
    fn nextRadius(self: *Shell, cx: *zui.EventCx, _: *const NextRadius) void {
        self.attrs.radius = if (self.attrs.radius) |r| switch (r) {
            .sharp => .round,
            .round => null,
        } else .sharp;
        self.changed(cx);
    }
    fn clickTheme(self: *Shell, cx: *zui.EventCx) void {
        self.toggleTheme(cx, &.{});
    }
    fn clickRail(self: *Shell, cx: *zui.EventCx) void {
        if (self.narrow == true) self.drawer_open = !self.drawer_open else self.rail_open = !self.rail_open;
        cx.notify();
    }
    fn clickScrim(self: *Shell, cx: *zui.EventCx) void {
        self.drawer_open = false;
        cx.notify();
    }

    pub fn render(self: *Shell, cx: *zui.RenderCx) *Element {
        const b = cx.build;
        self.maximized = cx.isMaximized();
        // B2Course's narrow layout, below 900 px: the rail becomes a drawer, closed when the
        // window crosses the line.
        const narrow = cx.windowSize()[0] <= narrow_width;
        if (self.narrow != null and self.narrow != narrow) self.drawer_open = false;
        self.narrow = narrow;
        self.rail_shown = if (narrow) self.drawer_open else self.rail_open;
        return ui.div(b, .{ .class = &.{&cls.app}, .key_context = "Shell", .actions = &.{
            cx.on(self, toggleTheme, .{}),
            cx.on(self, nextPack, .{}),
            cx.on(self, nextDensity, .{}),
            cx.on(self, nextRadius, .{}),
        } })
            .child(ui.div(b, .{ .class = &.{&cls.bg_grid}, .style = self.rooted.bg_grid }))
            .child(ui.div(b, .{ .class = &.{&cls.shell} })
                .child(self.rail(cx))
                .child(if (self.narrow == true and self.drawer_open) ui.div(b, .{ .class = &.{&cls.rail_scrim}, .on_click = cx.on(self, clickScrim, .{}) }) else null)
                .child(ui.div(b, .{ .class = &.{&cls.main} })
                .child(self.topbar(cx))
                .child(ui.div(b, .{ .class = &.{&cls.main_body} })
                .child(ui.div(b, .{ .class = &.{&cls.content}, .scroll = &self.content_scroll }).child(self.library(b))))))
            .child(statusbar(b));
    }

    fn rail(self: *Shell, cx: *zui.RenderCx) *Element {
        const b = cx.build;
        var shell_style = self.rooted.rail_shell;
        var rail_style = self.rooted.rail;
        if (!self.rail_shown) {
            shell_style.merge(&local.rail_shell_closed);
            rail_style.merge(&local.rail_closed);
        }
        const stag = self.rooted.rail_stag;
        const active: usize = @backingInt(self.page);
        var ind = self.rooted.rail_ind;
        ind.merge(&.{ .transform = .{ .y = .px(@as(f32, @floatFromInt(active)) * 48) } });

        const nav_el = ui.div(b, .{ .class = &.{&cls.rail_nav} })
            .child(ui.div(b, .{ .class = &.{&cls.rail_ind}, .style = ind }));
        for (nav) |item| {
            const on = item.page == self.page;
            const btn = ui.div(b, .{
                .key = .of(item.label),
                .class = if (on) &.{ &cls.rail_btn, &cls.rail_stag, &cls.rail_btn_on } else &.{ &cls.rail_btn, &cls.rail_stag, &local.rail_btn_idle },
                .style = stag,
                .focus = .of(item.label),
            })
                .child(ui.icon(b, .{}, item.icon, 19))
                .child(ui.text(b, .{ .class = &.{&cls.rail_tip} }, item.label));
            nav_el.add(btn);
        }

        const theme_btn = ui.div(b, .{ .class = &.{ &cls.rail_btn, &cls.rail_btn_sm, &cls.rail_stag, &local.rail_btn_idle }, .style = stag, .focus = .of("theme"), .on_click = cx.on(self, clickTheme, .{}) })
            .child(ui.div(b, .{ .class = &.{&local.ti}, .style = self.rooted.ti_sun }).child(ui.icon(b, .{}, &icons.sun, 17)))
            .child(ui.div(b, .{ .class = &.{&local.ti}, .style = self.rooted.ti_moon }).child(ui.icon(b, .{}, &icons.moon, 17)));

        return ui.div(b, .{ .class = &.{&cls.rail_shell}, .style = shell_style })
            .child(ui.div(b, .{ .class = &.{&cls.rail}, .style = rail_style })
            .child(ui.div(b, .{ .class = &.{ &cls.rail_logo, &cls.rail_stag }, .style = stag, .focus = .of("logo") }).child(ui.icon(b, .{}, &icons.logo, 26)))
            .child(ui.div(b, .{ .class = &.{ &cls.rail_sep, &cls.rail_stag }, .style = stag }))
            .child(nav_el)
            .child(ui.div(b, .{ .class = &.{&cls.rail_foot} })
            .child(railButton(b, stag, "focus", &icons.eye_off))
            .child(theme_btn)
            .child(railButton(b, stag, "settings", &icons.gear))
            .child(ui.div(b, .{ .class = &.{ &cls.rail_sep, &cls.rail_stag }, .style = stag }))
            .child(ui.div(b, .{ .class = &.{ &cls.rail_btn, &cls.rail_btn_sm, &cls.rail_stag, &local.rail_btn_idle }, .style = stag, .focus = .of("hide"), .on_click = cx.on(self, clickRail, .{}) })
            .child(ui.icon(b, .{}, &icons.panel_close, 17)))));
    }

    fn railButton(b: *Build, stag: Style, name: []const u8, icon: *const Icon) *Element {
        return ui.div(b, .{ .key = .of(name), .class = &.{ &cls.rail_btn, &cls.rail_btn_sm, &cls.rail_stag, &local.rail_btn_idle }, .style = stag, .focus = .of(name) })
            .child(ui.icon(b, .{}, icon, 17));
    }

    fn topbar(self: *Shell, cx: *zui.RenderCx) *Element {
        const b = cx.build;
        var bar = self.rooted.topbar;
        if (!self.rail_shown) bar.merge(if (self.narrow == true) &local.topbar_narrow else &local.topbar_closed);
        const show = ui.div(b, .{
            .class = if (self.rail_shown) &.{&cls.tb_rail_btn} else &.{ &cls.tb_rail_btn, &cls.tb_rail_btn_show },
            .style = self.rooted.tb_rail_btn,
            .focus = if (self.rail_shown) .none else .of("show-rail"),
            .on_click = cx.on(self, clickRail, .{}),
        }).child(ui.icon(b, .{}, &icons.panel_open, 17));
        const pack = packs[self.pack];
        const pill = ui.div(b, .{ .class = &.{&cls.tp_pill} });
        for (&pill_stops[self.pack]) |*stop| pill.add(ui.div(b, .{ .class = &.{stop} }));

        return ui.div(b, .{ .class = &.{&cls.topbar_shell}, .style = self.rooted.topbar_shell })
            .child(ui.div(b, .{ .class = &.{&cls.topbar_inner}, .style = self.rooted.topbar_inner })
            .child(ui.div(b, .{ .class = &.{&cls.topbar}, .style = bar, .window_region = .drag })
            .child(ui.div(b, .{ .class = &.{&cls.tb_left} })
                .child(show)
                .child(ui.div(b, .{ .class = &.{&cls.crumbs} })
                .child(ui.text(b, .{ .class = &.{ &cls.crumb, &local.crumb_lead } }, "B2Course"))
                .child(ui.text(b, .{ .class = &.{ &cls.crumb_sep, &local.crumb_lead } }, "/"))
                .child(ui.text(b, .{ .class = &.{ &cls.crumb, &cls.crumb_cur } }, "Library"))))
            .child(ui.div(b, .{ .class = &.{&cls.tb_center} }))
            .child(ui.div(b, .{ .class = &.{&cls.tb_right} })
            .child(ui.div(b, .{ .class = &.{ &cls.btn, &cls.ag_trigger }, .focus = .of("ask") })
                .child(ui.icon(b, .{}, &icons.spark, 15))
                .child(ui.text(b, .{ .class = &.{&local.tb_label} }, "Ask")))
            .child(ui.div(b, .{ .class = &.{&cls.tb_search}, .focus = .of("jump") })
                .child(ui.icon(b, .{}, &icons.search, 15))
                .child(ui.text(b, .{ .class = &.{ &local.tb_label, &local.search_label } }, "Jump to…"))
                .child(ui.div(b, .{ .class = &.{&local.keys} })
                .child(ui.text(b, .{ .class = &.{&cls.kbd} }, "Space"))
                .child(ui.text(b, .{ .class = &.{&cls.kbd} }, "F"))))
            .child(ui.div(b, .{ .class = &.{&cls.tp_wrap} })
                .child(ui.div(b, .{ .class = &.{ &cls.btn, &cls.tp_trigger }, .focus = .of("pack") })
                .child(pill)
                .child(ui.text(b, .{ .class = &.{&cls.tp_name} }, pack.name))
                .child(ui.icon(b, .{}, &icons.chevron, 11))))
            .child(if (self.controls) self.windowControls(b) else null))));
    }

    /// Only where the window has no system title bar, as in B2Course's desktop app.
    fn windowControls(self: *Shell, b: *Build) *Element {
        return ui.div(b, .{ .class = &.{&cls.win_ctrls} })
            .child(ui.div(b, .{ .class = &.{&cls.win_btn}, .focus = .of("min"), .window_region = .minimize }).child(ui.icon(b, .{}, &icons.win_min, 16)))
            .child(ui.div(b, .{ .class = &.{&cls.win_btn}, .focus = .of("max"), .window_region = .maximize }).child(ui.icon(b, .{}, if (self.maximized) &icons.win_restore else &icons.win_max, 16)))
            .child(ui.div(b, .{ .class = &.{ &cls.win_btn, &cls.win_btn_close }, .focus = .of("close"), .window_region = .close }).child(ui.icon(b, .{}, &icons.close, 16)));
    }

    fn library(self: *Shell, b: *Build) *Element {
        return ui.div(b, .{ .class = &.{&cls.page}, .style = self.rooted.page })
            .child(ui.div(b, .{ .class = &.{ &cls.page_header, &cls.lib_head }, .style = self.rooted.page_header })
                .child(ui.div(b, .{})
                    .child(ui.text(b, .{ .class = &.{&cls.eyebrow} }, "Library"))
                    .child(ui.div(b, .{ .class = &.{&local.title_row} })
                    .child(ui.text(b, .{ .class = &.{&cls.h1} }, "Your courses"))
                    .child(ui.text(b, .{ .class = &.{ &cls.label, &cls.mono } }, "0 courses · 0 chapters"))))
                .child(ui.div(b, .{ .class = &.{&cls.lib_actions} })
                .child(button(b, "open", &icons.upload, "Open file", null))
                .child(button(b, "link", &icons.plus, "Add from link", null))
                .child(button(b, "book", null, "Book to course", &icons.arrow))))
            .child(self.list(b));
    }

    fn list(self: *Shell, b: *Build) *Element {
        const l = ui.div(b, .{ .class = &.{&cls.lib_list} });
        for (0..self.fill + 1) |_| _ = l.child(ui.div(b, .{ .class = &.{ &cls.panel, &cls.empty, &local.empty_pad } })
            .child(ui.text(b, .{}, "No courses yet. Open a course file, add one from a link, or turn a book into a course.")));
        return l;
    }

    fn button(b: *Build, name: []const u8, before: ?*const Icon, label: []const u8, after: ?*const Icon) *Element {
        const e = ui.div(b, .{ .key = .of(name), .class = &.{ &cls.btn, &cls.btn_sm }, .focus = .of(name) });
        if (before) |i| _ = e.child(ui.icon(b, .{}, i, 14));
        _ = e.child(ui.text(b, .{}, label));
        if (after) |i| _ = e.child(ui.icon(b, .{}, i, 13));
        return e;
    }

    fn statusbar(b: *Build) *Element {
        return ui.div(b, .{ .class = &.{&cls.statusbar} })
            .child(ui.div(b, .{ .class = &.{&cls.sb_left} }).child(ui.text(b, .{ .class = &.{&cls.mode} }, "NORMAL")))
            .child(ui.div(b, .{ .class = &.{&cls.sb_right} }));
    }
};

/// `theme=light,pack=moss-light,density=compact,radius=round,grid=off,rail=closed,fill=12,scroll=300`
fn setOptions(shell: *Shell, spec: []const u8) !void {
    var it = std.mem.tokenizeScalar(u8, spec, ',');
    while (it.next()) |kv| {
        const eq = std.mem.indexOfScalar(u8, kv, '=') orelse return error.BadOption;
        const k = kv[0..eq];
        const v = kv[eq + 1 ..];
        if (std.mem.eql(u8, k, "theme")) {
            shell.attrs.theme = std.meta.stringToEnum(attr.theme, v) orelse return error.BadOption;
        } else if (std.mem.eql(u8, k, "pack")) {
            shell.pack = for (packs, 0..) |p, i| {
                if (p.id != null and std.mem.eql(u8, @tagName(p.id.?), v)) break i;
            } else 0;
            shell.attrs.theme_pack = packs[shell.pack].id;
        } else if (std.mem.eql(u8, k, "density")) {
            shell.attrs.density = std.meta.stringToEnum(attr.density, v);
        } else if (std.mem.eql(u8, k, "radius")) {
            shell.attrs.radius = std.meta.stringToEnum(attr.radius, v);
        } else if (std.mem.eql(u8, k, "grid")) {
            shell.attrs.grid = if (std.mem.eql(u8, v, "off")) null else .on;
        } else if (std.mem.eql(u8, k, "rail")) {
            shell.rail_open = !std.mem.eql(u8, v, "closed");
        } else if (std.mem.eql(u8, k, "drawer")) {
            shell.drawer_open = std.mem.eql(u8, v, "open");
        } else if (std.mem.eql(u8, k, "fill")) {
            shell.fill = try std.fmt.parseInt(u32, v, 10);
        } else if (std.mem.eql(u8, k, "scroll")) {
            shell.content_scroll.offset[1] = try std.fmt.parseFloat(f32, v);
        } else if (std.mem.eql(u8, k, "page")) {
            shell.page_scroll = try std.fmt.parseFloat(f32, v);
        } else return error.BadOption;
    }
}

/// Presses `keys` ("t ctrl-shift-l") and clicks at `clicks` ("40,729 1100,28") through the
/// window's input, drawing after each.
fn drive(window: *zui.app.Window, atlas: zui.scene.Atlas, keys: []const u8, clicks: []const u8) !void {
    var ks = std.mem.tokenizeScalar(u8, keys, ' ');
    while (ks.next()) |name| {
        const k = try zui.input.Keystroke.parse(name);
        _ = try window.handle(.{ .key_down = .{ .window = 0, .code = k.code, .mods = k.mods, .repeat = false } }, 0);
        try window.app.graph.flush();
        _ = try window.draw(atlas);
    }
    var cs = std.mem.tokenizeScalar(u8, clicks, ' ');
    while (cs.next()) |xy| {
        var parts = std.mem.splitScalar(u8, xy, ',');
        const x = try std.fmt.parseFloat(f32, parts.first());
        const y = try std.fmt.parseFloat(f32, parts.next() orelse return error.InvalidClick);
        const b: zui.core.event.Button = .{ .window = 0, .x = x, .y = y, .button = .left, .clicks = 1, .mods = .{} };
        _ = try window.handle(.{ .mouse_moved = .{ .window = 0, .x = x, .y = y, .mods = .{} } }, 0);
        _ = try window.handle(.{ .mouse_down = b }, 0);
        _ = try window.handle(.{ .mouse_up = b }, 0);
        try window.app.graph.flush();
        _ = try window.draw(atlas);
    }
}

/// Moves and presses the mouse as `steps` say ("move:x,y down:x,y up:x,y wait:ms", as
/// examples/shot.mjs takes them), drawing a frame every 16 ms of a wait.
fn driveMouse(window: *zui.app.Window, atlas: zui.scene.Atlas, steps: []const u8) !void {
    var now: i64 = 0;
    var it = std.mem.tokenizeScalar(u8, steps, ' ');
    while (it.next()) |step| {
        const colon = std.mem.indexOfScalar(u8, step, ':') orelse return error.InvalidMouse;
        const kind = step[0..colon];
        if (std.mem.eql(u8, kind, "wait")) {
            const end = now + try std.fmt.parseInt(i64, step[colon + 1 ..], 10);
            while (now < end) {
                now = @min(end, now + 16);
                try window.tick(now);
                _ = try window.draw(atlas);
            }
            continue;
        }
        var parts = std.mem.splitScalar(u8, step[colon + 1 ..], ',');
        const x = try std.fmt.parseFloat(f32, parts.first());
        const y = try std.fmt.parseFloat(f32, parts.next() orelse return error.InvalidMouse);
        const b: zui.core.event.Button = .{ .window = 0, .x = x, .y = y, .button = .left, .clicks = 1, .mods = .{} };
        const e: zui.core.event.Event = if (std.mem.eql(u8, kind, "move"))
            .{ .mouse_moved = .{ .window = 0, .x = x, .y = y, .mods = .{} } }
        else if (std.mem.eql(u8, kind, "down"))
            .{ .mouse_down = b }
        else if (std.mem.eql(u8, kind, "up"))
            .{ .mouse_up = b }
        else
            return error.InvalidMouse;
        _ = try window.handle(e, now);
        _ = try window.draw(atlas);
    }
}

/// B2Course's rule for the system title bar: kept on macOS and tiling window managers, where
/// the app's own would be in the way, and replaced elsewhere; `B2COURSE_NATIVE_DECORATIONS`
/// overrides it.
fn nativeDecorations(env: *const std.process.Environ.Map) bool {
    if (env.get("B2COURSE_NATIVE_DECORATIONS")) |v| {
        const t = std.mem.trim(u8, v, " ");
        for ([_][]const u8{ "1", "true", "yes" }) |y| if (std.ascii.eqlIgnoreCase(t, y)) return true;
        for ([_][]const u8{ "0", "false", "no" }) |n| if (std.ascii.eqlIgnoreCase(t, n)) return false;
    }
    if (builtin.os.tag == .macos) return true;
    if (builtin.os.tag != .linux) return false;
    for ([_][]const u8{ "HYPRLAND_INSTANCE_SIGNATURE", "SWAYSOCK", "I3SOCK" }) |k| {
        if (env.get(k)) |v| if (v.len > 0) return true;
    }
    const tiling = [_][]const u8{ "hyprland", "sway", "i3", "niri", "river", "bspwm", "dwm", "awesome", "qtile", "xmonad" };
    for ([_][]const u8{ "XDG_CURRENT_DESKTOP", "XDG_SESSION_DESKTOP" }) |k| {
        var it = std.mem.splitScalar(u8, env.get(k) orelse continue, ':');
        while (it.next()) |part| for (tiling) |wm| {
            if (std.ascii.eqlIgnoreCase(std.mem.trim(u8, part, " "), wm)) return true;
        };
    }
    return false;
}

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var out: ?[]const u8 = null;
    var scale: f32 = 1;
    var options: []const u8 = "";
    var dump = false;
    var keys: []const u8 = "";
    var clicks: []const u8 = "";
    var mouse: []const u8 = "";
    var size = default_size;
    for (args) |a| if (std.mem.eql(u8, a, "--dump")) {
        dump = true;
    };
    var i: usize = 1;
    while (i + 1 < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--out")) {
            i += 1;
            out = args[i];
        } else if (std.mem.eql(u8, args[i], "--scale")) {
            i += 1;
            scale = try std.fmt.parseFloat(f32, args[i]);
        } else if (std.mem.eql(u8, args[i], "--set")) {
            i += 1;
            options = args[i];
        } else if (std.mem.eql(u8, args[i], "--keys")) {
            i += 1;
            keys = args[i];
        } else if (std.mem.eql(u8, args[i], "--size")) {
            i += 1;
            var it = std.mem.splitScalar(u8, args[i], ',');
            for (&size) |*n| n.* = try std.fmt.parseInt(u32, it.next() orelse return error.InvalidSize, 10);
        } else if (std.mem.eql(u8, args[i], "--click")) {
            i += 1;
            clicks = args[i];
        } else if (std.mem.eql(u8, args[i], "--mouse")) {
            i += 1;
            mouse = args[i];
        }
    }

    const app = try zui.App.create(gpa, .{
        .default_font = .{ .bytes = .{ .name = "Outfit", .data = zui.bundled_fonts.outfit } },
    });
    defer app.destroy();
    _ = try app.fonts.addFamily("JetBrains Mono", zui.bundled_fonts.jetbrains_mono);
    try app.keymap.bind("t", .of(NextPack{}), "Shell");
    try app.keymap.bind("d", .of(NextDensity{}), "Shell");
    try app.keymap.bind("r", .of(NextRadius{}), "Shell");
    try app.keymap.bind("ctrl-shift-l", .of(ToggleTheme{}), "Shell");
    const shell_view = try app.view(Shell, .{ .app = app });
    const shell = shell_view.get(app).?;
    try setOptions(shell, options);
    shell.apply();
    const bg = shell.theme.color(tok.bg);

    if (dump) {
        var h: zui.app.Headless = .init(app, shell_view, .{ @floatFromInt(size[0]), @floatFromInt(size[1]) });
        defer h.deinit();
        try h.settle();
        var buf: [4096]u8 = undefined;
        var w = std.Io.File.stdout().writer(init.io, &buf);
        try h.dump(&w.interface);
        try w.interface.flush();
        return;
    }
    if (out) |path| {
        // The GPU device needs SDL started.
        var platform = try zui.platform.Platform.init();
        defer platform.deinit();
        var renderer = try zui.render.Renderer.initHeadless(gpa);
        defer renderer.deinit();
        var window: zui.app.Window = .init(app, shell_view, .{ @floatFromInt(size[0]), @floatFromInt(size[1]) }, scale);
        defer window.deinit();
        window.frame.viewport.offset[1] = shell.page_scroll;
        _ = try window.draw(renderer.atlas());
        try drive(&window, renderer.atlas(), keys, clicks);
        try driveMouse(&window, renderer.atlas(), mouse);
        if (window.needsFrame()) _ = try window.draw(renderer.atlas());
        const px = [2]u32{ @intFromFloat(@as(f32, @floatFromInt(size[0])) * scale), @intFromFloat(@as(f32, @floatFromInt(size[1])) * scale) };
        const pixels = try renderer.snapshot(gpa, &window.scene, px, bg);
        defer gpa.free(pixels);
        const file = try std.Io.Dir.cwd().createFile(init.io, path, .{});
        defer file.close(init.io);
        var buf: [64 * 1024]u8 = undefined;
        var w = file.writer(init.io, &buf);
        try zui.core.png.writeRgba(&w.interface, px[0], px[1], pixels);
        try w.interface.flush();
        return;
    }
    const decorated = nativeDecorations(init.environ_map);
    shell.controls = !decorated;
    try zui.app.run(app, shell_view, .{ .title = "B2Course", .size = size, .background = bg, .decorated = decorated });
}
