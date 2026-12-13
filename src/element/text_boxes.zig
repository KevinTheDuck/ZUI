//! Text boxes: measured for layout through the text cache, laid out at their width.

const std = @import("std");
const text = @import("text");
const style = @import("style");
const layout = @import("layout");
const Element = @import("Element.zig");
const Frame = @import("Frame.zig");

const Env = Frame.Env;
const Error = Frame.Error;

pub const TextMeasure = struct {
    el: *Element,
    env_box: *const ?*const Env,

    pub fn of(m: *TextMeasure) layout.Measure {
        return .{ .ctx = m, .f = measure, .baseline = baseline };
    }

    fn measure(ctx: *anyopaque, known: [2]?f32, avail: [2]layout.Avail) layout.Tree.Error![2]f32 {
        const m: *TextMeasure = @ptrCast(@alignCast(ctx));
        const env = m.env_box.* orelse return error.MeasureFailed;
        const width: ?f32 = known[0] orelse switch (avail[0]) {
            .definite => |d| d,
            .min_content => 0,
            .max_content => null,
        };
        const lines = textLayout(m.el, env, width) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.MeasureFailed,
        };
        return .{ known[0] orelse layoutUnit(lines.width), known[1] orelse lines.height };
    }

    fn baseline(ctx: *anyopaque, width: f32) layout.Tree.Error!?f32 {
        const m: *TextMeasure = @ptrCast(@alignCast(ctx));
        const env = m.env_box.* orelse return error.MeasureFailed;
        const lines = textLayout(m.el, env, width) catch |err| return switch (err) {
            error.OutOfMemory => error.OutOfMemory,
            else => error.MeasureFailed,
        };
        return if (lines.lines.items.len > 0) lines.lines.items[0].baseline else null;
    }
};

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
    const c = el.computed;
    const fam = try env.fonts.resolveFamily(c.font, c.weight, env.default_family);
    const s: text.Layout.Style = .{
        .font = try env.fonts.fontStyled(fam, c.weight, c.font_style),
        .size = c.font_size,
        .line_height = c.line_height,
        .letter_spacing = c.letter_spacing,
        .white_space = c.white_space,
    };
    const str = try applyTextTransform(env.arena, el.text, c.text_transform);
    return env.texts.get(env.gpa, env.fonts, str, s, .{
        .width = width,
        .max_lines = c.line_clamp,
        .ellipsis = c.text_overflow == .ellipsis,
        .scale = env.scale,
    });
}
