//! The canvas an app draws in. It is the one window: the page has its place and size.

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
};

pub fn open(opts: Options) Error!Window {
    page.canvas_open(opts.width, opts.height);
    return .{};
}

pub fn close(_: Window) void {}

/// The one there is.
pub const only: WindowId = 1;

pub fn id(_: Window) WindowId {
    return only;
}

pub fn title(_: Window) []const u8 {
    return "";
}

pub fn setTitle(_: Window, _: [:0]const u8) void {}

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
    return true;
}

pub fn isFullscreen(_: Window) bool {
    return false;
}

pub fn setFullScreen(_: Window, _: bool) void {}

pub fn startTextInput(_: Window) void {}
pub fn stopTextInput(_: Window) void {}
pub fn setTextInputArea(_: Window, _: i32, _: i32, _: i32, _: i32, _: i32) void {}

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
pub fn isOccluded(_: Window) bool {
    return false;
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
