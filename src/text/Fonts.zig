//! Font families loaded from memory or files, shaped with HarfBuzz and rasterized with FreeType
//! into the mono atlas. A font is one family at one weight; variable fonts get their `wght` axis
//! set. Characters a font lacks come from the fallback families, then from the system.

const std = @import("std");
const c = @import("fonts");
const Atlas = @import("scene").Atlas;
const gamma = @import("gamma.zig");
const system = @import("system.zig");

const Fonts = @This();

gpa: std.mem.Allocator,
library: c.FT_Library,
families: std.ArrayList(Family) = .empty,
fonts: std.ArrayList(Font) = .empty,
buffer: *c.hb_buffer_t,
gamma_tables: [gamma.levels]?[256]u8 = @splat(null),
/// Families tried in order for characters neither a family's fallbacks nor the system have.
last_resort: std.ArrayList(FamilyId) = .empty,
/// System families found by name and weight; null when not installed.
system_named: std.AutoHashMapUnmanaged(u64, ?FamilyId) = .empty,
/// Whether to ask the system for families and characters.
use_system: bool = true,
lookup: ?system.Lookup = null,
lookup_tried: bool = false,
/// The system family found per character, or null when none has it.
system_found: std.AutoHashMapUnmanaged(u21, ?FamilyId) = .empty,

pub const FamilyId = enum(u16) { _ };
pub const FontId = enum(u16) { _ };

pub const Error = error{ OutOfMemory, FontLoad, UnknownFamily };

/// A family to fall back to, like an entry after the first in a CSS `font-family` list.
pub const Fallback = union(enum) {
    family: FamilyId,
    /// An installed family by name, or a generic: `sans-serif`, `serif`, `monospace`, `system-ui`.
    system: []const u8,
};

const Family = struct {
    /// Owned.
    name: []const u8,
    data: []const u8,
    /// The face in a collection.
    index: u32,
    /// The file it was loaded from, owned; null for data the caller keeps.
    path: ?[]const u8,
    /// Tried in order for characters its fonts lack, before the system. Owned.
    fallbacks: []Fallback = &.{},
    blob: *c.hb_blob_t,
    face: *c.hb_face_t,
};

pub const Font = struct {
    family: FamilyId,
    weight: u16,
    ft: c.FT_Face,
    hb: *c.hb_font_t,
    /// Units per em, and vertical metrics in font units with descent positive.
    upem: f32,
    ascent: f32,
    descent: f32,
    line_gap: f32,
    /// The advance of a space, which a selected line break highlights.
    space: f32,
    /// The FreeType size last set, in 26.6 pixels.
    char_size: c.FT_F26Dot6 = 0,
};

/// One shaped glyph in font units.
pub const Shaped = struct {
    id: u32,
    /// Byte offset of the first character of its cluster.
    cluster: u32,
    advance: f32,
    /// The glyph's own advance before kerning, which hinting rounds.
    nominal: f32,
    offset: [2]f32,
};

pub fn init(gpa: std.mem.Allocator) Error!Fonts {
    var library: c.FT_Library = null;
    if (c.FT_Init_FreeType(&library) != 0) return error.FontLoad;
    errdefer _ = c.FT_Done_FreeType(library);
    const buffer = c.hb_buffer_create() orelse return error.OutOfMemory;
    return .{ .gpa = gpa, .library = library, .buffer = buffer };
}

pub fn deinit(self: *Fonts) void {
    for (self.fonts.items) |f| {
        c.hb_font_destroy(f.hb);
        _ = c.FT_Done_Face(f.ft);
    }
    for (self.families.items) |f| {
        c.hb_face_destroy(f.face);
        c.hb_blob_destroy(f.blob);
        self.gpa.free(f.name);
        if (f.path) |p| self.gpa.free(p);
        freeFallbacks(self.gpa, f.fallbacks);
    }
    if (self.lookup) |*l| l.close();
    self.system_found.deinit(self.gpa);
    self.system_named.deinit(self.gpa);
    self.last_resort.deinit(self.gpa);
    c.hb_buffer_destroy(self.buffer);
    _ = c.FT_Done_FreeType(self.library);
    self.fonts.deinit(self.gpa);
    self.families.deinit(self.gpa);
}

/// Registers a TrueType or OpenType font file kept alive by the caller, such as an `@embedFile`.
pub fn addFamily(self: *Fonts, name: []const u8, data: []const u8) Error!FamilyId {
    return self.addFamilyAt(name, data, 0);
}

/// Registers face `index` of a font collection (.ttc) kept alive by the caller.
pub fn addFamilyAt(self: *Fonts, name: []const u8, data: []const u8, index: u32) Error!FamilyId {
    const blob = c.hb_blob_create(data.ptr, @intCast(data.len), c.HB_MEMORY_MODE_READONLY, null, null) orelse return error.OutOfMemory;
    return self.addBlob(name, blob, index, null);
}

/// Registers face `index` of a font file, read once and kept until `deinit`.
pub fn addFamilyFile(self: *Fonts, name: []const u8, path: [:0]const u8, index: u32) Error!FamilyId {
    const blob = c.hb_blob_create_from_file_or_fail(path) orelse return error.FontLoad;
    return self.addBlob(name, blob, index, path);
}

fn addBlob(self: *Fonts, name: []const u8, blob: *c.hb_blob_t, index: u32, path: ?[]const u8) Error!FamilyId {
    errdefer c.hb_blob_destroy(blob);
    const face = c.hb_face_create(blob, index) orelse return error.OutOfMemory;
    errdefer c.hb_face_destroy(face);
    if (c.hb_face_get_glyph_count(face) == 0) return error.FontLoad;
    var len: c_uint = 0;
    const ptr = c.hb_blob_get_data(blob, &len);
    const owned_name = try self.gpa.dupe(u8, name);
    errdefer self.gpa.free(owned_name);
    const owned_path = if (path) |p| try self.gpa.dupe(u8, p) else null;
    errdefer if (owned_path) |p| self.gpa.free(p);
    try self.families.append(self.gpa, .{
        .name = owned_name,
        .data = @as([*]const u8, @ptrCast(ptr))[0..len],
        .index = index,
        .path = owned_path,
        .blob = blob,
        .face = face,
    });
    return @fromBackingInt(@intCast(self.families.items.len - 1));
}

/// Sets the families tried for characters `fam` lacks, in order, before the system's choice per
/// character. B2Course's `'Outfit', system-ui, sans-serif` is Outfit with
/// `&.{ .{ .system = "system-ui" }, .{ .system = "sans-serif" } }`.
pub fn setFallbacks(self: *Fonts, fam: FamilyId, list: []const Fallback) Error!void {
    const copy = try self.gpa.alloc(Fallback, list.len);
    var n: usize = 0;
    errdefer freeFallbacks(self.gpa, copy[0..n]);
    for (list) |fb| {
        copy[n] = switch (fb) {
            .family => fb,
            .system => |name| .{ .system = try self.gpa.dupe(u8, name) },
        };
        n += 1;
    }
    const f = &self.families.items[@backingInt(fam)];
    freeFallbacks(self.gpa, f.fallbacks);
    f.fallbacks = copy;
}

/// Adds a family to try after the system, such as the bundled Noto fonts, for systems without a
/// font lookup or without a font for a character.
pub fn addLastResort(self: *Fonts, fam: FamilyId) Error!void {
    try self.last_resort.append(self.gpa, fam);
}

fn freeFallbacks(gpa: std.mem.Allocator, list: []Fallback) void {
    for (list) |fb| switch (fb) {
        .family => {},
        .system => |name| gpa.free(name),
    };
    gpa.free(list);
}

/// Whether the font maps `cp` to a glyph.
pub fn has(self: *const Fonts, id: FontId, cp: u21) bool {
    var gid: c.hb_codepoint_t = 0;
    return c.hb_font_get_nominal_glyph(self.get(id).hb, cp, &gid) != 0;
}

/// A font at `id`'s weight for `cp`, which `id` lacks: from its family's fallbacks in order, then
/// the system, then the last-resort families; null when none has it.
pub fn fallback(self: *Fonts, id: FontId, cp: u21) Error!?FontId {
    const weight = self.get(id).weight;
    const fam_id = self.get(id).family;
    var i: usize = 0;
    while (i < self.families.items[@backingInt(fam_id)].fallbacks.len) : (i += 1) {
        const fb = self.families.items[@backingInt(fam_id)].fallbacks[i];
        const fam = switch (fb) {
            .family => |x| x,
            .system => |name| try self.namedSystemFamily(name, weight) orelse continue,
        };
        const f = try self.font(fam, weight);
        if (self.has(f, cp)) return f;
    }
    if (try self.systemFamily(cp)) |fam| {
        const f = try self.font(fam, weight);
        if (self.has(f, cp)) return f;
    }
    for (self.last_resort.items) |fam| {
        const f = try self.font(fam, weight);
        if (self.has(f, cp)) return f;
    }
    return null;
}

fn systemLookup(self: *Fonts) ?*system.Lookup {
    if (!self.use_system) return null;
    if (!self.lookup_tried) {
        self.lookup_tried = true;
        self.lookup = system.Lookup.open();
    }
    return if (self.lookup) |*l| l else null;
}

fn systemFamily(self: *Fonts, cp: u21) Error!?FamilyId {
    if (self.system_found.get(cp)) |found| return found;
    const lookup = self.systemLookup() orelse return null;
    const found = try self.loadMatch(try lookup.find(self.gpa, cp));
    try self.system_found.put(self.gpa, cp, found);
    return found;
}

fn namedSystemFamily(self: *Fonts, name: []const u8, weight: u16) Error!?FamilyId {
    var h = std.hash.Wyhash.init(weight);
    h.update(name);
    const key = h.final();
    if (self.system_named.get(key)) |found| return found;
    const lookup = self.systemLookup() orelse return null;
    const found = try self.loadMatch(try lookup.family(self.gpa, name, weight));
    try self.system_named.put(self.gpa, key, found);
    return found;
}

/// The family for a system font file, loaded once.
fn loadMatch(self: *Fonts, match: ?system.Match) Error!?FamilyId {
    const m = match orelse return null;
    defer {
        self.gpa.free(m.family);
        self.gpa.free(m.path);
    }
    for (self.families.items, 0..) |f, i| {
        if (f.index == m.index and f.path != null and std.mem.eql(u8, f.path.?, m.path)) return @fromBackingInt(@intCast(i));
    }
    return self.addFamilyFile(m.family, m.path, m.index) catch |err| switch (err) {
        error.FontLoad => null,
        else => |e| return e,
    };
}

pub fn family(self: *const Fonts, name: []const u8) ?FamilyId {
    for (self.families.items, 0..) |f, i| {
        if (std.ascii.eqlIgnoreCase(f.name, name)) return @fromBackingInt(@intCast(i));
    }
    return null;
}

/// The font for `family` at `weight` (100–900), created on first use.
pub fn font(self: *Fonts, fam: FamilyId, weight: u16) Error!FontId {
    for (self.fonts.items, 0..) |f, i| {
        if (f.family == fam and f.weight == weight) return @fromBackingInt(@intCast(i));
    }
    const data = self.families.items[@backingInt(fam)].data;
    var ft: c.FT_Face = null;
    const index = self.families.items[@backingInt(fam)].index;
    if (c.FT_New_Memory_Face(self.library, data.ptr, @intCast(data.len), @intCast(index), &ft) != 0) return error.FontLoad;
    errdefer _ = c.FT_Done_Face(ft);
    setWeight(self.library, ft, weight);

    const hb = c.hb_font_create(self.families.items[@backingInt(fam)].face) orelse return error.OutOfMemory;
    errdefer c.hb_font_destroy(hb);
    const variation: c.hb_variation_t = .{ .tag = tag("wght"), .value = @floatFromInt(weight) };
    c.hb_font_set_variations(hb, &variation, 1);
    var extents: c.hb_font_extents_t = undefined;
    _ = c.hb_font_get_h_extents(hb, &extents);
    var space_gid: c.hb_codepoint_t = 0;
    _ = c.hb_font_get_nominal_glyph(hb, ' ', &space_gid);

    try self.fonts.append(self.gpa, .{
        .family = fam,
        .weight = weight,
        .ft = ft,
        .hb = hb,
        .upem = @floatFromInt(c.hb_face_get_upem(self.families.items[@backingInt(fam)].face)),
        .ascent = @floatFromInt(extents.ascender),
        .descent = @floatFromInt(-extents.descender),
        .line_gap = @floatFromInt(extents.line_gap),
        .space = @floatFromInt(c.hb_font_get_glyph_h_advance(hb, space_gid)),
    });
    return @fromBackingInt(@intCast(self.fonts.items.len - 1));
}

pub fn get(self: *const Fonts, id: FontId) *const Font {
    return &self.fonts.items[@backingInt(id)];
}

fn setWeight(library: c.FT_Library, ft: c.FT_Face, weight: u16) void {
    var mm: [*c]c.FT_MM_Var = null;
    if (c.FT_Get_MM_Var(ft, &mm) != 0) return;
    defer _ = c.FT_Done_MM_Var(library, mm);
    var coords: [16]c.FT_Fixed = undefined;
    const n = @min(mm.*.num_axis, coords.len);
    for (0..n) |i| {
        const axis = mm.*.axis[i];
        coords[i] = if (axis.tag == tag("wght"))
            std.math.clamp(@as(c.FT_Fixed, weight) << 16, axis.minimum, axis.maximum)
        else
            axis.def;
    }
    _ = c.FT_Set_Var_Design_Coordinates(ft, n, &coords);
}

fn tag(comptime s: *const [4]u8) u32 {
    return @as(u32, s[0]) << 24 | @as(u32, s[1]) << 16 | @as(u32, s[2]) << 8 | s[3];
}

/// Shapes `text` as one left-to-right run, appending glyphs in font units to `out`.
pub fn shape(self: *Fonts, id: FontId, text: []const u8, out: *std.ArrayList(Shaped)) Error!void {
    const f = self.get(id);
    const buf = self.buffer;
    c.hb_buffer_clear_contents(buf);
    c.hb_buffer_add_utf8(buf, text.ptr, @intCast(text.len), 0, @intCast(text.len));
    c.hb_buffer_guess_segment_properties(buf);
    c.hb_buffer_set_direction(buf, c.HB_DIRECTION_LTR);
    c.hb_shape(f.hb, buf, null, 0);
    var n: c_uint = 0;
    const infos = c.hb_buffer_get_glyph_infos(buf, &n);
    const positions = c.hb_buffer_get_glyph_positions(buf, &n);
    try out.ensureUnusedCapacity(self.gpa, n);
    for (infos[0..n], positions[0..n]) |info, pos| {
        out.appendAssumeCapacity(.{
            .id = info.codepoint,
            .cluster = info.cluster,
            .advance = @floatFromInt(pos.x_advance),
            .nominal = @floatFromInt(c.hb_font_get_glyph_h_advance(f.hb, info.codepoint)),
            .offset = .{ @floatFromInt(pos.x_offset), @floatFromInt(-pos.y_offset) },
        });
    }
}

const load_no_bitmap = 1 << 3;
const load_target_light = 1 << 16;

/// Subpixel positions per pixel for unhinted glyphs.
pub const subpixel_steps = 4;

/// The coverage of glyph `id` at `px` device pixels per em, shifted right by `sub` quarters of a
/// pixel, from the atlas or rasterized into it. Null for glyphs with no pixels, such as spaces.
/// Outlines get FreeType's light hinting, which only snaps vertically, as fontconfig's
/// `hintslight` makes Chromium do. Coverage is corrected for text of luminance level `lum`.
pub fn glyph(self: *Fonts, atlas: Atlas, id: FontId, gid: u32, px: f32, sub: u8, lum: u8) Error!?Atlas.Tile {
    var h = std.hash.Wyhash.init(0x6c79);
    h.update(std.mem.asBytes(&[_]u32{ @backingInt(id), gid, @bitCast(px), sub, lum }));
    const key: Atlas.Key = .{ .kind = .mono, .id = h.final() };
    if (atlas.get(key)) |tile| return tile;

    const f = &self.fonts.items[@backingInt(id)];
    const size: c.FT_F26Dot6 = @intFromFloat(@round(px * 64));
    if (f.char_size != size) {
        if (c.FT_Set_Char_Size(f.ft, 0, size, 72, 72) != 0) return error.FontLoad;
        f.char_size = size;
    }
    const flags: i32 = load_no_bitmap | load_target_light;
    if (c.FT_Load_Glyph(f.ft, gid, flags) != 0) return null;
    const slot = f.ft.*.glyph;
    if (slot.*.format != c.FT_GLYPH_FORMAT_OUTLINE) return null;
    if (sub != 0) c.FT_Outline_Translate(&slot.*.outline, @as(c.FT_Pos, sub) * (64 / subpixel_steps), 0);
    if (c.FT_Render_Glyph(slot, c.FT_RENDER_MODE_NORMAL) != 0) return null;
    const bm = slot.*.bitmap;
    if (bm.width == 0 or bm.rows == 0) return null;
    const pixels = try self.gpa.alloc(u8, bm.width * bm.rows);
    defer self.gpa.free(pixels);
    if (self.gamma_tables[lum] == null) self.gamma_tables[lum] = gamma.table(lum);
    const correct = &self.gamma_tables[lum].?;
    for (0..bm.rows) |row| {
        // The smooth renderer writes rows top-down, so the pitch is positive.
        const src: [*]const u8 = @ptrCast(bm.buffer + row * @as(usize, @intCast(bm.pitch)));
        for (pixels[row * bm.width ..][0..bm.width], src[0..bm.width]) |*d, v| d.* = correct[v];
    }
    return atlas.insert(key, .{
        .width = bm.width,
        .height = bm.rows,
        .pixels = pixels,
        .origin = .{ slot.*.bitmap_left, -slot.*.bitmap_top },
    }) catch |err| switch (err) {
        error.AtlasFull => null,
        error.OutOfMemory => error.OutOfMemory,
        error.Upload => error.FontLoad,
    };
}

test "a variable font shapes and gets heavier with weight" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const outfit = try fonts.addFamily("Outfit", @import("bundled_fonts").outfit);
    const regular = try fonts.font(outfit, 400);
    const bold = try fonts.font(outfit, 700);
    var a: std.ArrayList(Shaped) = .empty;
    defer a.deinit(gpa);
    var b: std.ArrayList(Shaped) = .empty;
    defer b.deinit(gpa);
    try fonts.shape(regular, "Hello", &a);
    try fonts.shape(bold, "Hello", &b);
    try std.testing.expectEqual(@as(usize, 5), a.items.len);
    var wa: f32 = 0;
    var wb: f32 = 0;
    for (a.items, b.items) |x, y| {
        try std.testing.expect(x.id != 0);
        wa += x.advance;
        wb += y.advance;
    }
    try std.testing.expect(wb > wa);
}
