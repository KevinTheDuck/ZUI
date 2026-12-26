//! What a window is asked for and answers, as the backends take it.

pub const Options = struct {
    title: [:0]const u8,
    width: u32,
    height: u32,
    resizable: bool = true,
    /// False for a window without the system's title bar and borders, which the app draws.
    decorated: bool = true,
    position: Position = .auto,
    state: State = .normal,
    always_on_top: bool = false,
};

/// Where a window opens. Wayland leaves it to the desktop, whatever is asked.
pub const Position = union(enum) {
    /// Where the system puts it.
    auto,
    center,
    /// The desktop's units, which run over all its displays; a place on none of them is as
    /// `auto`.
    at: [2]i32,
};

pub const State = enum { normal, maximized, full_screen };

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

/// Logical pixels.
pub const Rect = struct { x: f32, y: f32, w: f32, h: f32 };
