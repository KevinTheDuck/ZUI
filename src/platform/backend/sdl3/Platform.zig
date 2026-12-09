const c = @import("sdl3");
const Event = @import("../../event.zig").Event;

const Platform = @This();

pub const Error = error{PlatformInit};

pub fn init() Error!Platform {
    if (!c.SDL_Init(c.SDL_INIT_VIDEO)) return error.PlatformInit;
    return .{};
}

pub fn deinit(_: *Platform) void {
    c.SDL_Quit();
}

pub fn lastError(_: *const Platform) [*:0]const u8 {
    return c.SDL_GetError();
}

pub fn videoDriver(_: *const Platform) [*:0]const u8 {
    return c.SDL_GetCurrentVideoDriver() orelse "none";
}

pub fn pollEvent(_: *Platform) ?Event {
    var e: c.SDL_Event = undefined;
    while (c.SDL_PollEvent(&e)) {
        if (translate(&e)) |ev| return ev;
    }
    return null;
}

/// Sleeps until an event arrives.
pub fn waitEvent(_: *Platform) ?Event {
    var e: c.SDL_Event = undefined;
    while (c.SDL_WaitEvent(&e)) {
        if (translate(&e)) |ev| return ev;
    }
    return null;
}

fn translate(e: *const c.SDL_Event) ?Event {
    return switch (e.type) {
        c.SDL_EVENT_QUIT => .quit,
        c.SDL_EVENT_WINDOW_CLOSE_REQUESTED => .{ .close_requested = e.window.windowID },
        c.SDL_EVENT_WINDOW_PIXEL_SIZE_CHANGED => .{ .resized = e.window.windowID },
        c.SDL_EVENT_WINDOW_DISPLAY_SCALE_CHANGED => .{ .scale_changed = e.window.windowID },
        c.SDL_EVENT_WINDOW_EXPOSED => .{ .exposed = e.window.windowID },
        else => null,
    };
}
