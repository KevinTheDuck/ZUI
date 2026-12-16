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
    const width: ?f32 = known[0] orelse switch (avail[0]) {
        .definite => |d| d,
        .min_content => 0,
        .max_content => null,
    };
    const lines = try linesOf(ctx, cx, width);
    return .{ known[0] orelse layoutUnit(lines.width), known[1] orelse lines.height };
}

fn baseline(ctx: *anyopaque, cx: ?*const anyopaque, width: f32) layout.Tree.Error!?f32 {
    const lines = try linesOf(ctx, cx, width);
    return if (lines.lines.items.len > 0) lines.lines.items[0].baseline else null;
}

fn linesOf(ctx: *anyopaque, cx: ?*const anyopaque, width: ?f32) layout.Tree.Error!*const text.Layout {
    const el: *Element = @ptrCast(@alignCast(ctx));
    const env: *const Env = @ptrCast(@alignCast(cx orelse return error.MeasureFailed));
    return textLayout(el, env, width) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => error.MeasureFailed,
    };
}

/// Blink sizes text in LayoutUnits of 1/64 px, rounding widths up.
pub fn layoutUnit(v: f32) f32 {
    return @ceil(v * 64) / 64;
}

pub fn applyTextTransform(arena: std.mem.Allocator, src: []const u8, tt: style.TextTransform) error{OutOfMemory}![]const u8 {
    if (tt == .none or src.len == 0) return src;
    const out = try arena.dupe(u8, src);
    switch (tt) {
        .none => unreachable,
        .uppercase => for (out) |*ch| {
            ch.* = std.ascii.toUpper(ch.*);
        },
        .lowercase => for (out) |*ch| {
            ch.* = std.ascii.toLower(ch.*);
        },
        .capitalize => {
            var word_start = true;
            for (out) |*ch| {
                const c = ch.*;
                if (std.ascii.isAlphanumeric(c)) {
                    if (word_start) {
                        ch.* = std.ascii.toUpper(c);
                        word_start = false;
                    }
                } else {
                    word_start = true;
                }
            }
        },
    }
    return out;
}

pub fn textLayout(el: *const Element, env: *const Env, width: ?f32) Error!*const text.Layout {
    const str = try applyTextTransform(env.arena, el.data.text, el.computed.text_transform);
    return layoutString(el, env, str, width, el.computed.white_space);
}

/// `s` laid out in the element's font at `width`, wrapping as `white_space` says.
pub fn layoutString(el: *const Element, env: *const Env, s: []const u8, width: ?f32, white_space: text.Layout.WhiteSpace) Error!*const text.Layout {
    const c = el.computed;
    const fam = try env.fonts.resolveFamily(c.font, c.weight, env.default_family);
    const st: text.Layout.Style = .{
        .font = try env.fonts.fontStyled(fam, c.weight, c.font_style),
        .size = c.font_size,
        .line_height = c.line_height,
        .letter_spacing = c.letter_spacing,
        .white_space = white_space,
    };
    return env.texts.get(env.gpa, env.fonts, s, st, .{
        .width = width,
        .max_lines = c.line_clamp,
        .ellipsis = c.text_overflow == .ellipsis,
        .scale = env.scale,
    });
}
