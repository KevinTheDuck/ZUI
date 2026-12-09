const event = @import("event.zig");

pub const Platform = @import("backend/sdl3/Platform.zig");
pub const Window = @import("backend/sdl3/Window.zig");
pub const Event = event.Event;
pub const WindowId = event.WindowId;

test {
    _ = Platform;
    _ = Window;
}
