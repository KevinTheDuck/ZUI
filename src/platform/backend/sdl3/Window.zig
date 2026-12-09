const c = @import("sdl3");
const WindowId = @import("../../event.zig").WindowId;

const Window = @This();

handle: *c.SDL_Window,

pub const Options = struct {
    title: [:0]const u8,
    width: u32,
    height: u32,
    resizable: bool = true,
};

pub const Error = error{WindowCreate};

pub fn open(opts: Options) Error!Window {
    var flags: c.SDL_WindowFlags = c.SDL_WINDOW_HIGH_PIXEL_DENSITY;
    if (opts.resizable) flags |= c.SDL_WINDOW_RESIZABLE;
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
