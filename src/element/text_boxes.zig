//! Text boxes: measured for layout through the text cache, laid out at their width.

const std = @import("std");
const text = @import("text");
const style = @import("style");
const layout = @import("layout");
const Element = @import("Element.zig");
const Frame = @import("Frame.zig");

const Env = Frame.Env;
const Error = Frame.Error;

/// How a text box sizes in layout: its text laid out at the width offered, through the text
/// cache. The layout's `cx` is the pass's `Env`.
pub fn measureOf(el: *Element) layout.Measure {
    return .{ .ctx = el, .f = measure, .baseline = baseline };
}

fn measure(ctx: *anyopaque, cx: ?*const anyopaque, known: [2]?f32, avail: [2]layout.Avail) layout.Tree.Error![2]f32 {
    const el: *Element = @ptrCast(@alignCast(ctx));
    // Its lines run along the inline axis: down, when they are turned.
    const i: u1 = if (el.computed.writing_mode == .horizontal_tb) 0 else 1;
    const width: ?f32 = known[i] orelse switch (avail[i]) {
        .definite => |d| d,
        .min_content => 0,
        .max_content => null,
    };
    const lines = try linesOf(ctx, cx, width);
    const along_lines = layoutUnit(lines.width);
    const size: [2]f32 = if (i == 1) .{ lines.height, along_lines } else .{ along_lines, lines.height };
    return .{ known[0] orelse size[0], known[1] orelse size[1] };
}

fn baseline(ctx: *anyopaque, cx: ?*const anyopaque, width: f32) layout.Tree.Error!?[2]f32 {
    if (@as(*Element, @ptrCast(@alignCast(ctx))).computed.writing_mode != .horizontal_tb) return null;
    const lines = try linesOf(ctx, cx, width);
    const all = lines.lines.items;
    return if (all.len > 0) .{ all[0].baseline, all[all.len - 1].baseline } else null;
}

fn linesOf(ctx: *anyopaque, cx: ?*const anyopaque, width: ?f32) layout.Tree.Error!*const text.Layout {
    const el: *Element = @ptrCast(@alignCast(ctx));
    const env: *const Env = @ptrCast(@alignCast(cx orelse return error.MeasureFailed));
    return linesAt(el, env, width) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.MeasureFailed,
    };
}

/// The strut of a block's lines: its own font's ascent and descent at its line height, as a
/// line of its text would have them, for the inline-level boxes on it.
pub fn strut(cx: ?*const anyopaque, c: *const style.Computed) [2]f32 {
    const plain: [2]f32 = .{ c.font_size * 0.96, c.font_size * 0.24 };
    const env: *const Env = @ptrCast(@alignCast(cx orelse return plain));
    const fam = env.fonts.resolveFamily(c.font, c.font_weight, env.default_family) catch return plain;
    const id = env.fonts.fontStyled(fam, c.font_weight, c.font_style) catch return plain;
    // Rounded in CSS pixels, at any scale: Chromium's line boxes keep the same height at 2x.
    const lh: ?f32 = switch (c.line_height) {
        .normal => null,
        .px => |v| v,
        .factor => |k| k * c.font_size,
    };
    return text.Layout.lineMetrics(env.fonts.get(id), c.font_size, lh);
}

/// Blink sizes text in LayoutUnits of 1/64 px, rounding widths up.
pub fn layoutUnit(v: f32) f32 {
    return @ceil(v * 64) / 64;
}

/// What `text-transform` does to a box's text, one piece after another; null when nothing.
pub fn caserOf(tt: style.TextTransform) ?text.casing.Caser {
    return switch (tt) {
        .none => null,
        .uppercase => .{ .case = .upper },
        .lowercase => .{ .case = .lower },
        .capitalize => .{ .case = .capitalize },
    };
}

/// The quarter turn a text box's lines take from its content box at `x`, `y`, `w` wide and
/// `h` high; null when they run across.
pub fn turn(mode: style.WritingMode, x: f32, y: f32, w: f32, h: f32) ?@import("scene").Transform {
    return switch (mode) {
        .horizontal_tb => null,
        .vertical_rl => .{ .a = 0, .b = 1, .c = -1, .d = 0, .tx = x + w, .ty = y },
        .sideways_lr => .{ .a = 0, .b = -1, .c = 1, .d = 0, .tx = x, .ty = y + h },
    };
}

/// The element's text laid out at `width`, asked for several times a frame: once laid out this
/// frame it is not looked up again, nor is one line at a width that holds it.
pub fn linesAt(el: *Element, env: *const Env, width: ?f32) Error!*const text.Layout {
    const frame: u32 = @truncate(env.texts.frame);
    if (el.laid_in != frame) {
        el.laid_whole = null;
        el.laid_wrapped = null;
        el.laid_in = frame;
    }
    if (el.laid_whole) |lines| if (lines.scale == env.scale) {
        const w = width orelse return lines;
        if (lines.lines.items.len == 1 and lines.width <= w) return lines;
    };
    if (el.laid_wrapped) |lines| if (lines.scale == env.scale and width == el.laid_width) return lines;
    const lines = try textLayout(el, env, width);
    if (width) |w| {
        el.laid_wrapped = lines;
        el.laid_width = w;
    } else el.laid_whole = lines;
    return lines;
}

pub fn textLayout(el: *const Element, env: *const Env, width: ?f32) Error!*const text.Layout {
    if (el.kind == .rich) return @import("rich_text.zig").layout(el, env, width);
    var caser = caserOf(el.computed.text_transform);
    const str = if (caser) |*c| try c.apply(env.arena, el.data.text) else el.data.text;
    return layoutString(el, env, str, width, el.computed.white_space);
}

/// `s` laid out in the element's font at `width`, wrapping as `white_space` says.
pub fn layoutString(el: *const Element, env: *const Env, s: []const u8, width: ?f32, white_space: text.Layout.WhiteSpace) Error!*const text.Layout {
    const c = el.computed;
    return env.texts.get(env.gpa, env.fonts, s, try styleOf(el, env, white_space), .{
        .width = width,
        .max_lines = c.line_clamp,
        .ellipsis = c.text_overflow == .ellipsis,
        .scale = env.scale,
    });
}

/// The element's own text style.
pub fn styleOf(el: *const Element, env: *const Env, white_space: text.Layout.WhiteSpace) Error!text.Layout.Style {
    const c = el.computed;
    const fam = try env.fonts.resolveFamily(c.font, c.font_weight, env.default_family);
    return .{
        .font = try env.fonts.fontStyled(fam, c.font_weight, c.font_style),
        .size = c.font_size,
        .line_height = c.line_height,
        .letter_spacing = c.letter_spacing,
        .tab_size = c.tab_size,
        .features = .of(c.font_features),
        .white_space = white_space,
        .direction = c.direction,
    };
}
