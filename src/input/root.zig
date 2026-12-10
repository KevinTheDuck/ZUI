pub const Input = @import("Input.zig");
pub const Keymap = @import("Keymap.zig");
pub const Keystroke = Keymap.Keystroke;

test {
    _ = Input;
    _ = Keymap;
}
