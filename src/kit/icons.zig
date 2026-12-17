//! A set of 24-unit line icons, stroked in the text color with round ends, as B2Course draws
//! them (its `AppIcon` names, where they differ, follow each). Use one directly, or by name
//! when icons come from data:
//!
//!   ui.icon(cx, .{}, &kit.icons.search, 16)
//!   kit.button(cx, .{ .icon = &kit.icons.trash, .label = "Delete", .variant = .ghost })
//!   const i = kit.icons.byName(entry.icon) orelse &kit.icons.file;

const std = @import("std");
const Icon = @import("scene").Icon;

/// The stroke width of every line icon, in its 24 units.
pub const stroke_width = 1.7;
const w = stroke_width;

/// A magnifier.
pub const search: Icon = .{ .parts = &.{ .{ .d = "M4 11a7 7 0 1 0 14 0a7 7 0 1 0 -14 0z", .stroke = w }, .{ .d = "M20 20l-3.5-3.5", .stroke = w } } };
/// A filled triangle.
pub const play: Icon = .{ .parts = &.{.{ .d = "M7 5l12 7-12 7z", .fill = true }} };
/// A lab flask: tests.
pub const flask: Icon = .{ .parts = &.{.{ .d = "M9 3h6M10 3v5l-5 9a2 2 0 0 0 1.7 3h10.6A2 2 0 0 0 19 17l-5-9V3", .stroke = w }} };
pub const sun: Icon = .{ .parts = &.{ .{ .d = "M8 12a4 4 0 1 0 8 0a4 4 0 1 0 -8 0z", .stroke = w }, .{ .d = "M12 2v2M12 20v2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M2 12h2M20 12h2M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4", .stroke = w } } };
pub const moon: Icon = .{ .parts = &.{.{ .d = "M20 14.5A8 8 0 0 1 9.5 4a8 8 0 1 0 10.5 10.5z", .stroke = w }} };
/// Settings.
pub const gear: Icon = .{ .parts = &.{ .{ .d = "M9 12a3 3 0 1 0 6 0a3 3 0 1 0 -6 0z", .stroke = w }, .{ .d = "M19.4 15a1.7 1.7 0 0 0 .3 1.8l.1.1a2 2 0 1 1-2.8 2.8l-.1-.1a1.7 1.7 0 0 0-1.8-.3 1.7 1.7 0 0 0-1 1.5V21a2 2 0 1 1-4 0v-.1a1.7 1.7 0 0 0-1.1-1.5 1.7 1.7 0 0 0-1.8.3l-.1.1a2 2 0 1 1-2.8-2.8l.1-.1a1.7 1.7 0 0 0 .3-1.8 1.7 1.7 0 0 0-1.5-1H3a2 2 0 1 1 0-4h.1a1.7 1.7 0 0 0 1.5-1.1 1.7 1.7 0 0 0-.3-1.8l-.1-.1a2 2 0 1 1 2.8-2.8l.1.1a1.7 1.7 0 0 0 1.8.3H9a1.7 1.7 0 0 0 1-1.5V3a2 2 0 1 1 4 0v.1a1.7 1.7 0 0 0 1 1.5 1.7 1.7 0 0 0 1.8-.3l.1-.1a2 2 0 1 1 2.8 2.8l-.1.1a1.7 1.7 0 0 0-.3 1.8V9a1.7 1.7 0 0 0 1.5 1H21a2 2 0 1 1 0 4h-.1a1.7 1.7 0 0 0-1.5 1z", .stroke = w } } };
pub const chevron_left: Icon = .{ .parts = &.{.{ .d = "M15 6l-6 6 6 6", .stroke = w }} };
pub const chevron_right: Icon = .{ .parts = &.{.{ .d = "M9 6l6 6-6 6", .stroke = w }} };
pub const arrow_right: Icon = .{ .parts = &.{.{ .d = "M5 12h14M13 6l6 6-6 6", .stroke = w }} };
pub const download: Icon = .{ .parts = &.{.{ .d = "M12 4v11M7 10l5 5 5-5M5 20h14", .stroke = w }} };
pub const upload: Icon = .{ .parts = &.{.{ .d = "M12 20V9M7 14l5-5 5 5M5 4h14", .stroke = w }} };
pub const check: Icon = .{ .parts = &.{.{ .d = "M5 12.5l4.5 4.5L19 7.5", .stroke = w }} };
/// An X.
pub const close: Icon = .{ .parts = &.{.{ .d = "M6 6l12 12M18 6L6 18", .stroke = w }} };
pub const sidebar: Icon = .{ .parts = &.{ .{ .d = "M5 4h14a2 2 0 0 1 2 2v12a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2v-12a2 2 0 0 1 2 -2z", .stroke = w }, .{ .d = "M9 4v16", .stroke = w } } };
/// A pencil over a line.
pub const notes: Icon = .{ .parts = &.{ .{ .d = "M4 20h4L19 9l-4-4L4 16v4z", .stroke = w }, .{ .d = "M13.5 6.5l4 4", .stroke = w } } };
pub const code: Icon = .{ .parts = &.{.{ .d = "M8 8l-4 4 4 4M16 8l4 4-4 4M14 5l-4 14", .stroke = w }} };
pub const folder: Icon = .{ .parts = &.{.{ .d = "M3 6a2 2 0 0 1 2-2h4l2 2h8a2 2 0 0 1 2 2v10a2 2 0 0 1-2 2H5a2 2 0 0 1-2-2V6z", .stroke = w }} };
pub const file: Icon = .{ .parts = &.{ .{ .d = "M14 3H7a2 2 0 0 0-2 2v14a2 2 0 0 0 2 2h10a2 2 0 0 0 2-2V8l-5-5z", .stroke = w }, .{ .d = "M14 3v5h5", .stroke = w } } };
/// A window with a bottom panel: output.
pub const panel_bottom: Icon = .{ .parts = &.{ .{ .d = "M5 4h14a2 2 0 0 1 2 2v12a2 2 0 0 1 -2 2h-14a2 2 0 0 1 -2 -2v-12a2 2 0 0 1 2 -2z", .stroke = w }, .{ .d = "M3 14h18", .stroke = w } } };
/// Corners outward.
pub const expand: Icon = .{ .parts = &.{.{ .d = "M4 9V4h5M20 9V4h-5M4 15v5h5M20 15v5h-5", .stroke = w }} };
/// Corners inward.
pub const shrink: Icon = .{ .parts = &.{.{ .d = "M9 4v5H4M15 4v5h5M9 20v-5H4M15 20v-5h5", .stroke = w }} };
pub const refresh: Icon = .{ .parts = &.{.{ .d = "M20 11a8 8 0 0 0-14.5-4.5M4 4v4h4M4 13a8 8 0 0 0 14.5 4.5M20 20v-4h-4", .stroke = w }} };
/// A hint.
pub const lightbulb: Icon = .{ .parts = &.{.{ .d = "M9 18h6M10 21h4M12 3a6 6 0 0 0-3 11.2c.6.4 1 1.1 1 1.8h4c0-.7.4-1.4 1-1.8A6 6 0 0 0 12 3z", .stroke = w }} };
pub const palette: Icon = .{ .parts = &.{ .{ .d = "M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0z", .stroke = w }, .{ .d = "M7.8 10a1.2 1.2 0 1 0 2.4 0a1.2 1.2 0 1 0 -2.4 0z", .stroke = w }, .{ .d = "M12.8 9a1.2 1.2 0 1 0 2.4 0a1.2 1.2 0 1 0 -2.4 0z", .stroke = w }, .{ .d = "M13.8 14a1.2 1.2 0 1 0 2.4 0a1.2 1.2 0 1 0 -2.4 0z", .stroke = w } } };
/// A V and two strokes.
pub const vim: Icon = .{ .parts = &.{.{ .d = "M4 7l5 10L14 7M16 7h4M17 17h3", .stroke = w }} };
pub const book_open: Icon = .{ .parts = &.{.{ .d = "M4 5h6a2 2 0 0 1 2 2v12a2 2 0 0 0-2-2H4V5zM20 5h-6a2 2 0 0 0-2 2v12a2 2 0 0 1 2-2h6V5z", .stroke = w }} };
/// A lightning bolt: run.
pub const bolt: Icon = .{ .parts = &.{.{ .d = "M13 3L5 14h6l-1 7 8-11h-6l1-7z", .stroke = w }} };
pub const plus: Icon = .{ .parts = &.{.{ .d = "M12 5v14M5 12h14", .stroke = w }} };
pub const trash: Icon = .{ .parts = &.{.{ .d = "M4 7h16M10 11v6M14 11v6M6 7l1 13a2 2 0 0 0 2 2h6a2 2 0 0 0 2-2l1-13M9 7V4h6v3", .stroke = w }} };
pub const pencil: Icon = .{ .parts = &.{.{ .d = "M4 20h4L19 9l-4-4L4 16v4z", .stroke = w }} };
pub const copy: Icon = .{ .parts = &.{ .{ .d = "M11 9h7a2 2 0 0 1 2 2v7a2 2 0 0 1 -2 2h-7a2 2 0 0 1 -2 -2v-7a2 2 0 0 1 2 -2z", .stroke = w }, .{ .d = "M5 15V6a2 2 0 0 1 2-2h8", .stroke = w } } };
/// An exclamation in a circle.
pub const alert: Icon = .{ .parts = &.{ .{ .d = "M3 12a9 9 0 1 0 18 0a9 9 0 1 0 -18 0z", .stroke = w }, .{ .d = "M12 8v5M12 16h.01", .stroke = w } } };
pub const eye_off: Icon = .{ .parts = &.{.{ .d = "M3 3l18 18M10.6 10.6a2 2 0 0 0 2.8 2.8M9.9 5.1A10.4 10.4 0 0 1 12 5c6 0 9.5 7 9.5 7a16.8 16.8 0 0 1-3.1 4.3M6.6 6.6C4.2 8.3 2.5 12 2.5 12s3.5 7 9.5 7c1.4 0 2.7-.3 3.9-.8", .stroke = w }} };
pub const send: Icon = .{ .parts = &.{.{ .d = "M21 3L10 14M21 3l-6 18-4-7-7-4 17-7z", .stroke = w }} };
pub const sparkles: Icon = .{ .parts = &.{ .{ .d = "M12 3l1.8 5.2L19 10l-5.2 1.8L12 17l-1.8-5.2L5 10l5.2-1.8L12 3z", .stroke = w }, .{ .d = "M19 16l.7 2.3L22 19l-2.3.7L19 22l-.7-2.3L16 19l2.3-.7L19 16z", .stroke = w } } };
/// Four tiles, the last rounder: a library.
pub const grid: Icon = .{ .parts = &.{ .{ .d = "M5.6 4h3.3a1.6 1.6 0 0 1 1.6 1.6v3.3a1.6 1.6 0 0 1 -1.6 1.6h-3.3a1.6 1.6 0 0 1 -1.6 -1.6v-3.3a1.6 1.6 0 0 1 1.6 -1.6z", .stroke = w }, .{ .d = "M15.1 4h3.3a1.6 1.6 0 0 1 1.6 1.6v3.3a1.6 1.6 0 0 1 -1.6 1.6h-3.3a1.6 1.6 0 0 1 -1.6 -1.6v-3.3a1.6 1.6 0 0 1 1.6 -1.6z", .stroke = w }, .{ .d = "M5.6 13.5h3.3a1.6 1.6 0 0 1 1.6 1.6v3.3a1.6 1.6 0 0 1 -1.6 1.6h-3.3a1.6 1.6 0 0 1 -1.6 -1.6v-3.3a1.6 1.6 0 0 1 1.6 -1.6z", .stroke = w }, .{ .d = "M16.75 13.5h0a3.25 3.25 0 0 1 3.25 3.25v0a3.25 3.25 0 0 1 -3.25 3.25h0a3.25 3.25 0 0 1 -3.25 -3.25v0a3.25 3.25 0 0 1 3.25 -3.25z", .stroke = w } } };
pub const layers: Icon = .{ .parts = &.{ .{ .d = "M12 3.5l8.5 4.5-8.5 4.5L3.5 8 12 3.5z", .stroke = w }, .{ .d = "M3.5 12.2l8.5 4.5 8.5-4.5M3.5 16.2l8.5 4.5 8.5-4.5", .stroke = w } } };
pub const plug: Icon = .{ .parts = &.{.{ .d = "M9 3v4.5M15 3v4.5M6.5 7.5h11V11a5.5 5.5 0 0 1-11 0V7.5zM12 16.5V21", .stroke = w }} };
/// A quill.
pub const feather: Icon = .{ .parts = &.{ .{ .d = "M20 4C13 4 7.5 8.5 6 15.5L4.5 20", .stroke = w }, .{ .d = "M6.6 13.5H12c4.2-1.6 6.8-5 8-9.5", .stroke = w }, .{ .d = "M8.5 10h6", .stroke = w } } };
pub const panel_left_close: Icon = .{ .parts = &.{ .{ .d = "M5.5 4h13a2.5 2.5 0 0 1 2.5 2.5v11a2.5 2.5 0 0 1 -2.5 2.5h-13a2.5 2.5 0 0 1 -2.5 -2.5v-11a2.5 2.5 0 0 1 2.5 -2.5z", .stroke = w }, .{ .d = "M9 4v16M16 9.5 13.5 12l2.5 2.5", .stroke = w } } };
pub const panel_left_open: Icon = .{ .parts = &.{ .{ .d = "M5.5 4h13a2.5 2.5 0 0 1 2.5 2.5v11a2.5 2.5 0 0 1 -2.5 2.5h-13a2.5 2.5 0 0 1 -2.5 -2.5v-11a2.5 2.5 0 0 1 2.5 -2.5z", .stroke = w }, .{ .d = "M9 4v16M13.5 9.5 16 12l-2.5 2.5", .stroke = w } } };
pub const window_minimize: Icon = .{ .parts = &.{.{ .d = "M6 12h12", .stroke = w }} };
pub const window_maximize: Icon = .{ .parts = &.{.{ .d = "M8 6h8a2 2 0 0 1 2 2v8a2 2 0 0 1 -2 2h-8a2 2 0 0 1 -2 -2v-8a2 2 0 0 1 2 -2z", .stroke = w }} };
pub const window_restore: Icon = .{ .parts = &.{ .{ .d = "M7 9h6a2 2 0 0 1 2 2v6a2 2 0 0 1 -2 2h-6a2 2 0 0 1 -2 -2v-6a2 2 0 0 1 2 -2z", .stroke = w }, .{ .d = "M9 5h8a2 2 0 0 1 2 2v8", .stroke = w } } };
pub const chevron_down: Icon = .{ .parts = &.{.{ .d = "M6 9l6 6 6-6", .stroke = w }} };
pub const chevron_up: Icon = .{ .parts = &.{.{ .d = "M6 15l6-6 6 6", .stroke = w }} };
pub const minus: Icon = .{ .parts = &.{.{ .d = "M5 12h14", .stroke = w }} };

pub const Name = enum { search, play, flask, sun, moon, gear, chevron_left, chevron_right, arrow_right, download, upload, check, close, sidebar, notes, code, folder, file, panel_bottom, expand, shrink, refresh, lightbulb, palette, vim, book_open, bolt, plus, trash, pencil, copy, alert, eye_off, send, sparkles, grid, layers, plug, feather, panel_left_close, panel_left_open, window_minimize, window_maximize, window_restore, chevron_down, chevron_up, minus };

pub fn get(name: Name) *const Icon {
    return switch (name) {
        inline else => |n| &@field(@This(), @tagName(n)),
    };
}

/// The icon named `name`, as `"chevron_left"`; null for none.
pub fn byName(name: []const u8) ?*const Icon {
    return get(std.meta.stringToEnum(Name, name) orelse return null);
}

test "every icon's path data parses, and names find them" {
    const svg = @import("scene").svg;
    var arena: std.heap.ArenaAllocator = .init(std.testing.allocator);
    defer arena.deinit();
    for (std.enums.values(Name)) |n| for (get(n).parts) |part| {
        var path: @import("scene").Path = .{};
        try svg.parse(arena.allocator(), part.d, &path);
        try std.testing.expect(path.verbs.items.len > 1);
    };
    try std.testing.expectEqual(&trash, byName("trash").?);
    try std.testing.expectEqual(@as(?*const Icon, null), byName("nope"));
}
