pub const Input = @import("Input.zig");
pub const Keymap = @import("Keymap.zig");
pub const Keystroke = Keymap.Keystroke;
pub const Dragging = @import("Dragging.zig");
pub const Gestures = @import("Gestures.zig");
pub const Act = @import("acting.zig").Act;
pub const editing = @import("editing.zig");

test {
    _ = Input;
    _ = @import("fields.zig");
    _ = @import("selecting_text.zig");
    _ = @import("scrolling.zig");
    _ = @import("focus.zig");
    _ = @import("keys.zig");
    _ = @import("dismissing.zig");
    _ = Keymap;
    _ = Dragging;
    _ = Gestures;
    _ = editing;
}
