//! The texture atlas the renderer provides for sprites. Text and images rasterize on a miss:
//! `atlas.get(key) orelse try atlas.insert(key, w, h, pixels)`.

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
};

pub const Error = error{ OutOfMemory, AtlasFull, Upload };

pub const VTable = struct {
    get: *const fn (*anyopaque, Key) ?Tile,
    insert: *const fn (*anyopaque, Key, u32, u32, []const u8) Error!Tile,
};

pub fn get(self: Atlas, key: Key) ?Tile {
    return self.vtable.get(self.ptr, key);
}

pub fn insert(self: Atlas, key: Key, w: u32, h: u32, pixels: []const u8) Error!Tile {
    return self.vtable.insert(self.ptr, key, w, h, pixels);
}
