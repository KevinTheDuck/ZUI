pub const Input = @import("Input.zig");
pub const Keymap = @import("Keymap.zig");
pub const Keystroke = Keymap.Keystroke;
pub const Dragging = @import("Dragging.zig");
pub const Gestures = @import("Gestures.zig");
pub const Act = @import("acting.zig").Act;
pub const editing = @import("editing.zig");

test {
    _ = Input;
    _ = Keymap;
    _ = Dragging;
    _ = Gestures;
    _ = editing;
}
