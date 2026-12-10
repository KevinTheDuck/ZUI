pub const Color = @import("Color.zig");
pub const png = @import("png.zig");
pub const event = @import("event.zig");
const slot_map = @import("SlotMap.zig");
pub const SlotMap = slot_map.SlotMap;
pub const Id = slot_map.Id;

test {
    _ = Color;
    _ = png;
    _ = event;
    _ = slot_map;
}
