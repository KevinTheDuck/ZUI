//! The column beside a text area's lines, for their numbers: `ui.textArea(cx, .{ .gutter =
//! .{} }, &self.code)`. It stays put while the lines scroll sideways. With `draw`, the app draws
//! each line's part itself, as a breakpoint or a changed line. Mouse events on it have the line's
//! number as their `region`; a press on it selects the line, unless `on_mouse_down` stops the
//! event.

const std = @import("std");
const scene = @import("scene");
const style = @import("style");
const events = @import("events.zig");
const Canvas = @import("Canvas.zig");

const Gutter = @This();

/// As wide as the highest number needs, unless given.
width: ?f32 = null,
/// The numbers' color: the text's at half strength unless given.
color: ?style.ColorRef = null,
/// The number of the line the caret is on: the text's color unless given.
current_color: ?style.ColorRef = null,
/// Draws a line's part in place of its number: `.on0(cx, self, Editor.drawGutter)`, where `fn
/// drawGutter(self: *Editor, line: *zui.GutterLine) void`.
draw: ?events.Handler(Line) = null,

/// Room on either side of the numbers, in ems.
pub const pad = 0.75;

/// One line of the gutter, to draw in.
pub const Line = struct {
    /// Its part of the gutter, as tall as the line's first row.
    canvas: *Canvas,
    /// From 1.
    number: u32,
    /// The caret is on it.
    current: bool,
    gutter: *const Gutter,

    /// Draws its number, as a gutter without `draw` does.
    pub fn drawNumber(self: *const Line) void {
        const c = self.canvas;
        const g = self.gutter;
        const own = c.el.computed.color;
        const color: style.ColorRef = if (self.current) g.current_color orelse .current else g.color orelse .of(own.withAlpha(own.a / 2));
        c.text(c.fmt("{d}", .{self.number}), .{ c.width - pad * c.el.computed.font_size, 0 }, .{ .x = .end, .color = color });
    }
};
