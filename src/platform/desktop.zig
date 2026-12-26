//! What the desktop shows for the app beside its windows, as the backends take it.

const event = @import("core").event;

pub const MenuItem = struct {
    /// Told when it is picked; not 0.
    id: u32 = 0,
    text: []const u8 = "",
    separator: bool = false,
    checked: ?bool = null,
    disabled: bool = false,
    /// Shown beside it where the system does.
    keys: ?Keys = null,
    items: []const MenuItem = &.{},

    pub const Keys = struct { code: event.KeyCode, mods: event.Mods };
};

pub const Picture = struct {
    width: u32,
    height: u32,
    /// Its colors not multiplied by alpha.
    rgba: []const u8,
};

pub const Tray = struct {
    icon: ?Picture,
    tooltip: []const u8 = "",
    items: []const MenuItem = &.{},
};

pub const Notification = struct {
    /// Told when it is clicked; not 0.
    id: u32,
    title: []const u8,
    body: []const u8 = "",
    clickable: bool = false,
};

/// Where a tray icon and notifications tell what was done with them.
pub const Told = struct {
    menu: *const fn (id: u32) void,
    notification: *const fn (id: u32) void,
};

/// What a system file dialog asks for: files to open, a folder, or where to save.
pub const FileDialog = struct {
    kind: Kind = .open,
    /// Named sets of extensions without dots, `zip;tar`. They and `default` must last until
    /// `done` is called.
    filters: []const Filter = &.{},
    /// The folder it starts in, or for `save` the path it suggests.
    default: ?[*:0]const u8 = null,
    many: bool = false,

    pub const Kind = enum { open, folder, save };
    pub const Filter = struct { name: [*:0]const u8, pattern: [*:0]const u8 };
};

/// Gets the paths chosen, none when cancelled, null when the dialog failed; it may be called
/// on another thread, and the paths last only as long as the call.
pub const FileDialogDone = *const fn (ctx: *anyopaque, paths: ?[]const [*:0]const u8) void;
