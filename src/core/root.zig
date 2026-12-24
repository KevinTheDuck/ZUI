pub const Color = @import("Color.zig");
pub const png = @import("png.zig");
/// Characters of text that may not be valid.
pub const utf8 = @import("utf8.zig");
pub const event = @import("event.zig");
pub const environ = @import("environ.zig");
pub const Date = @import("Date.zig");
pub const Time = @import("Time.zig");
pub const DateTime = struct { date: Date, time: Time };
pub const Locale = @import("Locale.zig");
const slot_map = @import("SlotMap.zig");
pub const SlotMap = slot_map.SlotMap;
pub const Id = slot_map.Id;

test {
    _ = Color;
    _ = png;
    _ = event;
    _ = utf8;
    _ = environ;
    _ = Date;
    _ = Time;
    _ = Locale;
    _ = slot_map;
}
