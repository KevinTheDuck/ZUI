const std = @import("std");
const c = @import("sdl3");
const WindowId = @import("core").event.WindowId;

const Window = @This();

handle: *c.SDL_Window,

pub const Options = struct {
    title: [:0]const u8,
    width: u32,
    height: u32,
    resizable: bool = true,
    /// False for a window without the system's title bar and borders, which the app draws.
    decorated: bool = true,
};

/// What a point of the window is to the system, in SDL's order.
pub const HitRegion = enum(c_int) {
    normal,
    drag,
    resize_top_left,
    resize_top,
    resize_top_right,
    resize_right,
    resize_bottom_right,
    resize_bottom,
    resize_bottom_left,
    resize_left,
};

/// Asked for the region at a point in logical pixels, whenever the system wants to know.
/// It must be quick and must not allocate.
pub const HitTest = struct {
    ctx: *anyopaque,
    f: *const fn (ctx: *anyopaque, x: f32, y: f32) HitRegion,
};

pub const Error = error{WindowCreate};

fn scaleToWindowPoints(v: u32, display_scale: f32, pixel_density: f32) c_int {
    if (v == 0) return 0;
    if (display_scale > 0 and pixel_density > 0) {
        return @max(1, std.math.lossyCast(c_int, @round(@as(f64, @floatFromInt(v)) * display_scale / pixel_density)));
    }
    return std.math.lossyCast(c_int, v);
}

/// Logical pixels in one of SDL's window points; 1 when the system does not say.
pub fn logicalPerPoint(handle: ?*c.SDL_Window) f32 {
    const display = c.SDL_GetWindowDisplayScale(handle);
    const density = c.SDL_GetWindowPixelDensity(handle);
    return if (display > 0 and density > 0) density / display else 1;
}

fn toWindowPoints(handle: *c.SDL_Window, w: u32, h: u32) [2]c_int {
    const display = c.SDL_GetWindowDisplayScale(handle);
    const density = c.SDL_GetWindowPixelDensity(handle);
    return .{ scaleToWindowPoints(w, display, density), scaleToWindowPoints(h, display, density) };
}

pub fn open(opts: Options) Error!Window {
    var flags: c.SDL_WindowFlags = c.SDL_WINDOW_HIGH_PIXEL_DENSITY;
    if (opts.resizable) flags |= c.SDL_WINDOW_RESIZABLE;
    if (!opts.decorated) flags |= c.SDL_WINDOW_BORDERLESS;
    const handle = c.SDL_CreateWindow(opts.title, std.math.lossyCast(c_int, opts.width), std.math.lossyCast(c_int, opts.height), flags) orelse
        return error.WindowCreate;
    const display = c.SDL_GetWindowDisplayScale(handle);
    const density = c.SDL_GetWindowPixelDensity(handle);
    if (display > 0 and density > 0 and @abs(display / density - 1.0) > 0.01) {
        // Windows and X11 interpret window dimensions as physical pixels instead of logical points.
        _ = c.SDL_SetWindowSize(handle, scaleToWindowPoints(opts.width, display, density), scaleToWindowPoints(opts.height, display, density));
    }
    return .{ .handle = handle };
}

/// Opens a popup window of this one, without the system's borders, and transparent where
/// nothing is drawn. `at` is in this window's logical pixels, as in `popupPlace`; the system
/// may move it to keep it on the screen. It does not take the keyboard.
pub fn openPopup(self: Window, at: Rect, takes_pointer: bool) Error!Window {
    const r = self.points(at);
    const kind: c.SDL_WindowFlags = if (takes_pointer) c.SDL_WINDOW_POPUP_MENU else c.SDL_WINDOW_TOOLTIP;
    const flags = kind | c.SDL_WINDOW_TRANSPARENT | c.SDL_WINDOW_HIGH_PIXEL_DENSITY | c.SDL_WINDOW_NOT_FOCUSABLE;
    return .{ .handle = c.SDL_CreatePopupWindow(self.handle, r[0], r[1], r[2], r[3], flags) orelse return error.WindowCreate };
}

/// Moves and resizes popup `popup` of this window.
pub fn placePopup(self: Window, popup: Window, at: Rect) void {
    const r = self.points(at);
    _ = c.SDL_SetWindowSize(popup.handle, r[2], r[3]);
    _ = c.SDL_SetWindowPosition(popup.handle, r[0], r[1]);
    _ = c.SDL_SyncWindow(popup.handle);
}

/// How far from `at` the system put popup `popup` of this window, in logical pixels.
pub fn popupShift(self: Window, popup: Window, at: Rect) [2]f32 {
    const r = self.points(at);
    var x: c_int = r[0];
    var y: c_int = r[1];
    _ = c.SDL_GetWindowPosition(popup.handle, &x, &y);
    const k = logicalPerPoint(self.handle);
    return .{ @as(f32, @floatFromInt(x - r[0])) * k, @as(f32, @floatFromInt(y - r[1])) * k };
}

/// Shows `pixels`, premultiplied RGBA8 of `size`, in a popup window.
pub fn present(self: Window, pixels: []u8, size: [2]u32) Error!void {
    const to = c.SDL_GetWindowSurface(self.handle) orelse return error.WindowCreate;
    const from = c.SDL_CreateSurfaceFrom(@intCast(size[0]), @intCast(size[1]), c.SDL_PIXELFORMAT_RGBA32, pixels.ptr, @intCast(size[0] * 4)) orelse return error.WindowCreate;
    defer c.SDL_DestroySurface(from);
    _ = c.SDL_SetSurfaceBlendMode(from, c.SDL_BLENDMODE_NONE);
    if (!c.SDL_BlitSurface(from, null, to, null) or !c.SDL_UpdateWindowSurface(self.handle)) return error.WindowCreate;
}

/// Logical pixels.
pub const Rect = struct { x: f32, y: f32, w: f32, h: f32 };

fn points(self: Window, r: Rect) [4]c_int {
    const k = 1 / logicalPerPoint(self.handle);
    var out: [4]c_int = undefined;
    for (&out, [4]f32{ r.x, r.y, r.w, r.h }) |*o, v| o.* = std.math.lossyCast(c_int, @round(v * k));
    return .{ out[0], out[1], @max(1, out[2]), @max(1, out[3]) };
}

/// The part of its display the window may use, in its own logical pixels, and whether the
/// system says where in it the window is: Wayland does not, and `x` and `y` are 0 there.
pub fn screen(self: Window) ?struct { area: Rect, known: bool } {
    const display = c.SDL_GetDisplayForWindow(self.handle);
    var r: c.SDL_Rect = undefined;
    if (display == 0 or !c.SDL_GetDisplayUsableBounds(display, &r)) return null;
    var x: c_int = r.x;
    var y: c_int = r.y;
    const driver = std.mem.span(c.SDL_GetCurrentVideoDriver() orelse return null);
    const known = !std.mem.eql(u8, driver, "wayland");
    if (known) _ = c.SDL_GetWindowPosition(self.handle, &x, &y);
    const k = logicalPerPoint(self.handle);
    return .{ .known = known, .area = .{
        .x = @as(f32, @floatFromInt(r.x - x)) * k,
        .y = @as(f32, @floatFromInt(r.y - y)) * k,
        .w = @as(f32, @floatFromInt(r.w)) * k,
        .h = @as(f32, @floatFromInt(r.h)) * k,
    } };
}

pub fn close(self: Window) void {
    c.SDL_DestroyWindow(self.handle);
}

pub fn id(self: Window) WindowId {
    return c.SDL_GetWindowID(self.handle);
}

pub fn setTitle(self: Window, title: [:0]const u8) void {
    _ = c.SDL_SetWindowTitle(self.handle, title);
}

pub fn setMinSize(self: Window, width: u32, height: u32) void {
    const pts = toWindowPoints(self.handle, width, height);
    _ = c.SDL_SetWindowMinimumSize(self.handle, pts[0], pts[1]);
}

pub fn setMaxSize(self: Window, width: u32, height: u32) void {
    const pts = toWindowPoints(self.handle, width, height);
    _ = c.SDL_SetWindowMaximumSize(self.handle, pts[0], pts[1]);
}

pub fn startTextInput(self: Window) void {
    _ = c.SDL_StartTextInput(self.handle);
}

pub fn stopTextInput(self: Window) void {
    _ = c.SDL_StopTextInput(self.handle);
}

pub fn setTextInputArea(self: Window, x: i32, y: i32, w: i32, h: i32, cursor: i32) void {
    const factor = 1 / logicalPerPoint(self.handle);
    const toPoints = struct {
        fn f(v: i32, k: f32) c_int {
            return std.math.lossyCast(c_int, @round(@as(f64, @floatFromInt(v)) * k));
        }
    }.f;
    const rect: c.SDL_Rect = .{ .x = toPoints(x, factor), .y = toPoints(y, factor), .w = toPoints(w, factor), .h = toPoints(h, factor) };
    _ = c.SDL_SetTextInputArea(self.handle, &rect, toPoints(cursor, factor));
}

pub fn sizePx(self: Window) [2]u32 {
    var w: c_int = 0;
    var h: c_int = 0;
    _ = c.SDL_GetWindowSizeInPixels(self.handle, &w, &h);
    return .{ @intCast(@max(w, 0)), @intCast(@max(h, 0)) };
}

pub fn scale(self: Window) f32 {
    const s = c.SDL_GetWindowDisplayScale(self.handle);
    return if (s > 0) s else 1;
}

pub fn minimize(self: Window) void {
    _ = c.SDL_MinimizeWindow(self.handle);
}

/// Maximizes the window, or restores it when it is maximized.
pub fn toggleMaximize(self: Window) void {
    _ = if (self.isMaximized()) c.SDL_RestoreWindow(self.handle) else c.SDL_MaximizeWindow(self.handle);
}

pub fn isMaximized(self: Window) bool {
    return c.SDL_GetWindowFlags(self.handle) & c.SDL_WINDOW_MAXIMIZED != 0;
}

pub fn isMinimized(self: Window) bool {
    return c.SDL_GetWindowFlags(self.handle) & c.SDL_WINDOW_MINIMIZED != 0;
}

pub fn isOccluded(self: Window) bool {
    return c.SDL_GetWindowFlags(self.handle) & c.SDL_WINDOW_OCCLUDED != 0;
}

/// The refresh rate of the display the window is on, in hertz; 0 when the system does not
/// say.
pub fn refreshHz(self: Window) f32 {
    const display = c.SDL_GetDisplayForWindow(self.handle);
    if (display == 0) return 0;
    const mode = c.SDL_GetCurrentDisplayMode(display) orelse return 0;
    return mode.*.refresh_rate;
}

pub fn isFullscreen(self: Window) bool {
    return c.SDL_GetWindowFlags(self.handle) & c.SDL_WINDOW_FULLSCREEN != 0;
}

/// Lets the system move and resize the window from the regions `hit` names; `hit` must
/// outlive the window or the next call. Null turns it off.
pub fn setHitTest(self: Window, hit: ?*const HitTest) void {
    if (hit) |h| {
        _ = c.SDL_SetWindowHitTest(self.handle, hitTest, @constCast(h));
    } else {
        _ = c.SDL_SetWindowHitTest(self.handle, null, null);
    }
}

fn hitTest(win: ?*c.SDL_Window, area: [*c]const c.SDL_Point, data: ?*anyopaque) callconv(.c) c.SDL_HitTestResult {
    const h: *const HitTest = @ptrCast(@alignCast(data orelse return c.SDL_HITTEST_NORMAL));
    // SDL gives the point in window points; layout works in logical pixels.
    const k = logicalPerPoint(win);
    const region = h.f(h.ctx, @as(f32, @floatFromInt(area.*.x)) * k, @as(f32, @floatFromInt(area.*.y)) * k);
    return @intCast(@backingInt(region));
}

test "scaleToWindowPoints maps logical pixels across macOS, Wayland, Windows and X11" {
    try std.testing.expectEqual(@as(c_int, 960), scaleToWindowPoints(960, 2.0, 2.0));
    try std.testing.expectEqual(@as(c_int, 1920), scaleToWindowPoints(960, 2.0, 1.0));
    try std.testing.expectEqual(@as(c_int, 1440), scaleToWindowPoints(960, 1.5, 1.0));
    try std.testing.expectEqual(@as(c_int, 0), scaleToWindowPoints(0, 2.0, 1.0));
    try std.testing.expectEqual(@as(c_int, 1), scaleToWindowPoints(1, 0.5, 2.0));
    try std.testing.expectEqual(@as(c_int, 960), scaleToWindowPoints(960, 0.0, 1.0));
    try std.testing.expectEqual(@as(c_int, 960), scaleToWindowPoints(960, 2.0, 0.0));
}
