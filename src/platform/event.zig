pub const WindowId = u32;

pub const Event = union(enum) {
    quit,
    close_requested: WindowId,
    resized: WindowId,
    scale_changed: WindowId,
    exposed: WindowId,
};
