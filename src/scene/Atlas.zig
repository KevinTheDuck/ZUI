//! The texture atlas the renderer provides for sprites. Text and images rasterize on a miss:
//! `atlas.get(key) orelse try atlas.insert(key, bitmap)`.

const Atlas = @This();

ptr: *anyopaque,
vtable: *const VTable,

pub const Kind = enum(u8) {
    /// One byte of coverage per pixel: glyphs, icons.
    mono,
    /// Premultiplied RGBA8: images, color emoji.
    poly,
};

pub const Key = struct {
    kind: Kind,
    id: u64,
};

pub const Tile = struct {
    kind: Kind,
    texture: u32,
    /// Normalized x, y, w, h in the texture.
    uv: [4]f32,
    size: [2]u32,
    /// Where the bitmap's top-left sits relative to what it was drawn for, in its pixels.
    origin: [2]i32,
};

pub const Bitmap = struct {
    width: u32,
    height: u32,
    pixels: []const u8,
    origin: [2]i32 = .{ 0, 0 },
};

pub const Error = error{ OutOfMemory, AtlasFull, Upload };

pub const VTable = struct {
    get: *const fn (*anyopaque, Key) ?Tile,
    insert: *const fn (*anyopaque, Key, Bitmap) Error!Tile,
};

pub fn get(self: Atlas, key: Key) ?Tile {
    return self.vtable.get(self.ptr, key);
}

pub fn insert(self: Atlas, key: Key, bitmap: Bitmap) Error!Tile {
    return self.vtable.insert(self.ptr, key, bitmap);
}
