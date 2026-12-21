//! Tracy zones and frame marks, compiled away unless built with `-Dtracy=true`.
const zones_file = @import("zones.zig");

pub const enabled = zones_file.enabled;
pub const Zone = zones_file.Zone;
pub const zone = zones_file.zone;
pub const frame = zones_file.frame;
pub const message = zones_file.message;

test {
    _ = zones_file;
}
