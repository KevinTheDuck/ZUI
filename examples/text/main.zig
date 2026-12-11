//! B2Course lesson typography: a heading, a paragraph, a code block, rich text spans, lines of
//! characters Outfit lacks, of synthetic bold, of COLRv1 paints and of color emoji, and a light
//! panel with clamped and truncated text, with a selection from the paragraph into the code
//! block, matching `reference.html` for `parity.sh`. Without arguments it opens a window where text can be
//! selected by dragging, double and triple clicks, shift-click, Ctrl+A, and copied with Ctrl+C;
//! `--out text.png --scale 2` renders headless, `--bench` times the line cache.

const std = @import("std");
const zui = @import("zui");

const Color = zui.Color;
const Scene = zui.scene.Scene;
const Atlas = zui.scene.Atlas;
const text = zui.text;

const size = [2]u32{ 760, 480 };
const bg = Color.hex("#0d0d0d");
const selection_color = Color.hex("#7aa2f7").withAlpha(0.3);

const colr_gradients = "\u{F0500}\u{F0501}\u{F0502}\u{F0503}\u{F0505}\u{F0507}\u{F0218}";
const colr_paints = "\u{F0300}\u{F0A0E}\u{F0A0D}\u{F0A0B}\u{F0A13}\u{F0A05}\u{F0230}";
const paragraph = "Every allocation in Zig goes through an allocator you pass in, so a function's signature tells you whether it may allocate. This lesson builds a small arena, then a general-purpose allocator with leak checks, and wires both into the build system so tests catch mistakes early.";
const code =
    \\const std = @import("std");
    \\
    \\pub fn main() !void {
    \\    var arena = std.heap.ArenaAllocator.init(gpa);
    \\    defer arena.deinit();
    \\}
;

const Faces = struct {
    ui: text.Fonts.FontId,
    ui_medium: text.Fonts.FontId,
    ui_semibold: text.Fonts.FontId,
    ui_bold: text.Fonts.FontId,
    mono: text.Fonts.FontId,
    symbols_bold: text.Fonts.FontId,
    colr: text.Fonts.FontId,
};

pub fn main(init: std.process.Init) !void {
    const gpa = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    var out: ?[]const u8 = null;
    var scale: f32 = 1;
    var bench = false;
    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        if (std.mem.eql(u8, args[i], "--out") and i + 1 < args.len) {
            i += 1;
            out = args[i];
        } else if (std.mem.eql(u8, args[i], "--scale") and i + 1 < args.len) {
            i += 1;
            scale = try std.fmt.parseFloat(f32, args[i]);
        } else if (std.mem.eql(u8, args[i], "--bench")) {
            bench = true;
        }
    }

    var fonts = try text.Fonts.init(gpa);
    defer fonts.deinit();
    const outfit = try fonts.addFamily("Outfit", zui.bundled_fonts.outfit);
    const jetbrains = try fonts.addFamily("JetBrains Mono", zui.bundled_fonts.jetbrains_mono);
    // B2Course's stacks; -apple-system and ui-monospace mean nothing on Linux, and Segoe UI is skipped when not installed.
    try fonts.setFallbacks(outfit, &.{ .{ .system = "system-ui" }, .{ .system = "Segoe UI" }, .{ .system = "sans-serif" } });
    try fonts.setFallbacks(jetbrains, &.{.{ .system = "monospace" }});
    // For systems without a font lookup or without a font for a character.
    try fonts.addLastResort(try fonts.addFamily("Noto Sans", zui.bundled_fonts.noto_sans));
    const symbols = try fonts.addFamily("Noto Sans Symbols 2", zui.bundled_fonts.noto_sans_symbols2);
    try fonts.addLastResort(symbols);
    const colr = try fonts.addFamily("COLRv1 Test", zui.bundled_fonts.colrv1_test);
    const faces: Faces = .{
        .ui = try fonts.font(outfit, 400),
        .ui_medium = try fonts.font(outfit, 500),
        .ui_semibold = try fonts.font(outfit, 600),
        .ui_bold = try fonts.font(outfit, 700),
        .mono = try fonts.font(jetbrains, 400),
        // Only a regular face: bold is synthesized.
        .symbols_bold = try fonts.font(symbols, 700),
        .colr = try fonts.font(colr, 400),
    };
    var cache: text.Cache = .{};
    defer cache.deinit(gpa);
    var selection: text.Selection = .{};
    defer selection.deinit(gpa);
    selection.anchor = .{ .item = 1, .index = 100 };
    selection.focus = .{ .item = 2, .index = 70 };

    if (bench) return runBench(gpa, init.io, &fonts, &cache, faces);

    var platform = try zui.platform.Platform.init();
    defer platform.deinit();
    var scene: Scene = .{};
    defer scene.deinit(gpa);

    if (out) |path| {
        var renderer = try zui.render.Renderer.initHeadless(gpa);
        defer renderer.deinit();
        scene.scale = scale;
        try build(&scene, gpa, renderer.atlas(), &fonts, &cache, faces, &selection);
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

    const window = try zui.platform.Window.open(.{ .title = "zui text", .width = size[0], .height = size[1] });
    defer window.close();
    var renderer = try zui.render.Renderer.init(gpa, window);
    defer renderer.deinit();
    var dirty = true;
    while (true) {
        const event = if (dirty) platform.pollEvent() else platform.waitEvent();
        if (event) |e| switch (e) {
            .quit, .close_requested => return,
            .resized, .scale_changed, .exposed, .restored => dirty = true,
            .mouse_down => |b| if (b.button == .left) {
                selection.press(.{ b.x, b.y }, b.clicks, b.mods.shift);
                dirty = true;
            },
            .mouse_moved => |m| {
                platform.setCursor(if (selection.over(.{ m.x, m.y })) .text else .default);
                if (selection.dragging) {
                    selection.drag(.{ m.x, m.y });
                    dirty = true;
                }
            },
            .mouse_up => |b| if (b.button == .left and selection.dragging) {
                selection.release();
                const copied = try selection.text(gpa);
                defer gpa.free(copied);
                if (copied.len > 0) try platform.setPrimarySelection(gpa, copied);
            },
            .key_down => |k| {
                if (k.mods.primary() and k.code == zui.platform.KeyCode.char('c')) {
                    const copied = try selection.text(gpa);
                    defer gpa.free(copied);
                    if (copied.len > 0) try platform.setClipboardText(gpa, copied);
                } else if (k.mods.primary() and k.code == zui.platform.KeyCode.char('a')) {
                    selection.selectAll();
                    dirty = true;
                } else if (k.code == .escape) {
                    selection.clear();
                    dirty = true;
                }
            },
            .mouse_left, .mouse_wheel, .focus_lost, .minimized, .occluded, .key_up, .text_input, .text_editing, .drop_file, .wake => {},
        };
        if (dirty and event == null) {
            scene.scale = window.scale();
            try build(&scene, gpa, renderer.atlas(), &fonts, &cache, faces, &selection);
            try renderer.draw(&scene, bg);
            cache.endFrame(gpa);
            dirty = false;
        }
    }
}

fn build(scene: *Scene, gpa: std.mem.Allocator, atlas: Atlas, fonts: *text.Fonts, cache: *text.Cache, f: Faces, selection: *text.Selection) !void {
    scene.clear();
    selection.begin();
    const s = scene.scale;
    const Block = struct { x: f32, y: f32, str: []const u8, style: text.Layout.Style, opts: text.Layout.Options = .{}, color: Color };
    const blocks = [_]Block{
        .{ .x = 24, .y = 20, .str = "Allocators and the build system", .style = .{ .font = f.ui_medium, .size = 18.2, .line_height = .{ .factor = 1.3 } }, .opts = .{ .width = 440 }, .color = .hex("#f2f2f2") },
        .{ .x = 24, .y = 56, .str = paragraph, .style = .{ .font = f.ui, .size = 14, .line_height = .{ .factor = 1.72 }, .letter_spacing = 14 * 0.004 }, .opts = .{ .width = 440 }, .color = .hex("#eaeaea") },
        .{ .x = 24, .y = 210, .str = code, .style = .{ .font = f.mono, .size = 13, .line_height = .{ .factor = 1.7 }, .white_space = .pre }, .color = .hex("#f2f2f2") },
        .{ .x = 506, .y = 36, .str = "Light theme text is dark on a pale panel, which Chromium renders with another contrast curve.", .style = .{ .font = f.ui, .line_height = .{ .factor = 1.72 } }, .opts = .{ .width = 214 }, .color = .hex("#0d0d0d") },
        .{ .x = 506, .y = 196, .str = "This sentence is long enough that it has to be clamped to two lines and end with an ellipsis where it stops.", .style = .{ .font = f.ui, .line_height = .{ .factor = 1.72 } }, .opts = .{ .width = 214, .max_lines = 2, .ellipsis = true }, .color = .hex("#474747") },
        .{ .x = 506, .y = 262, .str = "A single line that is too long for its box", .style = .{ .font = f.ui_semibold, .line_height = .{ .factor = 1.72 }, .white_space = .nowrap }, .opts = .{ .width = 214, .ellipsis = true }, .color = .hex("#0d0d0d") },
        .{ .x = 24, .y = 424, .str = "Fallback: 中文字幕, Ελληνικά, кириллица, ✓ and → arrows", .style = .{ .font = f.ui }, .opts = .{ .width = 440 }, .color = .hex("#eaeaea") },
        .{ .x = 506, .y = 404, .str = "Bold: \u{1D11E} \u{2C80} \u{2A01} \u{2654} \u{222E} \u{1F650}", .style = .{ .font = f.ui_bold }, .opts = .{ .width = 214 }, .color = .hex("#0d0d0d") },
        .{ .x = 506, .y = 428, .str = "\u{2654}\u{2655}\u{2656}\u{2657} \u{26C0}\u{26C1} \u{1F650}\u{1F651}", .style = .{ .font = f.symbols_bold }, .opts = .{ .width = 214 }, .color = .hex("#0d0d0d") },
        // COLRv1: linear, radial and sweep gradients in each extend mode, then transforms and blend modes.
        .{ .x = 506, .y = 112, .str = colr_gradients, .style = .{ .font = f.colr, .size = 26 }, .opts = .{ .width = 214 }, .color = .hex("#0d0d0d") },
        .{ .x = 506, .y = 148, .str = colr_paints, .style = .{ .font = f.colr, .size = 26 }, .opts = .{ .width = 214 }, .color = .hex("#0d0d0d") },
        .{ .x = 24, .y = 448, .str = "Emoji: \u{1F44D}\u{1F3FD} \u{1F389} \u{2764}\u{FE0F} \u{1F1EF}\u{1F1F5} 1\u{FE0F}\u{20E3} \u{1F468}\u{200D}\u{1F469}\u{200D}\u{1F467} \u{2705} and text \u{2764}", .style = .{ .font = f.ui, .size = 16 }, .opts = .{ .width = 440 }, .color = .hex("#eaeaea") },
    };
    const Rich = struct { x: f32, y: f32, spans: []const text.Layout.Span, style: text.Layout.Style, width: f32, color: Color };
    const rich = [_]Rich{
        .{ .x = 24, .y = 362, .width = 440, .color = .hex("#eaeaea"), .style = .{ .font = f.ui, .line_height = .{ .factor = 1.72 } }, .spans = &.{
            .{ .text = "Call " },
            .{ .text = "defer arena.deinit()", .font = f.mono, .size = 12.5, .color = .hex("#e5c07b") },
            .{ .text = " right after " },
            .{ .text = "init", .font = f.ui_semibold, .color = .hex("#ffffff") },
            .{ .text = " so the memory is freed on every path, even when a later step returns an " },
            .{ .text = "error", .color = .hex("#7aa2f7") },
            .{ .text = "." },
        } },
        .{ .x = 506, .y = 312, .width = 214, .color = .hex("#0d0d0d"), .style = .{ .font = f.ui, .line_height = .{ .factor = 1.72 } }, .spans = &.{
            .{ .text = "Mixed sizes: a " },
            .{ .text = "larger phrase", .size = 20, .font = f.ui_medium },
            .{ .text = " lifts only its own line while the rest keep their height." },
        } },
    };
    try scene.addQuad(gpa, .{ .x = 490, .y = 20, .w = 246, .h = 440 }, .{ .background = .hex("#f2f2f0") });
    // Laid out first so the selection, drawn under the text, can span every paragraph.
    var colors: [blocks.len + rich.len]Color = undefined;
    for (blocks, 0..) |b, i| {
        var opts = b.opts;
        opts.scale = s;
        try selection.add(gpa, try cache.get(gpa, fonts, b.str, b.style, opts), .{ b.x, b.y });
        colors[i] = b.color;
    }
    for (rich, blocks.len..) |r, i| {
        try selection.add(gpa, try cache.getSpans(gpa, fonts, r.spans, r.style, .{ .width = r.width, .scale = s }), .{ r.x, r.y });
        colors[i] = r.color;
    }
    try selection.draw(scene, gpa, selection_color);
    for (selection.items.items, colors) |it, color| try it.layout.draw(fonts, scene, gpa, atlas, it.origin, color);
    try scene.finish(gpa);
}

/// Lays out 10,000 distinct lines once, then times laying them out again from the cache.
fn runBench(gpa: std.mem.Allocator, io: std.Io, fonts: *text.Fonts, cache: *text.Cache, f: Faces) !void {
    const n = 10_000;
    var lines: [n][32]u8 = undefined;
    var lens: [n]usize = undefined;
    for (0..n) |i| lens[i] = (try std.fmt.bufPrint(&lines[i], "Cached line number {d} here", .{i})).len;
    const style: text.Layout.Style = .{ .font = f.ui, .line_height = .{ .px = 24 } };
    for (0..n) |i| _ = try cache.get(gpa, fonts, lines[i][0..lens[i]], style, .{ .width = 400 });
    var best: u64 = std.math.maxInt(u64);
    for (0..5) |_| {
        const start = std.Io.Clock.awake.now(io);
        for (0..n) |i| _ = try cache.get(gpa, fonts, lines[i][0..lens[i]], style, .{ .width = 400 });
        best = @min(best, @as(u64, @intCast(start.durationTo(std.Io.Clock.awake.now(io)).toNanoseconds())));
    }
    std.debug.print("{d} cached lines: {d:.3} ms\n", .{ n, @as(f64, @floatFromInt(best)) / 1e6 });
}
