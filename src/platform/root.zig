const builtin = @import("builtin");
const event = @import("core").event;

/// Whether the app runs in a web page.
pub const web = builtin.cpu.arch.isWasm();
pub const Platform = if (web) @import("backend/web/Platform.zig") else @import("backend/sdl3/Platform.zig");
pub const MenuItem = @import("desktop.zig").MenuItem;
pub const Picture = @import("desktop.zig").Picture;
pub const Window = if (web) @import("backend/web/Window.zig") else @import("backend/sdl3/Window.zig");
/// The desktop's message buses, on Linux.
pub const Bus = if (builtin.os.tag == .linux) @import("backend/linux/Bus.zig") else void;
/// Messages between processes, on Windows.
pub const Handover = if (builtin.os.tag == .windows) @import("backend/windows/Handover.zig") else void;
pub const FrameTurn = if (web) @import("backend/web/FrameTurn.zig") else @import("backend/sdl3/FrameTurn.zig");
pub const sessionBus = if (web) {} else @import("backend/sdl3/Desktop.zig").sessionBus;
pub const Event = event.Event;
pub const WindowId = event.WindowId;
pub const Pointer = event.Pointer;
pub const Button = event.Button;
pub const MouseButton = event.MouseButton;
pub const Key = event.Key;
pub const KeyCode = event.KeyCode;
pub const Mods = event.Mods;
pub const Cursor = event.Cursor;

test {
    _ = Platform;
    _ = Window;
    if (!web) _ = @import("backend/sdl3/DragSource.zig");
    if (!web) _ = @import("backend/sdl3/Desktop.zig");
    if (Handover != void) _ = Handover;
}
