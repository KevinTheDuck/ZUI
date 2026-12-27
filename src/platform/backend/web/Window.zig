//! The canvas an app draws in. It is the one window: the page has its place and size.

const std = @import("std");
const WindowId = @import("core").event.WindowId;
const window = @import("../../window.zig");

const Window = @This();
pub const Options = window.Options;
pub const Position = window.Position;
pub const State = window.State;
pub const HitRegion = window.HitRegion;
pub const HitTest = window.HitTest;
pub const Rect = window.Rect;
pub const Error = error{WindowCreate};

/// What the page does for its canvas, in `zui.js`.
const page = struct {
    /// Lays it out, `width` × `height` when the page leaves its size open.
    extern "zui" fn canvas_open(width: u32, height: u32) void;
    /// Its device pixels; returns how many there are in a logical one.
    extern "zui" fn canvas_size(size: *[2]u32) f32;
    /// Names the page, unless it has a name of its own.
    extern "zui" fn set_title(ptr: [*]const u8, len: usize) void;
    extern "zui" fn has_focus() bool;
    extern "zui" fn is_seen() bool;
    extern "zui" fn is_full_screen() bool;
    extern "zui" fn set_full_screen(on: bool) void;
    /// Whether what the user types is text, which brings up the keyboard of a phone.
    extern "zui" fn text_input(on: bool) void;
    /// Where the caret is, for the windows of input methods.
    extern "zui" fn text_area(x: i32, y: i32, height: i32) void;
    /// The text around the caret: `selected` of its bytes, after `before`, are selected. `how` is a
    /// `How`.
    extern "zui" fn text_field(id: u32, text: ?[*]const u8, len: usize, before: usize, selected: usize, how: u32) void;
};

var is_open = false;

pub fn open(opts: Options) Error!Window {
    if (is_open) {
        std.log.warn("a page has one window: its canvas", .{});
        return error.WindowCreate;
    }
    is_open = true;
    page.canvas_open(opts.width, opts.height);
    const w: Window = .{};
    w.setTitle(opts.title);
    return w;
}

pub fn close(_: Window) void {
    is_open = false;
}

/// The one there is.
pub const only: WindowId = 1;

pub fn id(_: Window) WindowId {
    return only;
}

pub fn title(_: Window) []const u8 {
    return "";
}

pub fn setTitle(_: Window, to: [:0]const u8) void {
    page.set_title(to.ptr, to.len);
}

pub fn sizePx(_: Window) [2]u32 {
    var size: [2]u32 = undefined;
    _ = page.canvas_size(&size);
    return size;
}

pub fn scale(_: Window) f32 {
    var size: [2]u32 = undefined;
    return page.canvas_size(&size);
}

/// Unknown: the page steps the loop once a refresh, so nothing else is to pace it.
pub fn refreshHz(_: Window) f32 {
    return 0;
}

pub fn hasFocus(_: Window) bool {
    return page.has_focus();
}

pub fn isFullscreen(_: Window) bool {
    return page.is_full_screen();
}

/// A browser does so only in answer to a click or a key.
pub fn setFullScreen(_: Window, on: bool) void {
    page.set_full_screen(on);
}

pub fn startTextInput(_: Window) void {
    page.text_input(true);
}
pub fn stopTextInput(_: Window) void {
    page.text_input(false);
}
pub fn setTextInputArea(_: Window, x: i32, y: i32, _: i32, h: i32, cursor: i32) void {
    page.text_area(x +| cursor, y, h);
}

/// The text being edited, for keyboards that correct what is there.
pub const TextInputField = struct {
    id: u64,
    text: []const u8,
    /// In bytes.
    selection: [2]u32,
    multiline: bool = false,
    secret: bool = false,
    /// Counts as `element.TextInput.Keyboard` does.
    keyboard: u32 = 0,
    /// The keyboard is not to come up yet.
    away: bool = false,
};
const How = packed struct(u32) { multiline: bool, secret: bool, away: bool, keyboard: u29 };

/// How much of the text the page gets on either side of the caret.
const around = 1000;

pub fn setTextInputField(_: Window, field: ?TextInputField) void {
    const f = field orelse return page.text_field(0, null, 0, 0, 0, 0);
    const a, const b = f.selection;
    // A selection that long is replaced as a whole.
    const long = b - a > 2 * around;
    const start = if (long) a else floor(f.text, a -| around);
    const end = floor(f.text, if (long) a + around else @min(b + around, f.text.len));
    const how: How = .{ .multiline = f.multiline, .secret = f.secret, .away = f.away, .keyboard = @intCast(f.keyboard) };
    page.text_field(@truncate(f.id), f.text.ptr + start, end - start, a - start, @min(b, end) - a, @bitCast(how));
}

/// The start of the character `at` is in.
fn floor(s: []const u8, at: usize) usize {
    var i = at;
    while (i > 0 and i < s.len and s[i] & 0xc0 == 0x80) i -= 1;
    return i;
}

// The page's to decide.

pub fn position(_: Window) ?[2]i32 {
    return null;
}
pub fn setPosition(_: Window, _: [2]i32) void {}
pub fn setSize(_: Window, _: u32, _: u32) void {}
pub fn setMinSize(_: Window, _: u32, _: u32) void {}
pub fn setMaxSize(_: Window, _: u32, _: u32) void {}
pub fn setAlwaysOnTop(_: Window, _: bool) void {}
pub fn setIcon(_: Window, _: u32, _: u32, _: []const u8) void {}
pub fn raise(_: Window) void {}
pub fn hide(_: Window) void {}
pub fn minimize(_: Window) void {}
pub fn toggleMaximize(_: Window) void {}
pub fn isMaximized(_: Window) bool {
    return false;
}
pub fn isMinimized(_: Window) bool {
    return false;
}
/// Scrolled out of view, or in a tab behind another.
pub fn isOccluded(_: Window) bool {
    return !page.is_seen();
}
pub fn setHitTest(_: Window, _: ?*const HitTest) void {}
pub fn native(_: Window) ?*anyopaque {
    return null;
}

// Overlays stay in the canvas.

pub fn screen(_: Window) ?struct { area: Rect, known: bool } {
    return null;
}
pub fn openPopup(_: Window, _: Rect, _: bool) Error!Window {
    return error.WindowCreate;
}
pub fn placePopup(_: Window, _: Window, _: Rect) void {}
pub fn popupShift(_: Window, _: Window, _: Rect) [2]f32 {
    return .{ 0, 0 };
}
pub fn present(_: Window, _: []u8, _: [2]u32) Error!void {}
