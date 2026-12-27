//! Window events, as the platform reports them and input handles them.

const std = @import("std");
const builtin = @import("builtin");

pub const WindowId = u32;

pub const Event = union(enum) {
    quit,
    close_requested: WindowId,
    /// It has another size, or was maximized, made full screen or brought back from either.
    resized: WindowId,
    scale_changed: WindowId,
    exposed: WindowId,
    /// The window has another place on the screen. Not every system tells.
    moved: WindowId,
    minimized: WindowId,
    restored: WindowId,
    occluded: WindowId,
    mouse_moved: Pointer,
    /// The pointer left the window.
    mouse_left: WindowId,
    mouse_down: Button,
    mouse_up: Button,
    mouse_wheel: Wheel,
    /// The fingers left the touchpad they were scrolling on.
    scroll_released: Pointer,
    touch: Touch,
    pinch: Pinch,
    key_down: Key,
    key_up: Key,
    /// Committed UTF-8 text from the keyboard or IME; `text` is valid until the next poll/wait.
    text_input: TextInput,
    /// Text the system pastes of itself, or gives after `Clipboard.ask`.
    pasted: TextInput,
    /// Active IME composition string; `text` is valid until the next poll/wait.
    text_editing: TextEditing,
    /// The selection was moved by something other than keys and presses, as a phone's keyboard does.
    text_selected: TextSelected,
    /// Something dragged from another app is over the window, which tells what only on the drop.
    drop_moved: Pointer,
    /// It left the window, or was dropped with nothing in it to take.
    drop_left: WindowId,
    dropped: Dropped,
    /// What was dragged out of the window was dropped on another app, or on none.
    drag_out_done: DragOutDone,
    /// Woken from another thread via `wake()`.
    wake,
    /// The window lost keyboard focus: held keys and buttons are let go.
    focus_lost: WindowId,
    focus_gained: WindowId,
    /// The system changed between light and dark.
    system_theme: SystemTheme,
    /// The system now asks for less motion, or no longer does.
    reduced_motion: bool,
    /// An item of the tray icon's menu or of the menu bar was picked, by its id.
    menu_picked: u32,
    notification_clicked: u32,

    /// The window the event is for; null for the app's, as `quit`.
    pub fn window(e: Event) ?WindowId {
        return switch (e) {
            .quit, .wake, .system_theme, .reduced_motion, .menu_picked, .notification_clicked => null,
            inline else => |v| if (@TypeOf(v) == WindowId) v else v.window,
        };
    }
};

/// Whether the system asks for light or dark apps; `unknown` where it does not say.
pub const SystemTheme = enum { unknown, light, dark };

/// `text` points into the platform event scratch buffer and is valid until the next poll/wait.
pub const TextInput = struct {
    window: WindowId,
    text: []const u8,
    /// How many characters before and after the selection it replaces besides, as when a phone's
    /// keyboard corrects a word.
    before: u32 = 0,
    after: u32 = 0,
};

/// How many characters either end of the selection moved, forward or back.
pub const TextSelected = struct {
    window: WindowId,
    start: i32,
    end: i32,
};

/// `text` points into the platform event scratch buffer and is valid until the next poll/wait.
pub const TextEditing = struct {
    window: WindowId,
    text: []const u8,
    start: i32,
    length: i32,
};

/// Files or text dropped from another app, valid until the next poll/wait.
pub const Dropped = struct {
    window: WindowId,
    x: f32,
    y: f32,
    mods: Mods = .{},
    paths: []const []const u8 = &.{},
    text: []const u8 = "",
};

/// What dragging a box out of the window gives other apps, which copy it: files, by paths from
/// the root, or text. With both, apps that take no files get the text.
pub const DragOut = struct {
    files: []const []const u8 = &.{},
    text: []const u8 = "",
};

pub const DragOutDone = struct {
    window: WindowId,
    /// An app took it.
    dropped: bool,
};

/// Positions are logical pixels from the window's top-left.
pub const Pointer = struct {
    window: WindowId,
    x: f32,
    y: f32,
    mods: Mods,
};

pub const Button = struct {
    window: WindowId,
    x: f32,
    y: f32,
    button: MouseButton,
    /// 1 for a single click, 2 for a double click, and so on.
    clicks: u8,
    mods: Mods,
};

pub const MouseButton = enum { left, middle, right, other };

/// A wheel or touchpad scroll at the pointer: how far to move the content, in logical
/// pixels, positive to the right and down.
pub const Wheel = struct {
    window: WindowId,
    x: f32,
    y: f32,
    dx: f32,
    dy: f32,
    /// By fingers on a touchpad, which the content follows, rather than by a wheel's steps.
    touchpad: bool = false,
    mods: Mods,
};

/// A finger on a touch screen.
pub const Touch = struct {
    window: WindowId,
    /// The same from its start to its end.
    finger: u64,
    x: f32,
    y: f32,
    phase: Phase,
    mods: Mods = .{},

    /// Cancelled, the system took it for a gesture of its own.
    pub const Phase = enum { start, move, end, cancel };
};

/// Two fingers spread or closed on a touchpad, over the pointer.
pub const Pinch = struct {
    window: WindowId,
    x: f32,
    y: f32,
    phase: Phase,
    /// How much larger since the last one.
    scale: f32 = 1,
    mods: Mods,

    pub const Phase = enum { start, move, end };
};

pub const Key = struct {
    window: WindowId,
    code: KeyCode,
    mods: Mods,
    repeat: bool,
    /// AltGr, or Option on macOS, makes it type another character than it does alone: in an
    /// input that character is typed, whatever is bound to the keys.
    typed: bool = false,
};

/// The key as the keyboard layout names it: printable keys are their lowercase codepoint.
pub const KeyCode = enum(u32) {
    backspace = 0x08,
    tab = 0x09,
    enter = 0x0d,
    escape = 0x1b,
    delete = 0x7f,
    f1 = 0x4000003a,
    f2 = 0x4000003b,
    f3 = 0x4000003c,
    f4 = 0x4000003d,
    f5 = 0x4000003e,
    f6 = 0x4000003f,
    f7 = 0x40000040,
    f8 = 0x40000041,
    f9 = 0x40000042,
    f10 = 0x40000043,
    f11 = 0x40000044,
    f12 = 0x40000045,
    insert = 0x40000049,
    home = 0x4000004a,
    page_up = 0x4000004b,
    end = 0x4000004d,
    page_down = 0x4000004e,
    right = 0x4000004f,
    left = 0x40000050,
    down = 0x40000051,
    up = 0x40000052,
    _,

    pub fn char(comptime ch: u8) KeyCode {
        return @fromBackingInt(@intCast(ch));
    }

    /// F1 to F12, by number.
    pub fn function(n: u8) KeyCode {
        std.debug.assert(n >= 1 and n <= 12);
        return @fromBackingInt(0x4000003a + @as(u32, n) - 1);
    }
};

pub const Mods = packed struct(u8) {
    shift: bool = false,
    ctrl: bool = false,
    alt: bool = false,
    super: bool = false,
    _: u4 = 0,

    /// The shortcut modifier: Command on macOS, Control elsewhere.
    pub fn primary(self: Mods) bool {
        return if (mac()) self.super else self.ctrl;
    }
};

/// Whether keys follow macOS's customs. In a browser it is the page that knows.
pub fn mac() bool {
    return if (comptime builtin.cpu.arch.isWasm()) browser_on_mac else builtin.os.tag == .macos;
}

/// Set by the page before the app starts.
pub var browser_on_mac = false;

/// The pointer's shape, as CSS `cursor` names it.
pub const Cursor = enum { default, pointer, text, move, grab, grabbing, not_allowed, col_resize, row_resize, nwse_resize, nesw_resize, crosshair };

test "events name their window, except the app's own" {
    try std.testing.expectEqual(@as(?WindowId, 3), (Event{ .resized = 3 }).window());
    try std.testing.expectEqual(@as(?WindowId, 7), (Event{ .mouse_moved = .{ .window = 7, .x = 0, .y = 0, .mods = .{} } }).window());
    try std.testing.expectEqual(@as(?WindowId, null), (Event{ .wake = {} }).window());
}
