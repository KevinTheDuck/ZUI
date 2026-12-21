//! Raster images: decoded, and kept at the sizes they draw at.
const image_file = @import("image.zig");

pub const max_size = image_file.max_size;
pub const Level = image_file.Level;
pub const Image = image_file.Image;
pub const Source = image_file.Source;
pub const Entry = image_file.Entry;
pub const orientation = image_file.orientation;
pub const testdata = image_file.testdata;

test {
    _ = image_file;
}
