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

pub fn open(opts: Options) Error!Window {
    var flags: c.SDL_WindowFlags = c.SDL_WINDOW_HIGH_PIXEL_DENSITY;
    if (opts.resizable) flags |= c.SDL_WINDOW_RESIZABLE;
    if (!opts.decorated) flags |= c.SDL_WINDOW_BORDERLESS;
    const handle = c.SDL_CreateWindow(opts.title, @intCast(opts.width), @intCast(opts.height), flags) orelse
        return error.WindowCreate;
    return .{ .handle = handle };
}

pub fn close(self: Window) void {
    c.SDL_DestroyWindow(self.handle);
}

pub fn id(self: Window) WindowId {
    return c.SDL_GetWindowID(self.handle);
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
    const display = c.SDL_GetWindowDisplayScale(win);
    const k = if (display > 0) c.SDL_GetWindowPixelDensity(win) / display else 1;
    const region = h.f(h.ctx, @as(f32, @floatFromInt(area.*.x)) * k, @as(f32, @floatFromInt(area.*.y)) * k);
    return @intCast(@intFromEnum(region));
}
