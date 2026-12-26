//! The app's windows as screen readers and other assistive technology have them, over what each
//! system has for it: AT-SPI on Linux, UI Automation on Windows, elements in a page. Nothing is shown on macOS yet.
//!
//! The loop gives each window's tree after a frame and carries out what readers ask:
//!
//!   readers.serve();
//!   while (readers.take()) |r| { …; readers.done(r); }
//!   if (readers.on()) { const w = try readers.window(id); …fill w.next…; try readers.changed(w, place, active); }

const builtin = @import("builtin");

/// Where a window is on the screen, in the system's pixels, when the system says, and how many of
/// them a logical pixel is.
pub const Place = struct { at: ?[2]f32 = null, scale: f32 = 1 };

/// Shows `window` as it is now, for readers that ask between frames. Does nothing while the app is
/// in the middle of changing it.
pub const Source = struct { ctx: *anyopaque, show: *const fn (ctx: *anyopaque, window: u32) void };

pub const Readers = switch (builtin.os.tag) {
    .linux => @import("backend/linux/Bridge.zig"),
    .windows => @import("backend/windows/Bridge.zig"),
    .wasi => @import("backend/web/Bridge.zig"),
    else => @import("backend/none.zig"),
};

test {
    _ = Readers;
}
