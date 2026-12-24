//! The app's windows as screen readers and other assistive technology have them, over what each
//! system has for it: AT-SPI on Linux. Nothing is shown on Windows and macOS yet.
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

pub const Readers = if (builtin.os.tag == .linux) @import("backend/linux/Bridge.zig") else @import("backend/none.zig");

test {
    _ = Readers;
}
