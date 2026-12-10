//! The Library course card from B2Course, built from elements with its CSS written as styles
//! (`reference.html` is the same card in the browser). Without arguments it opens a window
//! where the buttons hover, press and take focus (Tab shows the ring), Continue (or `c`)
//! advances the progress and Update (or `u`) resets it. `--out card.png --scale 2` renders
//! headless for `parity.sh`; `--hover x,y` and `--tab n` render those states.

const std = @import("std");
const zui = @import("zui");

const Color = zui.Color;
const Scene = zui.scene.Scene;
const Style = zui.Style;
const Element = zui.Element;
const ui = zui.ui;
const st = zui.style;

const size = [2]u32{ 768, 302 };

const tok = struct {
    const bg: st.ColorToken = @fromBackingInt(@intCast(0));
    const panel: st.ColorToken = @fromBackingInt(@intCast(1));
    const panel_2: st.ColorToken = @fromBackingInt(@intCast(2));
    const panel_3: st.ColorToken = @fromBackingInt(@intCast(3));
    const line: st.ColorToken = @fromBackingInt(@intCast(4));
    const fg: st.ColorToken = @fromBackingInt(@intCast(5));
    const fg_2: st.ColorToken = @fromBackingInt(@intCast(6));
    const accent: st.ColorToken = @fromBackingInt(@intCast(7));
    const accent_ink: st.ColorToken = @fromBackingInt(@intCast(8));
    const info: st.ColorToken = @fromBackingInt(@intCast(9));
    const info_ink: st.ColorToken = @fromBackingInt(@intCast(10));
    const line_2: st.ColorToken = @fromBackingInt(@intCast(11));
    const hover: st.ColorToken = @fromBackingInt(@intCast(12));

    const r_xs: st.LenToken = @fromBackingInt(@intCast(0));
    const r_md: st.LenToken = @fromBackingInt(@intCast(1));
    const r: st.LenToken = @fromBackingInt(@intCast(2));
    const r_pill: st.LenToken = @fromBackingInt(@intCast(3));
    const fs: st.LenToken = @fromBackingInt(@intCast(4));

    const font_ui: st.FontToken = @fromBackingInt(@intCast(0));
    const font_code: st.FontToken = @fromBackingInt(@intCast(1));
    const shadow: st.ShadowToken = @fromBackingInt(@intCast(0));
    const sheen: st.PaintToken = @fromBackingInt(@intCast(0));
};

fn c(t: st.ColorToken) st.ColorRef {
    return .{ .token = t };
}

const dark: zui.Theme = .{
    .colors = &.{
        .hex("#0d0d0d"),              .hex("#151515"), .hex("#1b1b1b"), .hex("#252525"),
        Color.white.withAlpha(0.075), .hex("#f2f2f2"), .hex("#b3b3b3"), .hex("#ffffff"),
        .hex("#0d0d0d"),              .hex("#6db5ff"), .hex("#8cc5ff"), Color.white.withAlpha(0.13),
        Color.white.withAlpha(0.045),
    },
    .lengths = &.{ 5, 10, 12, 999, 14 },
    .fonts = &.{
        &.{ "Outfit", "system-ui", "-apple-system", "Segoe UI", "sans-serif" },
        &.{ "JetBrains Mono", "ui-monospace", "SFMono-Regular", "Menlo", "monospace" },
    },
    .shadows = &.{&.{
        .{ .y = 1, .color = .of(Color.white.withAlpha(0.04)), .inset = true },
        .{ .y = 14, .blur = 34, .color = .of(Color.black.withAlpha(0.42)) },
    }},
    .paints = &.{&.{.{ .linear = .{ .stops = &.{
        .{ .color = .of(Color.white.withAlpha(0.035)) },
        .{ .color = .of(Color.white.withAlpha(0)), .at = .pct(42) },
    } } }}},
};

const cls = struct {
    const app: Style = .{
        .position = .relative,
        .display = .flex,
        .flex_direction = .column,
        .overflow = .hidden,
        .font = .{ .token = tok.font_ui },
        .font_size = .token(tok.fs),
        .color = c(tok.fg),
        .background = &.{.color(c(tok.bg))},
        .padding = .all(.px(24)),
    };
    const lib_list: Style = .{ .display = .flex, .flex_direction = .column, .gap = .px(14), .width = .px(720) };
    const panel: Style = .{
        .position = .relative,
        .background = &.{ .{ .token = tok.sheen }, .color(c(tok.panel)) },
        .border = .all(1, c(tok.line)),
        .radius = .all(.token(tok.r)),
        .shadow = .{ .token = tok.shadow },
    };
    const course_card: Style = .{ .display = .flex, .gap = .px(18), .padding = .all(.px(16)), .flex_wrap = .wrap };
    const course_body: Style = .{ .flex_grow = 1, .flex_shrink = 1, .flex_basis = .px(320), .min_width = .zero, .display = .flex, .flex_direction = .column, .gap = .px(11) };
    const course_actions: Style = .{
        .display = .flex,
        .align_items = .center,
        .justify_content = .space_between,
        .gap = .px(8),
        .flex_wrap = .wrap,
        .margin = .{ .top = .auto },
        .padding = .{ .top = .px(6) },
        .border = .{ .width = .{ .top = 1 }, .color = c(tok.line) },
    };
    const actions_group: Style = .{ .display = .flex, .align_items = .center, .gap = .px(6), .flex_wrap = .wrap };
    const cover: Style = .{
        .position = .relative,
        .flex_grow = 0,
        .flex_shrink = 0,
        .flex_basis = .px(190),
        .height = .px(220),
        .radius = .all(.token(tok.r_md)),
        .overflow = .hidden,
        .background = &.{.color(.hex("#0a0a0a"))},
    };
    const blob: Style = .{ .position = .absolute, .radius = .all(.pct(50)) };
    const cover_t: Style = .{ .position = .absolute, .inset = .{ .left = .px(16), .bottom = .px(14), .right = .px(16) }, .color = .hex("#ffffff"), .z = 2 };
    const bar: Style = .{ .height = .px(6), .radius = .all(.token(tok.r_xs)), .background = &.{.color(c(tok.panel_3))}, .overflow = .hidden };
    const bar_fill: Style = .{ .height = .pct(100), .radius = .all(.token(tok.r_xs)), .background = &.{.color(c(tok.fg))} };
    const progress_meta: Style = .{ .display = .flex, .justify_content = .space_between, .gap = .px(8), .font_size = .em(0.84), .margin = .{ .bottom = .px(5) } };
    const chips: Style = .{ .display = .flex, .gap = .px(6), .flex_wrap = .wrap };
    const chip: Style = .{
        .display = .inline_flex,
        .align_items = .center,
        .gap = .px(6),
        .padding = .xy(.px(9), .px(3)),
        .radius = .all(.token(tok.r_pill)),
        .background = &.{.color(c(tok.panel_2))},
        .border = .all(1, c(tok.line)),
        .font_size = .em(0.8),
        .color = c(tok.fg_2),
        .white_space = .nowrap,
        .line_height = .{ .factor = 1.4 },
    };
    const chip_info: Style = .{ .color = c(tok.info_ink), .border = .{ .color = .mixed(c(tok.info), 35, .transparent) } };
    const btn: Style = .{
        .display = .inline_flex,
        .align_items = .center,
        .justify_content = .center,
        .gap = .px(8),
        .height = .d(36),
        .min_height = .px(30),
        .padding = .xy(.d(14), .zero),
        .radius = .all(.token(tok.r_md)),
        .border = .all(1, c(tok.line)),
        .background = &.{.color(c(tok.panel_2))},
        .color = c(tok.fg),
        .font_size = .em(0.93),
        .line_height = .{ .factor = 1 },
        .cursor = .pointer,
        .white_space = .nowrap,
        .hover = &.{ .background = &.{.color(c(tok.panel_3))}, .border = .{ .color = c(tok.line_2) } },
        .active = &.{ .transform = .scale(0.95) },
        .focus_visible = &.{ .outline = .{ .width = 2, .color = c(tok.accent), .offset = 2 } },
    };
    const btn_primary: Style = .{
        .background = &.{.color(c(tok.accent))},
        .color = c(tok.accent_ink),
        .border = .{ .color = .transparent },
        .weight = 500,
        .hover = &.{
            .background = &.{.color(c(tok.accent))},
            .border = .{ .color = .transparent },
            .shadow = .{ .list = &.{.{ .y = 6, .blur = 20, .color = .mixed(c(tok.accent), 22, .transparent) }} },
        },
    };
    const btn_ghost: Style = .{
        .background = &.{.color(.transparent)},
        .border = .{ .color = .transparent },
        .color = c(tok.fg_2),
        .hover = &.{ .color = c(tok.fg), .background = &.{.color(c(tok.hover))}, .border = .{ .color = .transparent } },
    };
    const sm: Style = .{ .height = .px(30), .min_height = .px(28), .padding = .xy(.px(10), .zero), .font_size = .em(0.88), .gap = .px(6) };
    const xs: Style = .{ .height = .px(24), .min_height = .px(24), .padding = .xy(.px(8), .zero), .font_size = .em(0.8), .gap = .px(4) };
    const mono: Style = .{ .font = .{ .token = tok.font_code } };
    const muted: Style = .{ .color = c(tok.fg_2) };
    const clamp: Style = .{ .line_clamp = 2, .text_overflow = .ellipsis, .overflow = .hidden };
};

const Blob = struct { size: f32, inset: st.Edges(st.Len), color: Color, opacity: f32 };

fn blob(b: *ui.Build, comptime spec: Blob) *Element {
    const s: Style = comptime .{
        .width = .px(spec.size),
        .height = .px(spec.size),
        .inset = spec.inset,
        .opacity = spec.opacity,
        .background = &.{.{ .radial = .{ .circle = true, .stops = &.{
            .{ .color = .of(spec.color), .at = .pct(0) },
            .{ .color = .transparent, .at = .pct(70) },
        } } }},
    };
    return ui.div(b, .{ .class = &.{cls.blob}, .style = s });
}

const Continue = struct {};
const Reset = struct {};

fn button(b: *ui.Build, comptime classes: []const Style, label: []const u8, comptime focus: []const u8, on_click: ?zui.element.Handler(zui.element.MouseEvent)) *Element {
    return ui.div(b, .{ .class = &[_]Style{cls.btn} ++ classes, .focus = .of(focus), .on_click = on_click }).child(ui.text(b, .{}, label));
}

fn card(b: *ui.Build, app: *App) *Element {
    const cover = ui.div(b, .{ .class = &.{cls.cover} })
        .child(blob(b, .{ .size = 210, .inset = .{ .left = .px(-50), .top = .px(0) }, .color = .hex("#6db5ff"), .opacity = 0.78 }))
        .child(blob(b, .{ .size = 190, .inset = .{ .right = .px(-60), .top = .px(70) }, .color = .hex("#ff5de7"), .opacity = 0.65 }))
        .child(blob(b, .{ .size = 130, .inset = .{ .left = .px(40), .bottom = .px(-40) }, .color = .hex("#fefa3d"), .opacity = 0.5 }))
        .child(ui.div(b, .{ .class = &.{cls.cover_t} })
        .child(ui.text(b, .{ .class = &.{cls.mono}, .style = .{ .font_size = .px(12), .opacity = 0.78 } }, "Zig"))
        .child(ui.text(b, .{ .style = .{ .font_size = .px(26), .weight = 500, .letter_spacing = .em(-0.02), .line_height = .{ .factor = 1.12 } } }, "Zig in Depth")));

    const body = ui.div(b, .{ .class = &.{cls.course_body} })
        .child(ui.div(b, .{})
            .child(ui.text(b, .{ .style = .{ .margin = .{ .bottom = .px(4) }, .font_size = .em(1.3), .weight = 500, .line_height = .{ .factor = 1.25 } } }, "Zig in Depth: Systems Programming"))
            .child(ui.text(b, .{ .class = &.{cls.muted}, .style = .{ .font_size = .em(0.88), .weight = 300 } }, "B2Course · 12 chapters · v1.2.0")))
        .child(ui.div(b, .{ .class = &.{cls.chips} })
            .child(ui.div(b, .{ .class = &.{ cls.chip, cls.chip_info } }).child(ui.text(b, .{}, "Update available"))))
        .child(ui.text(b, .{ .class = &.{ cls.muted, cls.clamp }, .style = .{ .font_size = .em(0.88), .line_height = .{ .factor = 1.5 } } }, "Learn allocators, comptime, error handling and the build system by writing real programs, from a first CLI to a small HTTP server."))
        .child(ui.div(b, .{})
            .child(ui.div(b, .{ .class = &.{cls.progress_meta} })
                .child(ui.text(b, .{ .class = &.{cls.muted} }, "5 of 12 chapters · 2h 10m"))
                .child(ui.textf(b, .{ .class = &.{cls.mono} }, "{d}%", .{app.progress})))
            .child(ui.div(b, .{ .class = &.{cls.bar} }).child(ui.div(b, .{ .class = &.{cls.bar_fill}, .style = .{ .width = .pct(@floatFromInt(app.progress)) } }))))
        .child(ui.div(b, .{ .class = &.{cls.course_actions} })
        .child(ui.div(b, .{ .class = &.{cls.actions_group} })
            .child(button(b, &.{ cls.btn_primary, cls.sm }, "Continue", "continue", .of(app, App.clickContinue)))
            .child(button(b, &.{cls.sm}, "Overview", "overview", null)))
        .child(ui.div(b, .{ .class = &.{cls.actions_group} })
        .child(button(b, &.{ cls.btn_ghost, cls.xs }, "Update", "update", .of(app, App.clickReset)))));

    return ui.div(b, .{
        .class = &.{cls.app},
        .key_context = "Card",
        .actions = &.{ .of(Continue, app, App.advance), .of(Reset, app, App.reset) },
    })
        .child(ui.div(b, .{ .class = &.{cls.lib_list} })
        .child(ui.div(b, .{ .class = &.{ cls.panel, cls.course_card } }).child(cover).child(body)));
}

const App = struct {
    gpa: std.mem.Allocator,
    fonts: zui.text.Fonts,
    texts: zui.text.Cache = .{},
    frame: zui.element.Frame,
    arena: std.heap.ArenaAllocator,
    outfit: zui.text.Fonts.FamilyId,
    keymap: zui.Keymap,
    input: zui.Input,
    progress: u32 = 40,

    /// Initializes in place: the input points at the keymap.
    fn init(self: *App, gpa: std.mem.Allocator) !void {
        var fonts = try zui.text.Fonts.init(gpa);
        errdefer fonts.deinit();
        const outfit = try fonts.addFamily("Outfit", zui.bundled_fonts.outfit);
        _ = try fonts.addFamily("JetBrains Mono", zui.bundled_fonts.jetbrains_mono);
        self.* = .{ .gpa = gpa, .fonts = fonts, .frame = .init(gpa), .arena = .init(gpa), .outfit = outfit, .keymap = .init(gpa), .input = undefined };
        self.input = .init(gpa, &self.keymap);
        try self.keymap.bind("c", .of(Continue{}), "Card");
        try self.keymap.bind("u", .of(Reset{}), "Card");
    }

    fn advance(self: *App, _: *const Continue) void {
        self.progress = if (self.progress >= 100) 0 else self.progress + 10;
    }

    fn reset(self: *App, _: *const Reset) void {
        self.progress = 0;
    }

    fn clickContinue(self: *App, _: *zui.element.MouseEvent) void {
        self.advance(&.{});
    }

    fn clickReset(self: *App, _: *zui.element.MouseEvent) void {
        self.reset(&.{});
    }

    fn deinit(self: *App) void {
        self.input.deinit();
        self.keymap.deinit();
        self.frame.deinit();
        self.texts.deinit(self.gpa);
        self.fonts.deinit();
        self.arena.deinit();
    }

    fn build(self: *App, scene: *Scene, atlas: zui.scene.Atlas, scale: f32) !void {
        _ = self.arena.reset(.retain_capacity);
        scene.clear();
        scene.scale = scale;
        var b: ui.Build = .{ .arena = self.arena.allocator() };
        const root = card(&b, self);
        if (b.failed) return error.OutOfMemory;
        const env: zui.element.Frame.Env = .{
            .gpa = self.gpa,
            .arena = self.arena.allocator(),
            .theme = &dark,
            .fonts = &self.fonts,
            .texts = &self.texts,
            .default_family = self.outfit,
            .viewport = .{ @floatFromInt(size[0]), @floatFromInt(size[1]) },
            .scale = scale,
            .states = self.input.states(),
        };
        try self.frame.layoutTree(root, &env);
        try self.frame.paint(root, &env, scene, atlas);
        try scene.finish(self.gpa);
        self.texts.endFrame(self.gpa);
    }
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var out: ?[]const u8 = null;
    var scale: f32 = 1;
    var hover: ?[2]f32 = null;
    var tabs: u32 = 0;
    var i: usize = 1;
    while (i + 1 < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--out")) {
            i += 1;
            out = args[i];
        } else if (std.mem.eql(u8, args[i], "--scale")) {
            i += 1;
            scale = try std.fmt.parseFloat(f32, args[i]);
        } else if (std.mem.eql(u8, args[i], "--hover")) {
            i += 1;
            var it = std.mem.splitScalar(u8, args[i], ',');
            hover = .{ try std.fmt.parseFloat(f32, it.next() orelse ""), try std.fmt.parseFloat(f32, it.next() orelse "") };
        } else if (std.mem.eql(u8, args[i], "--tab")) {
            i += 1;
            tabs = try std.fmt.parseInt(u32, args[i], 10);
        }
    }

    var app: App = undefined;
    try app.init(gpa);
    defer app.deinit();
    var platform = try zui.platform.Platform.init();
    defer platform.deinit();
    var scene: Scene = .{};
    defer scene.deinit(gpa);
    const bg = dark.color(tok.bg);

    if (out) |path| {
        var renderer = try zui.render.Renderer.initHeadless(gpa);
        defer renderer.deinit();
        try app.build(&scene, renderer.atlas(), scale);
        if (hover) |p| _ = try app.input.handle(&app.frame, .{ .mouse_moved = .{ .window = 0, .x = p[0], .y = p[1], .mods = .{} } }, 0);
        for (0..tabs) |_| _ = try app.input.handle(&app.frame, .{ .key_down = .{ .window = 0, .code = .tab, .mods = .{}, .repeat = false } }, 0);
        if (hover != null or tabs > 0) try app.build(&scene, renderer.atlas(), scale);
        const px = [2]u32{ @intFromFloat(@as(f32, @floatFromInt(size[0])) * scale), @intFromFloat(@as(f32, @floatFromInt(size[1])) * scale) };
        const pixels = try renderer.snapshot(gpa, &scene, px, bg);
        defer gpa.free(pixels);
        const file = try std.Io.Dir.cwd().createFile(init.io, path, .{});
        defer file.close(init.io);
        var buf: [64 * 1024]u8 = undefined;
        var w = file.writer(init.io, &buf);
        try zui.core.png.writeRgba(&w.interface, px[0], px[1], pixels);
        try w.interface.flush();
        return;
    }

    const window = try zui.platform.Window.open(.{ .title = "zui card", .width = size[0], .height = size[1] });
    defer window.close();
    var renderer = try zui.render.Renderer.init(gpa, window);
    defer renderer.deinit();
    var dirty = true;
    while (true) {
        // Handle everything queued, then draw once; sleep only when there is nothing to draw.
        var next = if (dirty) platform.pollEvent() else if (app.input.deadline()) |d|
            platform.waitEventTimeout(@intCast(std.math.clamp(d - platform.now(), 0, 1000)))
        else
            platform.waitEvent();
        while (next) |e| : (next = platform.pollEvent()) {
            switch (e) {
                .quit, .close_requested => return,
                .resized, .scale_changed, .exposed => dirty = true,
                else => {},
            }
            const fx = try app.input.handle(&app.frame, e, platform.now());
            platform.setCursor(fx.cursor);
            dirty = dirty or fx.redraw;
        }
        dirty = app.input.tick(&app.frame, platform.now()).redraw or dirty;
        if (dirty) {
            try app.build(&scene, renderer.atlas(), window.scale());
            try renderer.draw(&scene, bg);
            const fx = try app.input.afterPaint(&app.frame);
            platform.setCursor(fx.cursor);
            dirty = fx.redraw;
        }
    }
}
