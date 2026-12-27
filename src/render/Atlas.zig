//! Atlas pages on the GPU. Inserts are staged and uploaded before the next frame draws. When
//! a kind runs out of pages, the least recently used page not drawn in the current frame and
//! not held by another window's last frame is cleared. An image too large for a page gets a
//! texture of its own, a solo page, which the least recently used gives way to in turn.

const std = @import("std");
const scene = @import("scene");
const ShelfPacker = @import("ShelfPacker.zig");
const Device = @import("root.zig").Device;

const Atlas = @This();
const Key = scene.Atlas.Key;
const Tile = scene.Atlas.Tile;
const Kind = scene.Atlas.Kind;
const Error = scene.Atlas.Error;

pub const page_size = 1024;
/// Offset alignment for atlas staging uploads: satisfies Vulkan texel-block/copy rules,
/// Metal sourceOffset alignment, and modern D3D12 while keeping rows tightly packed.
const staging_align: usize = 16;
const max_pages_per_kind = 8;
const max_solo = 8;
/// The most a solo page is on a side, which every GPU takes: an image's own size
/// and the border around it.
pub const max_solo_size = 4096;
const max_pages = max_pages_per_kind * @typeInfo(Kind).@"enum".field_names.len + max_solo;

/// A set of pages, one bit per page index.
pub const Pages = u32;
comptime {
    std.debug.assert(max_pages <= @bitSizeOf(Pages));
}

gpa: std.mem.Allocator,
device: *Device,
pages: std.ArrayList(Page) = .empty,
tiles: std.AutoHashMapUnmanaged(Key, Tile) = .empty,
uploads: std.ArrayList(Upload) = .empty,
staging: std.ArrayList(u8) = .empty,
frame: u64 = 2,
/// How many pages were given to other tiles: what drew from one may show those now.
given_up: u32 = 0,

const Page = struct {
    kind: Kind,
    texture: Device.Texture,
    packer: ShelfPacker,
    last_used: u64,
    /// Renderers whose last frame drew from this page.
    holds: u16 = 0,
    size: [2]u32 = .{ page_size, page_size },
    /// Holds one image too large for a shared page.
    solo: bool = false,
};

const Upload = struct { page: u32, x: u32, y: u32, w: u32, h: u32, offset: u32 };

const vtable: scene.Atlas.VTable = .{ .get = getFn, .insert = insertFn };

pub fn init(gpa: std.mem.Allocator, device: *Device) Atlas {
    return .{ .gpa = gpa, .device = device };
}

pub fn deinit(self: *Atlas) void {
    for (self.pages.items) |*page| {
        self.device.release(page.texture);
        page.packer.deinit(self.gpa);
    }
    self.pages.deinit(self.gpa);
    self.tiles.deinit(self.gpa);
    self.uploads.deinit(self.gpa);
    self.staging.deinit(self.gpa);
}

/// The interface handed to text and images. `self` must not move while it is in use.
pub fn interface(self: *Atlas) scene.Atlas {
    return .{ .ptr = self, .vtable = &vtable };
}

pub fn texture(self: *const Atlas, page: u32) Device.Texture {
    return self.pages.items[page].texture;
}

/// Holds `next`, the pages a renderer's new frame draws from, in place of `prev`, those its
/// last frame did: a held page is not cleared, as the renderer may draw its scene again.
pub fn hold(self: *Atlas, prev: Pages, next: Pages) void {
    for (self.pages.items, 0..) |*page, i| {
        const bit = @as(Pages, 1) << @intCast(i);
        if (next & bit != 0) page.holds += 1;
        if (prev & bit != 0) page.holds -= 1;
    }
}

/// Ends the frame whose scene was just drawn.
pub fn endFrame(self: *Atlas) void {
    self.frame += 1;
}

fn getFn(ptr: *anyopaque, key: Key) ?Tile {
    const self: *Atlas = @ptrCast(@alignCast(ptr));
    const tile = self.tiles.get(key) orelse return null;
    self.pages.items[tile.texture].last_used = self.frame;
    return tile;
}

fn insertFn(ptr: *anyopaque, key: Key, bitmap: scene.Atlas.Bitmap) Error!Tile {
    const self: *Atlas = @ptrCast(@alignCast(ptr));
    const w = bitmap.width;
    const h = bitmap.height;
    const pixels = bitmap.pixels;
    if (getFn(ptr, key)) |tile| return tile;
    const bpp: u32 = if (key.kind == .mono) 1 else 4;
    if (w > max_solo_size or h > max_solo_size) return error.AtlasFull;
    std.debug.assert(pixels.len == @as(usize, w) * h * bpp);
    // A cleared one-pixel border keeps linear filtering from reading neighbors or stale pixels.
    const pw = w + 2;
    const ph = h + 2;
    const spot = try self.place(key.kind, pw, ph);
    try self.uploads.ensureUnusedCapacity(self.gpa, 1);
    try self.tiles.ensureUnusedCapacity(self.gpa, 1);
    const aligned_start = std.mem.alignForward(usize, self.staging.items.len, staging_align);
    const pad = aligned_start - self.staging.items.len;
    const offset = std.math.cast(u32, aligned_start) orelse return error.AtlasFull;
    const chunk = try self.staging.addManyAsSlice(self.gpa, pad + @as(usize, pw) * ph * bpp);
    @memset(chunk, 0);
    const padded = chunk[pad..];
    for (0..h) |row| {
        const src = pixels[row * w * bpp ..][0 .. w * bpp];
        @memcpy(padded[((row + 1) * pw + 1) * bpp ..][0..src.len], src);
    }
    self.uploads.appendAssumeCapacity(.{ .page = spot.page, .x = spot.x, .y = spot.y, .w = pw, .h = ph, .offset = offset });
    const sw: f32 = @floatFromInt(self.pages.items[spot.page].size[0]);
    const sh: f32 = @floatFromInt(self.pages.items[spot.page].size[1]);
    const tile: Tile = .{
        .kind = key.kind,
        .texture = spot.page,
        .uv = .{ @as(f32, @floatFromInt(spot.x + 1)) / sw, @as(f32, @floatFromInt(spot.y + 1)) / sh, @as(f32, @floatFromInt(w)) / sw, @as(f32, @floatFromInt(h)) / sh },
        .size = .{ w, h },
        .origin = bitmap.origin,
    };
    self.tiles.putAssumeCapacity(key, tile);
    return tile;
}

const Spot = struct { page: u32, x: u32, y: u32 };

fn place(self: *Atlas, kind: Kind, w: u32, h: u32) Error!Spot {
    if (w > page_size or h > page_size) {
        if (kind == .mono or w > max_solo_size or h > max_solo_size) return error.AtlasFull;
        return self.placeSolo(kind, w, h);
    }
    var count: usize = 0;
    var i = self.pages.items.len;
    while (i > 0) {
        i -= 1;
        const page = &self.pages.items[i];
        if (page.kind != kind or page.solo) continue;
        count += 1;
        if (try page.packer.alloc(self.gpa, w, h)) |xy| return self.use(i, xy);
    }
    if (count < max_pages_per_kind) {
        const index = try self.addPage(kind);
        const xy = try self.pages.items[index].packer.alloc(self.gpa, w, h) orelse return error.AtlasFull;
        return self.use(index, xy);
    }
    var victim: ?usize = null;
    for (self.pages.items, 0..) |page, j| {
        if (page.kind != kind or page.solo or page.holds > 0 or page.last_used >= self.frame or self.uploading(j)) continue;
        if (victim == null or page.last_used < self.pages.items[victim.?].last_used) victim = j;
    }
    const v = victim orelse return error.AtlasFull;
    var it = self.tiles.iterator();
    while (it.next()) |entry| {
        if (entry.value_ptr.texture == v) self.tiles.removeByPtr(entry.key_ptr);
    }
    self.pages.items[v].packer.reset();
    self.given_up += 1;
    const xy = try self.pages.items[v].packer.alloc(self.gpa, w, h) orelse return error.AtlasFull;
    return self.use(v, xy);
}

/// A texture of its own for a `w` × `h` bitmap: a new one while there are fewer than
/// `max_solo`, else in place of the least recently used one nothing draws from.
fn placeSolo(self: *Atlas, kind: Kind, w: u32, h: u32) Error!Spot {
    var count: usize = 0;
    var victim: ?usize = null;
    for (self.pages.items, 0..) |page, j| {
        if (!page.solo) continue;
        count += 1;
        if (page.holds > 0 or page.last_used >= self.frame or self.uploading(j)) continue;
        if (victim == null or page.last_used < self.pages.items[victim.?].last_used) victim = j;
    }
    const replace = count >= max_solo;
    if (replace and victim == null) return error.AtlasFull;
    if (!replace) try self.pages.ensureUnusedCapacity(self.gpa, 1);
    // All that can fail before a page takes the texture: it is released once, by whoever has it.
    const tex = try self.newTexture(kind, w, h);
    errdefer self.device.release(tex);
    var packer: ShelfPacker = .init(w, h);
    errdefer packer.deinit(self.gpa);
    const xy = try packer.alloc(self.gpa, w, h) orelse return error.AtlasFull;
    const fresh: Page = .{ .kind = kind, .texture = tex, .packer = packer, .last_used = self.frame, .size = .{ w, h }, .solo = true };
    const index = if (!replace) blk: {
        self.pages.appendAssumeCapacity(fresh);
        break :blk self.pages.items.len - 1;
    } else blk: {
        const v = victim.?;
        var it = self.tiles.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.texture == v) self.tiles.removeByPtr(entry.key_ptr);
        }
        const page = &self.pages.items[v];
        self.given_up += 1;
        self.device.release(page.texture);
        page.packer.deinit(self.gpa);
        page.* = fresh;
        break :blk v;
    };
    return self.use(index, xy);
}

/// Whether bitmaps wait to be copied to page `j`: it is not to be given up before.
fn uploading(self: *const Atlas, j: usize) bool {
    for (self.uploads.items) |u| if (u.page == j) return true;
    return false;
}

fn use(self: *Atlas, page: usize, xy: [2]u32) Spot {
    self.pages.items[page].last_used = self.frame;
    return .{ .page = @intCast(page), .x = xy[0], .y = xy[1] };
}

fn newTexture(self: *Atlas, kind: Kind, w: u32, h: u32) Error!Device.Texture {
    return self.device.texture(if (kind == .mono) .mono else .poly, w, h) catch error.Upload;
}

fn addPage(self: *Atlas, kind: Kind) Error!usize {
    const tex = try self.newTexture(kind, page_size, page_size);
    errdefer self.device.release(tex);
    try self.pages.append(self.gpa, .{ .kind = kind, .texture = tex, .packer = .init(page_size, page_size), .last_used = self.frame });
    return self.pages.items.len - 1;
}

/// The frame `uploads` were copied in is with the GPU: tiles of one that never gets there go with
/// the next.
pub fn uploaded(self: *Atlas) void {
    self.uploads.clearRetainingCapacity();
    self.staging.clearRetainingCapacity();
}

test "oversized bitmaps are rejected before allocating GPU pages" {
    var atlas: Atlas = .init(std.testing.allocator, undefined);
    defer atlas.deinit();
    const pixels: [page_size - 1]u8 = @splat(255);
    try std.testing.expectError(error.AtlasFull, atlas.interface().insert(
        .{ .kind = .mono, .id = 1 },
        .{ .width = page_size - 1, .height = 1, .pixels = &pixels },
    ));
    const max = std.math.maxInt(u32);
    try std.testing.expectError(error.AtlasFull, atlas.interface().insert(.{ .kind = .poly, .id = 2 }, .{ .width = max, .height = max, .pixels = &.{} }));
    try std.testing.expectEqual(@as(usize, 0), atlas.pages.items.len);
}
