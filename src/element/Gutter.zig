//! A column beside the lines of a text area that displays line numbers: `ui.textArea(cx, .{ .gutter
//! = .{} }, &self.code)`. It does not scroll horizontally. Set `draw` to draw custom content, such
//! as breakpoints. Mouse events in the gutter report the line number as `region`. A press selects
//! the line unless `on_mouse_down` stops the event.

const std = @import("std");
const scene = @import("scene");
const style = @import("style");
const events = @import("events.zig");
const Canvas = @import("Canvas.zig");

const Gutter = @This();

/// The width. Determined by the number of lines when null.
width: ?style.Len = null,
/// The color of the line numbers. The text color at half opacity when null.
color: ?style.ColorRef = null,
/// The color of the current line number. The text color when null.
current_color: ?style.ColorRef = null,
/// Draws a line of the gutter instead of its number: `.on0(cx, self, Editor.drawGutter)`, where `fn
/// drawGutter(self: *Editor, line: *zui.GutterLine) void`.
draw: ?events.Handler(Line) = null,

/// Room on either side of the numbers, in ems.
pub const pad = 0.75;

/// The line passed to the `draw` handler.
pub const Line = struct {
    /// A canvas that covers the first row of the line.
    canvas: *Canvas,
    /// From 1.
    number: u32,
    /// Whether the line contains the caret.
    current: bool,
    gutter: *const Gutter,

    /// Draws the line number in the default style.
    pub fn drawNumber(self: *const Line) void {
        const c = self.canvas;
        const g = self.gutter;
        const own = c.el.computed.color;
        const color: style.ColorRef = if (self.current) g.current_color orelse .current else g.color orelse .of(own.withAlpha(own.a / 2));
        c.text(c.fmt("{d}", .{self.number}), .{ c.width - pad * c.el.computed.font_size, 0 }, .{ .x = .end, .color = color });
    }
};
