pub const Fonts = @import("Fonts.zig");
pub const Layout = @import("Layout.zig");
pub const Paragraphs = @import("Paragraphs.zig");
pub const Cache = @import("Cache.zig");
pub const Selection = @import("Selection.zig");
pub const Field = @import("Field.zig");
pub const Marks = @import("Marks.zig");
pub const casing = @import("casing.zig");
pub const boundaries = @import("boundaries.zig");

test {
    _ = Fonts;
    _ = @import("glyphs.zig");
    _ = Layout;
    _ = Paragraphs;
    _ = Cache;
    _ = Selection;
    _ = Field;
    _ = Marks;
    _ = casing;
    _ = @import("breaks.zig");
    _ = @import("bidi.zig");
    _ = boundaries;
    _ = @import("gamma.zig");
    _ = @import("system.zig");
    _ = @import("emoji.zig");
    // Platform-independent parts of the other systems' lookups.
    _ = @import("backend/directwrite/hardcoded.zig");
    _ = @import("backend/coretext/CoreText.zig");
}
