//! Font families loaded from memory or files, shaped with HarfBuzz and rasterized with FreeType
//! into the mono atlas. A font is one family at one weight; variable fonts get their `wght` axis
//! set, and bold a family cannot reach is synthesized as Chromium does, by stroking outlines.
//! Characters a font lacks come from the fallback families, then from the system.

const std = @import("std");
const builtin = @import("builtin");
const c = @import("fonts");
const Atlas = @import("scene").Atlas;
const gamma = @import("gamma.zig");
const Color = @import("core").Color;
const png = @import("core").png;
const environ = @import("core").environ;
const system = @import("system.zig");
/// What draws characters no font has: the browser, on a page.
const Drawn = if (builtin.os.tag == .wasi) @import("backend/web/Drawn.zig") else struct {};
const has_drawn = builtin.os.tag == .wasi;
const unicode_data = @import("unicode_data.zig");

const Fonts = @This();

gpa: std.mem.Allocator,
library: c.FT_Library,
families: std.ArrayList(Family) = .empty,
fonts: std.ArrayList(Font) = .empty,
buffer: *c.hb_buffer_t,
gamma_tables: [gamma.levels]?[256]u8 = @splat(null),
/// The luminance levels of colors text was lately drawn in.
text_levels: [16]TextLevel = @splat(.{}),
/// Glyphs with no pixels, such as spaces, by atlas key: the atlas keeps nothing for them, and
/// without this each would load and render again every frame it is drawn.
blank: std.AutoHashMapUnmanaged(u64, void) = .empty,
/// Families tried in order for characters neither a family's fallbacks nor the system have.
last_resort: std.ArrayList(FamilyId) = .empty,
/// System families found by name and weight; null when not installed.
system_named: std.AutoHashMapUnmanaged(u64, ?FamilyId) = .empty,
/// The font each family has for a weight and slant.
styled: std.AutoHashMapUnmanaged(Styled, FontId) = .empty,
/// Whether to ask the system for families and characters.
use_system: bool = true,
lookup: ?system.Lookup = null,
lookup_tried: bool = false,
/// Opening `lookup` from `openSystemSoon`, joined when first needed.
opening: ?std.Thread = null,
/// The generic families that thread matched and probed, until asked for.
prepared: [prepare_names.len * prepare_weights.len]?Prepared = @splat(null),
/// The system family found per character, `system.Kind` and weight, or null when none has it.
system_found: std.AutoHashMapUnmanaged(u64, ?FamilyId) = .empty,
/// Tried first for emoji, before the system's color emoji font.
emoji_family: ?FamilyId = null,
drawn: Drawn = .{},
drawn_family: ?FamilyId = null,
/// Paints COLRv1 glyphs, made on first use.
painter: ?*c.hb_raster_paint_t = null,

pub const FamilyId = enum(u16) { _ };
pub const FontId = enum(u16) { _ };
pub const Slant = enum(u2) { normal, italic, oblique };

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
    /// What the system was asked for to find it, for its other faces, owned; null for a font the
    /// app registered.
    asked: ?[]const u8 = null,
    /// File bytes owned by `Fonts` when loaded via `addFamilyOwnedMemory`; null for caller-owned or mmapped data.
    owned_data: ?[]u8 = null,
    /// Tried in order for characters its fonts lack, before the system. Owned.
    fallbacks: []Fallback = &.{},
    blob: *c.hb_blob_t,
    face: *c.hb_face_t,
    /// The face's own weight, and the range of its `wght` axis if it is variable.
    weight: u16,
    wght: ?[2]f32,
    is_italic: bool = false,
    ital: ?[2]f32 = null,
    slnt: ?[2]f32 = null,

    /// The weight the face reaches when asked for `weight`.
    fn reach(f: Family, weight: u16) f32 {
        const w: f32 = @floatFromInt(weight);
        return if (f.wght) |r| std.math.clamp(w, r[0], r[1]) else @floatFromInt(f.weight);
    }

    /// Whether its glyphs slant, or can by an axis.
    fn slants(f: Family) bool {
        return f.is_italic or f.ital != null or f.slnt != null;
    }
};

/// The weight from which CSS counts text as bold, and Chromium synthesizes bold.
const bold_threshold = 600;

/// The width of Skia's fake bold stroke at `px` device pixels: a 24th of the size up to 9 px, a
/// 32nd from 36 px, interpolated in between.
fn boldStroke(px: f32) f32 {
    const t = std.math.clamp((px - 9) / (36 - 9), 0, 1);
    return px * std.math.lerp(1.0 / 24.0, 1.0 / 32.0, t);
}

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
    /// Color glyphs: bitmaps (CBDT, sbix) or layers (COLR) drawn into the color atlas.
    color: bool,
    slant: Slant = .normal,
    /// Synthetic bold: outlines are stroked and filled, as Skia does for fonts Fontations loads.
    embolden: bool = false,
    /// Synthetic oblique: outlines are sheared horizontally for faces without italic/slant axes.
    oblique: bool = false,
    /// The page draws its glyphs: there is no face.
    drawn: bool = false,
    /// Which ASCII characters it has, bit `cp` for `cp`, so most text asks no further.
    ascii: u128 = 0,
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
    self.finishOpening();
    for (self.fonts.items) |f| {
        c.hb_font_destroy(f.hb);
        _ = c.FT_Done_Face(f.ft);
    }
    for (self.families.items) |f| {
        c.hb_face_destroy(f.face);
        c.hb_blob_destroy(f.blob);
        if (f.owned_data) |d| self.gpa.free(d);
        self.gpa.free(f.name);
        if (f.path) |p| self.gpa.free(p);
        if (f.asked) |a| self.gpa.free(a);
        freeFallbacks(self.gpa, f.fallbacks);
    }
    for (&self.prepared) |*slot| if (slot.*) |p| {
        p.probe.deinit();
        p.match.deinit(self.gpa);
    };
    if (self.lookup) |*l| l.close();
    if (self.painter) |p| c.hb_raster_paint_destroy(p);
    if (has_drawn) self.drawn.deinit(self.gpa);
    self.blank.deinit(self.gpa);
    self.system_found.deinit(self.gpa);
    self.system_named.deinit(self.gpa);
    self.styled.deinit(self.gpa);
    self.last_resort.deinit(self.gpa);
    c.hb_buffer_destroy(self.buffer);
    _ = c.FT_Done_FreeType(self.library);
    self.fonts.deinit(self.gpa);
    self.families.deinit(self.gpa);
}

/// Registers a TrueType or OpenType font file kept alive by the caller, such as an `@embedFile`.
/// Files of one family, its bold and its italic, are registered under one name: text takes the
/// face nearest its weight and slant.
pub fn addFamily(self: *Fonts, name: []const u8, data: []const u8) Error!FamilyId {
    return self.addFamilyAt(name, data, 0);
}

/// Registers face `index` of a font collection (.ttc) kept alive by the caller.
pub fn addFamilyAt(self: *Fonts, name: []const u8, data: []const u8, index: u32) Error!FamilyId {
    const blob = c.hb_blob_create(data.ptr, @intCast(data.len), c.HB_MEMORY_MODE_READONLY, null, null) orelse return error.OutOfMemory;
    return self.addBlob(name, blob, index, null, null);
}

/// Registers face `index` from a caller-allocated byte buffer, taking ownership on success.
pub fn addFamilyOwnedMemory(self: *Fonts, name: []const u8, data: []u8, index: u32, path: ?[]const u8) Error!FamilyId {
    const blob = c.hb_blob_create(data.ptr, @intCast(data.len), c.HB_MEMORY_MODE_READONLY, null, null) orelse return error.OutOfMemory;
    return self.addBlob(name, blob, index, path, data);
}

/// Registers face `index` of a font file, read once and kept until `deinit`.
pub fn addFamilyFile(self: *Fonts, name: []const u8, path: [:0]const u8, index: u32) Error!FamilyId {
    const blob = c.hb_blob_create_from_file_or_fail(path) orelse return error.FontLoad;
    return self.addBlob(name, blob, index, path, null);
}

fn addBlob(self: *Fonts, name: []const u8, blob: *c.hb_blob_t, index: u32, path: ?[]const u8, owned_data: ?[]u8) Error!FamilyId {
    const probe = try Probe.of(blob, index);
    errdefer probe.deinit();
    return self.addProbe(name, probe, index, path, owned_data);
}

/// What registering a face needs from HarfBuzz, worked out apart from `Fonts`, so on any thread.
const Probe = struct {
    blob: *c.hb_blob_t,
    face: *c.hb_face_t,
    weight: u16,
    wght: ?[2]f32,
    is_italic: bool,
    ital: ?[2]f32,
    slnt: ?[2]f32,

    /// Takes `blob`, which it destroys on failure.
    fn of(blob: *c.hb_blob_t, index: u32) error{ OutOfMemory, FontLoad }!Probe {
        errdefer c.hb_blob_destroy(blob);
        const face = c.hb_face_create(blob, index) orelse return error.OutOfMemory;
        errdefer c.hb_face_destroy(face);
        if (c.hb_face_get_glyph_count(face) == 0) return error.FontLoad;
        const hb = c.hb_font_create(face) orelse return error.OutOfMemory;
        defer c.hb_font_destroy(hb);
        var axis: c.hb_ot_var_axis_info_t = undefined;
        const variable = c.hb_ot_var_find_axis_info(face, tag("wght"), &axis) != 0;
        var ital_axis: c.hb_ot_var_axis_info_t = undefined;
        const has_ital = c.hb_ot_var_find_axis_info(face, tag("ital"), &ital_axis) != 0;
        var slnt_axis: c.hb_ot_var_axis_info_t = undefined;
        const has_slnt = c.hb_ot_var_find_axis_info(face, tag("slnt"), &slnt_axis) != 0;
        return .{
            .blob = blob,
            .face = face,
            .weight = @intFromFloat(std.math.clamp(c.hb_style_get_value(hb, c.HB_STYLE_TAG_WEIGHT), 1, 1000)),
            .wght = if (variable) .{ axis.min_value, axis.max_value } else null,
            .is_italic = c.hb_style_get_value(hb, c.HB_STYLE_TAG_ITALIC) >= 0.5 or
                c.hb_style_get_value(hb, c.HB_STYLE_TAG_SLANT_ANGLE) != 0,
            .ital = if (has_ital) .{ ital_axis.min_value, ital_axis.max_value } else null,
            .slnt = if (has_slnt) .{ slnt_axis.min_value, slnt_axis.max_value } else null,
        };
    }

    fn deinit(p: Probe) void {
        c.hb_face_destroy(p.face);
        c.hb_blob_destroy(p.blob);
    }
};

/// Registers the face `p` probed; it is the family's from then on, and left alone on failure.
fn addProbe(self: *Fonts, name: []const u8, p: Probe, index: u32, path: ?[]const u8, owned_data: ?[]u8) Error!FamilyId {
    var len: c_uint = 0;
    const ptr = c.hb_blob_get_data(p.blob, &len);
    const owned_name = try self.gpa.dupe(u8, name);
    errdefer self.gpa.free(owned_name);
    const owned_path = if (path) |q| try self.gpa.dupe(u8, q) else null;
    errdefer if (owned_path) |q| self.gpa.free(q);
    try self.families.append(self.gpa, .{
        .name = owned_name,
        .data = @as([*]const u8, @ptrCast(ptr))[0..len],
        .index = index,
        .path = owned_path,
        .owned_data = owned_data,
        .blob = p.blob,
        .face = p.face,
        .weight = p.weight,
        .wght = p.wght,
        .is_italic = p.is_italic,
        .ital = p.ital,
        .slnt = p.slnt,
    });
    self.styled.clearRetainingCapacity();
    return @fromBackingInt(@intCast(self.families.items.len - 1));
}

/// Sets the families tried for characters `fam` lacks, in order, before the system's choice per
/// character. CSS's `'Outfit', system-ui, sans-serif` is Outfit with
/// `&.{ .{ .system = "system-ui" }, .{ .system = "sans-serif" } }`.
pub fn setFallbacks(self: *Fonts, fam: FamilyId, list: []const Fallback) Error!void {
    const copy = try self.gpa.alloc(Fallback, list.len);
    var n: usize = 0;
    errdefer {
        for (copy[0..n]) |fb| switch (fb) {
            .family => {},
            .system => |name| self.gpa.free(name),
        };
        self.gpa.free(copy);
    }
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
    const f = self.get(id);
    if (cp < 128) return f.ascii >> @intCast(cp) & 1 != 0;
    if (has_drawn and f.drawn) return !f.color and Drawn.has(cp);
    var gid: c.hb_codepoint_t = 0;
    return c.hb_font_get_nominal_glyph(f.hb, cp, &gid) != 0;
}

/// The system fonts found for one run of text, in order. Blink asks the system only for the first
/// character no font has yet, and tries each font it found on all the characters still missing.
pub const Found = struct {
    fonts: [16]FontId = undefined,
    len: u8 = 0,
};

/// A font at `id`'s weight for `cp`, which `id` lacks: from its family's fallbacks in order, then
/// the system fonts already `found` for the run, then the system, then the last-resort families;
/// null when none has it.
pub fn fallback(self: *Fonts, id: FontId, cp: u21, found: *Found) Error!?FontId {
    const weight = self.get(id).weight;
    const fam_id = self.get(id).family;
    var i: usize = 0;
    while (i < self.families.items[@backingInt(fam_id)].fallbacks.len) : (i += 1) {
        const fb = self.families.items[@backingInt(fam_id)].fallbacks[i];
        const f = switch (fb) {
            .family => |fam| try self.font(fam, weight),
            .system => |name| blk: {
                const fam = try self.namedSystemFamily(name, weight) orelse continue;
                // Chromium fakes bold for an installed face more than 200 lighter than asked.
                const face = self.families.items[@backingInt(fam)].reach(weight);
                break :blk try self.fontWith(fam, weight, .normal, @as(f32, @floatFromInt(weight)) > face + 200, false);
            },
        };
        if (self.has(f, cp)) return f;
    }
    for (found.fonts[0..found.len]) |f| {
        if (self.has(f, cp)) return f;
    }
    const kind: system.Kind = if (unicode_data.in(&unicode_data.emoji, cp)) .emoji_text else .text;
    const sys = try self.systemFamily(cp, kind, weight);
    if (sys) |fam| {
        if (try self.systemFallback(fam, weight, cp)) |f| {
            if (found.len < found.fonts.len) {
                found.fonts[found.len] = f;
                found.len += 1;
            }
            return f;
        }
    }
    for (self.last_resort.items) |fam| {
        const f = try self.font(fam, weight);
        if (self.has(f, cp)) return f;
    }
    return if (has_drawn and Drawn.has(cp)) self.drawnFont(weight, false) else null;
}

/// The font whose glyphs the page draws, at `weight`; null where nothing draws them.
fn drawnFont(self: *Fonts, weight: u16, color: bool) Error!?FontId {
    const how: Drawn.How = .{ .weight = weight, .color = color };
    for (self.fonts.items, 0..) |f, i| if (f.drawn and f.weight == weight and f.color == color) return @fromBackingInt(@intCast(i));
    _, const ascent, const descent = Drawn.measure("\u{56fd}", how) orelse return null;
    const fam = self.drawn_family orelse fam: {
        // Nothing asks more of these than to be there.
        const name = try self.gpa.dupe(u8, "");
        errdefer self.gpa.free(name);
        try self.families.append(self.gpa, .{
            .name = name,
            .data = "",
            .index = 0,
            .path = null,
            .asked = try self.gpa.dupe(u8, ""),
            .blob = c.hb_blob_get_empty().?,
            .face = c.hb_face_get_empty().?,
            .weight = 400,
            .wght = null,
        });
        break :fam @as(FamilyId, @fromBackingInt(@intCast(self.families.items.len - 1)));
    };
    self.drawn_family = fam;
    try self.fonts.append(self.gpa, .{
        .family = fam,
        .weight = weight,
        .ft = null,
        .hb = c.hb_font_get_empty().?,
        .upem = Drawn.upem,
        .ascent = ascent,
        .descent = descent,
        .line_gap = 0,
        .space = 0,
        .color = color,
        .drawn = true,
    });
    return @fromBackingInt(@intCast(self.fonts.items.len - 1));
}

fn howDrawn(f: *const Font) Drawn.How {
    return .{ .weight = f.weight, .italic = f.slant != .normal, .color = f.color };
}

/// The system's pick for `cp` at `weight`. fontconfig picks per character without regard to
/// weight, so mostly a regular face, which Chromium makes bold synthetically for bold text.
fn systemFallback(self: *Fonts, fam: FamilyId, weight: u16, cp: u21) Error!?FontId {
    // fontconfig's FC_WEIGHT_BOLD, which Chromium counts a fallback face bold from.
    const bold = self.families.items[@backingInt(fam)].weight >= 700;
    const f = try self.fontWith(fam, weight, .normal, weight >= bold_threshold and !bold, false);
    return if (self.has(f, cp)) f else null;
}

/// Sets the family emoji are drawn with before the system's, such as a bundled color font.
pub fn setEmojiFamily(self: *Fonts, fam: FamilyId) void {
    self.emoji_family = fam;
}

/// The color emoji font for an emoji sequence starting with `cp` in text of font `id`: the emoji
/// family, else the system's choice for the emoji script; null when none has it.
pub fn emojiFont(self: *Fonts, id: FontId, cp: u21) Error!?FontId {
    const weight = self.get(id).weight;
    if (self.emoji_family) |fam| {
        const f = try self.font(fam, weight);
        if (self.has(f, cp)) return f;
    }
    const fam = try self.systemFamily(cp, .emoji, weight) orelse return if (has_drawn) self.drawnFont(weight, true) else null;
    const f = try self.font(fam, weight);
    return if (self.has(f, cp)) f else null;
}

/// Joins the background system-font startup thread if running.
pub fn finishOpening(self: *Fonts) void {
    if (builtin.single_threaded) return;
    if (self.opening) |t| {
        t.join();
        self.opening = null;
    }
}

/// Starts opening the system's font lookup on a thread, as setting it up (fontconfig loads its
/// configuration and font list) takes longer than a frame: the first text to need a system font
/// then finds it ready. `self` must not move until then. Without threads it opens when first needed.
pub fn openSystemSoon(self: *Fonts) void {
    if (builtin.single_threaded) return;
    if (!self.use_system or self.lookup_tried or self.opening != null) return;
    self.lookup_tried = true;
    self.opening = std.Thread.spawn(.{}, openInto, .{ self.gpa, &self.lookup, &self.prepared }) catch blk: {
        self.lookup_tried = false;
        break :blk null;
    };
}

/// The generic families prepared ahead, at the weights text is mostly set in: matching one
/// and reading its face takes the system several milliseconds the first time.
const prepare_names = [_][]const u8{ "sans-serif", "serif", "monospace", "system-ui" };
const prepare_weights = [_]u16{ 400, 700 };

const Prepared = struct {
    match: system.Match,
    probe: Probe,
    index: u32,
};

fn openInto(gpa: std.mem.Allocator, out: *?system.Lookup, prepared: *[prepare_names.len * prepare_weights.len]?Prepared) void {
    // The system reads the environment as it opens and as it first matches a family, and keeps
    // what it read: the rest leaves the GPU device, which changes it, free to start.
    var locked = true;
    environ.lock();
    defer if (locked) environ.unlock();
    out.* = system.Lookup.open();
    const lookup = if (out.*) |*l| l else return;
    for (prepare_names, 0..) |name, i| for (prepare_weights, 0..) |w, j| {
        const found = lookup.family(gpa, name, w, false) catch null;
        if (locked) {
            environ.unlock();
            locked = false;
        }
        const m = found orelse continue;
        // A face the system names but does not number is found on the main thread, which has
        // FreeType.
        if (m.postscript != null) {
            m.deinit(gpa);
            continue;
        }
        const blob = if (m.data) |d|
            c.hb_blob_create(d.ptr, @intCast(d.len), c.HB_MEMORY_MODE_READONLY, null, null)
        else
            c.hb_blob_create_from_file_or_fail(m.path);
        const probe = Probe.of(blob orelse {
            m.deinit(gpa);
            continue;
        }, m.index) catch {
            m.deinit(gpa);
            continue;
        };
        prepared[i * prepare_weights.len + j] = .{ .match = m, .probe = probe, .index = m.index };
    };
}

/// The family `name` at `weight` the startup thread prepared, registered now.
fn takePrepared(self: *Fonts, name: []const u8, weight: u16) Error!?FamilyId {
    const i = for (prepare_names, 0..) |n, k| {
        if (std.ascii.eqlIgnoreCase(n, name)) break k;
    } else return null;
    const j = std.mem.indexOfScalar(u16, &prepare_weights, weight) orelse return null;
    const slot = &self.prepared[i * prepare_weights.len + j];
    var p = slot.* orelse return null;
    slot.* = null;
    defer p.match.deinit(self.gpa);
    for (self.families.items, 0..) |f, k| {
        if (f.index == p.index and f.path != null and std.mem.eql(u8, f.path.?, p.match.path)) {
            p.probe.deinit();
            return @fromBackingInt(@intCast(k));
        }
    }
    const owned = p.match.data;
    const fam = self.addProbe(p.match.family, p.probe, p.index, p.match.path, owned) catch |err| {
        p.probe.deinit();
        return err;
    };
    p.match.data = null;
    return try self.fromSystem(fam, name);
}

fn systemLookup(self: *Fonts) ?*system.Lookup {
    if (!self.use_system) return null;
    self.finishOpening();
    if (!self.lookup_tried) {
        self.lookup_tried = true;
        self.lookup = system.Lookup.open();
    }
    return if (self.lookup) |*l| l else null;
}

fn systemFamily(self: *Fonts, cp: u21, kind: system.Kind, weight: u16) Error!?FamilyId {
    const key = @as(u64, cp) | @as(u64, @backingInt(kind)) << 21 | @as(u64, weight) << 23;
    if (self.system_found.get(key)) |found| return found;
    const lookup = self.systemLookup() orelse return null;
    const found = try self.loadMatch(try lookup.find(self.gpa, cp, kind, weight), null);
    try self.system_found.put(self.gpa, key, found);
    return found;
}

fn namedSystemFamily(self: *Fonts, name: []const u8, weight: u16) Error!?FamilyId {
    return self.systemFace(name, weight, false);
}

/// The installed face of family `name` nearest `weight` and slant.
fn systemFace(self: *Fonts, name: []const u8, weight: u16, italic: bool) Error!?FamilyId {
    var h = std.hash.Wyhash.init(weight | @as(u64, @intFromBool(italic)) << 16);
    h.update(name);
    const key = h.final();
    if (self.system_named.get(key)) |found| return found;
    const lookup = self.systemLookup() orelse return null;
    const ready = if (italic) null else try self.takePrepared(name, weight);
    const found = ready orelse try self.loadMatch(try lookup.family(self.gpa, name, weight, italic), name);
    try self.system_named.put(self.gpa, key, found);
    return found;
}

/// Notes that the system gave `fam` for `asked`, unless something did before.
fn fromSystem(self: *Fonts, fam: FamilyId, asked: []const u8) Error!FamilyId {
    const f = &self.families.items[@backingInt(fam)];
    if (f.asked == null) f.asked = try self.gpa.dupe(u8, asked);
    return fam;
}

/// The family for a system font file, loaded once: found for `asked`, or else for a character.
fn loadMatch(self: *Fonts, match: ?system.Match, asked: ?[]const u8) Error!?FamilyId {
    var m = match orelse return null;
    defer m.deinit(self.gpa);
    const index = if (m.postscript) |ps|
        (if (m.data) |d| self.faceNamedMemory(d, ps) else self.faceNamed(m.path, ps)) orelse m.index
    else
        m.index;
    for (self.families.items, 0..) |f, i| {
        if (f.index == index and f.path != null and std.mem.eql(u8, f.path.?, m.path)) return @fromBackingInt(@intCast(i));
    }
    if (m.data) |data| {
        const fam = self.addFamilyOwnedMemory(m.family, data, index, m.path) catch |err| switch (err) {
            error.FontLoad => return null,
            else => |e| return e,
        };
        m.data = null;
        return try self.fromSystem(fam, asked orelse m.family);
    }
    const fam = self.addFamilyFile(m.family, m.path, index) catch |err| switch (err) {
        error.FontLoad => return null,
        else => |e| return e,
    };
    return try self.fromSystem(fam, asked orelse m.family);
}

/// The face of the font file at `path` with PostScript name `ps`, for collections the system
/// names faces in but does not number.
fn faceNamed(self: *Fonts, path: [:0]const u8, ps: []const u8) ?u32 {
    var faces: c.FT_Long = 1;
    var i: c.FT_Long = 0;
    while (i < faces) : (i += 1) {
        var face: c.FT_Face = null;
        if (c.FT_New_Face(self.library, path.ptr, i, &face) != 0) return null;
        defer _ = c.FT_Done_Face(face);
        faces = face.*.num_faces;
        const name = c.FT_Get_Postscript_Name(face) orelse continue;
        if (std.mem.eql(u8, std.mem.span(name), ps)) return @intCast(i);
    }
    return null;
}

fn faceNamedMemory(self: *Fonts, data: []const u8, ps: []const u8) ?u32 {
    var faces: c.FT_Long = 1;
    var i: c.FT_Long = 0;
    while (i < faces) : (i += 1) {
        var face: c.FT_Face = null;
        if (c.FT_New_Memory_Face(self.library, data.ptr, @intCast(data.len), i, &face) != 0) return null;
        defer _ = c.FT_Done_Face(face);
        faces = face.*.num_faces;
        const name = c.FT_Get_Postscript_Name(face) orelse continue;
        if (std.mem.eql(u8, std.mem.span(name), ps)) return @intCast(i);
    }
    return null;
}

pub fn family(self: *const Fonts, name: []const u8) ?FamilyId {
    for (self.families.items, 0..) |f, i| {
        if (std.ascii.eqlIgnoreCase(f.name, name)) return @fromBackingInt(@intCast(i));
    }
    return null;
}

/// Resolves the first available family in `stack` (registered families first, then installed or
/// generic system fonts), falling back to `fallback_fam`.
pub fn resolveFamily(self: *Fonts, stack: []const []const u8, weight: u16, fallback_fam: FamilyId) Error!FamilyId {
    for (stack) |name| {
        for (self.families.items, 0..) |f, i| {
            if (f.asked == null and std.ascii.eqlIgnoreCase(f.name, name)) return @fromBackingInt(@intCast(i));
        }
        if (try self.namedSystemFamily(name, weight)) |fam| return fam;
    }
    return fallback_fam;
}

/// Loads a default UI family from the host system (`system-ui`, `sans-serif`, `serif`),
/// returning `null` if no system font lookup backend or matching font is present.
pub fn addSystemDefault(self: *Fonts) Error!?FamilyId {
    for ([_][]const u8{ "system-ui", "sans-serif", "serif" }) |name| {
        if (try self.namedSystemFamily(name, 400)) |fam| return fam;
    }
    return null;
}

/// The font for `family` at `weight` (100–900), created on first use. Bold the family cannot
/// reach is synthesized as Chromium does for a web font: for a static face lighter than 600, or a
/// variable one that goes no heavier than 400.
pub fn font(self: *Fonts, fam: FamilyId, weight: u16) Error!FontId {
    return self.fontStyled(fam, weight, .normal);
}

const Styled = struct { family: FamilyId, weight: u16, slant: Slant };

/// The font for `family` at `weight` and `slant`: of its face nearest to them, synthesizing
/// oblique when none is italic or has an `ital` or `slnt` axis.
pub fn fontStyled(self: *Fonts, fam: FamilyId, weight: u16, slant: Slant) Error!FontId {
    const key: Styled = .{ .family = fam, .weight = weight, .slant = slant };
    if (self.styled.get(key)) |id| return id;
    const face = try self.nearestFace(fam, weight, slant);
    const f = self.families.items[@backingInt(face)];
    const reachable = if (f.wght) |r| r[1] > 400 else false;
    // Chromium fakes bold for an installed face more than 200 lighter than asked.
    const synthetic_bold = weight >= bold_threshold and if (f.asked != null)
        @as(f32, @floatFromInt(weight)) > f.reach(weight) + 200
    else
        f.weight < bold_threshold and !reachable;
    const id = try self.fontWith(face, weight, slant, synthetic_bold, slant != .normal and !f.slants());
    try self.styled.put(self.gpa, key, id);
    return id;
}

/// The face of `fam`'s family nearest `weight` and `slant`: of those the app registered under its
/// name, or those the system has.
fn nearestFace(self: *Fonts, fam: FamilyId, weight: u16, slant: Slant) Error!FamilyId {
    const f = self.families.items[@backingInt(fam)];
    const italic = slant != .normal;
    if (f.asked) |name| {
        // What was found is of a weight and upright; one face holds every weight or it does not.
        if (@as(f32, @floatFromInt(weight)) == f.reach(weight) and italic == f.is_italic) return fam;
        const owned = try self.gpa.dupe(u8, name);
        defer self.gpa.free(owned);
        return try self.systemFace(owned, weight, italic) orelse fam;
    }
    var best = fam;
    for (self.families.items, 0..) |g, i| {
        if (g.asked != null or !std.ascii.eqlIgnoreCase(g.name, f.name)) continue;
        const b = self.families.items[@backingInt(best)];
        const fits = if (italic) g.slants() else !g.is_italic;
        const best_fits = if (italic) b.slants() else !b.is_italic;
        if (if (fits == best_fits) system.betterWeight(weight, @intFromFloat(b.reach(weight)), @intFromFloat(g.reach(weight))) else fits) best = @fromBackingInt(@intCast(i));
    }
    return best;
}

fn fontWith(self: *Fonts, fam: FamilyId, weight: u16, slant: Slant, synthetic_bold: bool, synthetic_oblique: bool) Error!FontId {
    for (self.fonts.items, 0..) |f, i| {
        if (f.family == fam and f.weight == weight and f.slant == slant and f.embolden == synthetic_bold and f.oblique == synthetic_oblique)
            return @fromBackingInt(@intCast(i));
    }
    const fam_info = self.families.items[@backingInt(fam)];
    const data = fam_info.data;
    var ft: c.FT_Face = null;
    const index = fam_info.index;
    if (c.FT_New_Memory_Face(self.library, data.ptr, @intCast(data.len), @intCast(index), &ft) != 0) return error.FontLoad;
    errdefer _ = c.FT_Done_Face(ft);
    setVariations(self.library, ft, weight, slant);

    const hb = c.hb_font_create(fam_info.face) orelse return error.OutOfMemory;
    errdefer c.hb_font_destroy(hb);
    var vars: [3]c.hb_variation_t = undefined;
    var vn: usize = 0;
    vars[vn] = .{ .tag = tag("wght"), .value = @floatFromInt(weight) };
    vn += 1;
    if (slant == .italic) if (fam_info.ital) |r| {
        vars[vn] = .{ .tag = tag("ital"), .value = std.math.clamp(@as(f32, 1), r[0], r[1]) };
        vn += 1;
    };
    if (slant != .normal) if (fam_info.slnt) |r| {
        vars[vn] = .{ .tag = tag("slnt"), .value = std.math.clamp(@as(f32, -14), r[0], r[1]) };
        vn += 1;
    };
    c.hb_font_set_variations(hb, &vars, @intCast(vn));
    var extents: c.hb_font_extents_t = undefined;
    _ = c.hb_font_get_h_extents(hb, &extents);
    var space_gid: c.hb_codepoint_t = 0;
    _ = c.hb_font_get_nominal_glyph(hb, ' ', &space_gid);
    var ascii: u128 = 0;
    for (0..128) |cp| {
        var gid: c.hb_codepoint_t = 0;
        if (c.hb_font_get_nominal_glyph(hb, @intCast(cp), &gid) != 0) ascii |= @as(u128, 1) << @intCast(cp);
    }

    try self.fonts.append(self.gpa, .{
        .family = fam,
        .weight = weight,
        .ft = ft,
        .hb = hb,
        .upem = @floatFromInt(c.hb_face_get_upem(fam_info.face)),
        .ascent = @floatFromInt(extents.ascender),
        .descent = @floatFromInt(-extents.descender),
        .line_gap = @floatFromInt(extents.line_gap),
        .space = @floatFromInt(c.hb_font_get_glyph_h_advance(hb, space_gid)),
        .color = ft.*.face_flags & c.FT_FACE_FLAG_COLOR != 0,
        .slant = slant,
        // FreeType leaves color bitmaps as they are.
        .embolden = synthetic_bold and ft.*.face_flags & c.FT_FACE_FLAG_COLOR == 0,
        .oblique = synthetic_oblique and ft.*.face_flags & c.FT_FACE_FLAG_COLOR == 0,
        .ascii = ascii,
    });
    return @fromBackingInt(@intCast(self.fonts.items.len - 1));
}

pub fn get(self: *const Fonts, id: FontId) *const Font {
    return &self.fonts.items[@backingInt(id)];
}

fn setVariations(library: c.FT_Library, ft: c.FT_Face, weight: u16, slant: Slant) void {
    var mm: [*c]c.FT_MM_Var = null;
    if (c.FT_Get_MM_Var(ft, &mm) != 0) return;
    defer _ = c.FT_Done_MM_Var(library, mm);
    var coords: [16]c.FT_Fixed = undefined;
    const n = @min(mm.*.num_axis, coords.len);
    for (0..n) |i| {
        const axis = mm.*.axis[i];
        coords[i] = if (axis.tag == tag("wght"))
            std.math.clamp(@as(c.FT_Fixed, weight) << 16, axis.minimum, axis.maximum)
        else if (slant == .italic and axis.tag == tag("ital"))
            std.math.clamp(@as(c.FT_Fixed, 1 << 16), axis.minimum, axis.maximum)
        else if (slant != .normal and axis.tag == tag("slnt"))
            std.math.clamp(@as(c.FT_Fixed, -14 << 16), axis.minimum, axis.maximum)
        else
            axis.def;
    }
    _ = c.FT_Set_Var_Design_Coordinates(ft, n, &coords);
}

fn tag(comptime s: *const [4]u8) u32 {
    return @as(u32, s[0]) << 24 | @as(u32, s[1]) << 16 | @as(u32, s[2]) << 8 | s[3];
}

/// An OpenType feature and its value, as `font-feature-settings` gives them: `tnum` 1 for
/// tabular figures, `liga` 0 to turn ligatures off.
pub const Feature = struct {
    tag: [4]u8,
    value: u16 = 1,

    pub fn on(name: *const [4]u8) Feature {
        return .{ .tag = name.* };
    }
    pub fn off(name: *const [4]u8) Feature {
        return .{ .tag = name.*, .value = 0 };
    }
};

/// Up to `max` features, held by value: a layout keeps them past the style they came from.
pub const Features = struct {
    pub const max = 8;
    items: [max]Feature = undefined,
    len: u8 = 0,

    /// The first `max` of `list`.
    pub fn of(list: []const Feature) Features {
        var f: Features = .{};
        for (list[0..@min(list.len, max)]) |x| {
            f.items[f.len] = x;
            f.len += 1;
        }
        return f;
    }

    pub fn slice(self: *const Features) []const Feature {
        return self.items[0..self.len];
    }

    pub fn eql(a: Features, b: Features) bool {
        if (a.len != b.len) return false;
        for (a.slice(), b.slice()) |x, y| if (!std.mem.eql(u8, &x.tag, &y.tag) or x.value != y.value) return false;
        return true;
    }
};

/// Shapes `text` as one left-to-right run with `features` on all of it, appending glyphs in
/// font units to `out`.
pub fn shape(self: *Fonts, id: FontId, text: []const u8, features: []const Feature, out: *std.ArrayList(Shaped)) Error!void {
    return self.shapePart(id, text, .{ 0, @intCast(text.len) }, false, features, out);
}

/// As `shape`, of the bytes of `part` only, which join what is around them, as Arabic letters
/// do. Glyphs come in the order they are read in, so that from the right to the left with `rtl`,
/// with clusters from the start of `text`.
pub fn shapePart(self: *Fonts, id: FontId, text: []const u8, part: [2]u32, rtl: bool, features: []const Feature, out: *std.ArrayList(Shaped)) Error!void {
    const f = self.get(id);
    if (has_drawn and f.drawn) return self.shapeDrawn(f, text, part, out);
    const buf = self.buffer;
    c.hb_buffer_clear_contents(buf);
    c.hb_buffer_add_utf8(buf, text.ptr, @intCast(text.len), part[0], @intCast(part[1] - part[0]));
    c.hb_buffer_guess_segment_properties(buf);
    c.hb_buffer_set_direction(buf, if (rtl) c.HB_DIRECTION_RTL else c.HB_DIRECTION_LTR);
    var hb_features: [Features.max]c.hb_feature_t = undefined;
    const count = @min(features.len, Features.max);
    for (features[0..count], hb_features[0..count]) |x, *h| h.* = .{
        .tag = std.mem.readInt(u32, &x.tag, .big),
        .value = x.value,
        .start = 0,
        .end = std.math.maxInt(c_uint),
    };
    c.hb_shape(f.hb, buf, &hb_features, @intCast(count));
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
    if (rtl) std.mem.reverse(Shaped, out.items[out.items.len - n ..]);
}

fn shapeDrawn(self: *Fonts, f: *const Font, text: []const u8, part: [2]u32, out: *std.ArrayList(Shaped)) Error!void {
    var at = part[0];
    while (at < part[1]) {
        const end = Drawn.glyphEnd(text, at, part[1]);
        const advance = if (Drawn.measure(text[at..end], howDrawn(f))) |m| m[0] else 0;
        try out.append(self.gpa, .{
            .id = try self.drawn.idOf(self.gpa, text[at..end]),
            .cluster = at,
            .advance = advance,
            .nominal = advance,
            .offset = .{ 0, 0 },
        });
        at = end;
    }
}

const load_no_scale = 1 << 0;
const load_no_hinting = 1 << 1;
const load_no_bitmap = 1 << 3;

/// Appends the outline of glyph `gid` of font `id` as SVG path data, `px` pixels per em, with
/// its origin at `at` and y down, as SVG text draws it: unhinted, as geometry. Nothing for a
/// glyph without an outline.
pub fn outlinePath(self: *Fonts, gpa: std.mem.Allocator, id: FontId, gid: u32, px: f32, at: [2]f32, out: *std.ArrayList(u8)) Error!void {
    const f = self.get(id);
    if (c.FT_Load_Glyph(f.ft, gid, load_no_scale | load_no_hinting | load_no_bitmap) != 0) return;
    const slot = f.ft.*.glyph;
    if (slot.*.format != c.FT_GLYPH_FORMAT_OUTLINE) return;
    var pen: Pen = .{ .gpa = gpa, .out = out, .k = px / f.upem, .at = at };
    const funcs: c.FT_Outline_Funcs = .{
        .move_to = Pen.moveTo,
        .line_to = Pen.lineTo,
        .conic_to = Pen.conicTo,
        .cubic_to = Pen.cubicTo,
        .shift = 0,
        .delta = 0,
    };
    _ = c.FT_Outline_Decompose(&slot.*.outline, &funcs, &pen);
    if (pen.failed) return error.OutOfMemory;
    if (pen.open) try out.append(gpa, 'Z');
}

/// Writes FreeType's outline commands as path data.
const Pen = struct {
    gpa: std.mem.Allocator,
    out: *std.ArrayList(u8),
    k: f32,
    at: [2]f32,
    open: bool = false,
    failed: bool = false,

    fn write(pen: *Pen, cmd: u8, pts: []const [*c]const c.FT_Vector) c_int {
        var w: std.Io.Writer.Allocating = .fromArrayList(pen.gpa, pen.out);
        defer pen.out.* = w.toArrayList();
        w.writer.writeByte(cmd) catch {
            pen.failed = true;
            return 1;
        };
        for (pts, 0..) |v, i| {
            const x = pen.at[0] + @as(f32, @floatFromInt(v.*.x)) * pen.k;
            const y = pen.at[1] - @as(f32, @floatFromInt(v.*.y)) * pen.k;
            w.writer.print("{s}{d:.3} {d:.3}", .{ if (i > 0) " " else "", x, y }) catch {
                pen.failed = true;
                return 1;
            };
        }
        return 0;
    }

    fn of(user: ?*anyopaque) *Pen {
        return @ptrCast(@alignCast(user.?));
    }

    fn moveTo(to: [*c]const c.FT_Vector, user: ?*anyopaque) callconv(.c) c_int {
        const pen = of(user);
        if (pen.open and pen.write('Z', &.{}) != 0) return 1;
        pen.open = true;
        return pen.write('M', &.{to});
    }

    fn lineTo(to: [*c]const c.FT_Vector, user: ?*anyopaque) callconv(.c) c_int {
        return of(user).write('L', &.{to});
    }

    fn conicTo(ctrl: [*c]const c.FT_Vector, to: [*c]const c.FT_Vector, user: ?*anyopaque) callconv(.c) c_int {
        return of(user).write('Q', &.{ ctrl, to });
    }

    fn cubicTo(c1: [*c]const c.FT_Vector, c2: [*c]const c.FT_Vector, to: [*c]const c.FT_Vector, user: ?*anyopaque) callconv(.c) c_int {
        return of(user).write('C', &.{ c1, c2, to });
    }
};
const load_target_light = 1 << 16;

/// Subpixel positions per pixel for unhinted glyphs.
pub const subpixel_steps = 4;

/// The largest text, in pixels an em, and the widest or tallest bitmap of a glyph: past them
/// no atlas takes one.
const max_px = 16384;
const max_glyph = 4096;

fn drawable(px: f32) bool {
    return px > 0 and px <= max_px;
}

/// The coverage of glyph `id` at `px` device pixels per em, shifted right by `sub` quarters of a
/// pixel, from the atlas or rasterized into it. Null for glyphs with no pixels, such as spaces.
/// Outlines get FreeType's light hinting, which only snaps vertically, as fontconfig's
/// `hintslight` makes Chromium do. Coverage is corrected for text of luminance level `lum`.
pub fn glyph(self: *Fonts, atlas: Atlas, id: FontId, gid: u32, px: f32, sub: u8, lum: u8) Error!?Atlas.Tile {
    // Text at no size, as `font-size: 0`, draws nothing.
    if (!drawable(px)) return null;
    var h = std.hash.Wyhash.init(0x6c79);
    h.update(std.mem.asBytes(&[_]u32{ @backingInt(id), gid, @bitCast(px), sub, lum }));
    const key: Atlas.Key = .{ .kind = .mono, .id = h.final() };
    if (atlas.get(key)) |tile| return tile;
    if (self.blank.contains(key.id)) return null;

    const f = &self.fonts.items[@backingInt(id)];
    // Glyphs of a COLRv1 font without paint, such as its digits, are drawn as text.
    const face = self.families.items[@backingInt(f.family)].face;
    if (f.color and !(c.hb_ot_color_has_paint(face) != 0 and c.hb_ot_color_glyph_has_paint(face, gid) == 0))
        return self.colorGlyph(atlas, f, id, gid, px, sub);
    const bm = try self.coverage(f, gid, px, sub) orelse {
        try self.blank.put(self.gpa, key.id, {});
        return null;
    };
    defer self.gpa.free(bm.pixels);
    if (self.gamma_tables[lum] == null) self.gamma_tables[lum] = gamma.table(lum);
    const correct = &self.gamma_tables[lum].?;
    for (bm.pixels) |*v| v.* = correct[v.*];
    return insertGlyph(atlas, key, bm);
}

const TextLevel = struct { color: Color = .black, level: u8 = 0 };

/// The luminance level `glyph` takes for text in `color`.
pub fn levelOf(self: *Fonts, color: Color) u8 {
    const h = (@as(u32, @bitCast(color.r)) *% 0x9e3779b1 ^ @as(u32, @bitCast(color.g))) *% 0x85ebca6b ^ @as(u32, @bitCast(color.b));
    const slot = &self.text_levels[h *% 0x9e3779b1 >> 28];
    if (slot.color.r != color.r or slot.color.g != color.g or slot.color.b != color.b) slot.* = .{ .color = color, .level = gamma.level(color) };
    return slot.level;
}

/// A glyph's coverage blurred by a Gaussian of `sigma` device pixels, for a text shadow: its
/// bitmap grows by three sigmas on each side. Color glyphs have none.
pub fn blurredGlyph(self: *Fonts, atlas: Atlas, id: FontId, gid: u32, px: f32, sub: u8, spread: f32) Error!?Atlas.Tile {
    if (!drawable(px) or !std.math.isFinite(spread)) return null;
    const sigma = @min(spread, max_blur);
    var h = std.hash.Wyhash.init(0x626c7572);
    h.update(std.mem.asBytes(&[_]u32{ @backingInt(id), gid, @bitCast(px), sub, @bitCast(sigma) }));
    const key: Atlas.Key = .{ .kind = .mono, .id = h.final() };
    if (atlas.get(key)) |tile| return tile;
    if (self.blank.contains(key.id)) return null;
    const f = &self.fonts.items[@backingInt(id)];
    if (f.color) return null;
    const bm = try self.coverage(f, gid, px, sub) orelse {
        try self.blank.put(self.gpa, key.id, {});
        return null;
    };
    defer self.gpa.free(bm.pixels);
    if (sigma < 0.1) return insertGlyph(atlas, key, bm);
    const blurred = try gaussian(self.gpa, bm, sigma);
    defer self.gpa.free(blurred.pixels);
    return insertGlyph(atlas, key, blurred);
}

/// The widest text blur: past it a glyph is a haze larger than the atlas takes.
const max_blur = 128;

const Coverage = struct { width: u32, height: u32, pixels: []u8, origin: [2]i32 };

/// A glyph's outline rendered to coverage, in `gpa`'s memory; null for one with no ink.
fn coverage(self: *Fonts, f: *Font, gid: u32, px: f32, sub: u8) Error!?Coverage {
    if (has_drawn and f.drawn) {
        const p = try self.drawn.draw(self.gpa, gid, howDrawn(f), px, @as(f32, @floatFromInt(sub)) / subpixel_steps) orelse return null;
        return .{ .width = p.width, .height = p.height, .pixels = p.pixels, .origin = p.origin };
    }
    const size: c.FT_F26Dot6 = @intFromFloat(@round(px * 64));
    if (f.char_size != size) {
        if (c.FT_Set_Char_Size(f.ft, 0, size, 72, 72) != 0) return error.FontLoad;
        f.char_size = size;
    }
    const flags: i32 = load_no_bitmap | load_target_light;
    if (c.FT_Load_Glyph(f.ft, gid, flags) != 0) return null;
    const slot = f.ft.*.glyph;
    if (slot.*.format != c.FT_GLYPH_FORMAT_OUTLINE) return null;
    if (slot.*.outline.n_points == 0) return null;
    if (f.embolden) {
        // FreeType grows the hinted outline right and up by the stroke; moving it back by half
        // grows it evenly on every side, as Skia's stroke-and-fill does.
        const stroke: c.FT_Pos = @intFromFloat(@round(boldStroke(px) * 64));
        _ = c.FT_Outline_Embolden(&slot.*.outline, stroke);
        c.FT_Outline_Translate(&slot.*.outline, -@divTrunc(stroke, 2), -@divTrunc(stroke, 2));
    }
    if (f.oblique) {
        var mat: c.FT_Matrix = .{ .xx = 1 << 16, .xy = 0x0366A, .yx = 0, .yy = 1 << 16 };
        c.FT_Outline_Transform(&slot.*.outline, &mat);
    }
    if (sub != 0) c.FT_Outline_Translate(&slot.*.outline, @as(c.FT_Pos, sub) * (64 / subpixel_steps), 0);
    var box: c.FT_BBox = undefined;
    c.FT_Outline_Get_CBox(&slot.*.outline, &box);
    if (box.xMax - box.xMin > max_glyph * 64 or box.yMax - box.yMin > max_glyph * 64) return null;
    if (c.FT_Render_Glyph(slot, c.FT_RENDER_MODE_NORMAL) != 0) return null;
    const bm = slot.*.bitmap;
    if (bm.width == 0 or bm.rows == 0) return null;
    const pixels = try self.gpa.alloc(u8, bm.width * bm.rows);
    for (0..bm.rows) |row| {
        // The smooth renderer writes rows top-down, so the pitch is positive.
        const src: [*]const u8 = @ptrCast(bm.buffer + row * @as(usize, @intCast(bm.pitch)));
        @memcpy(pixels[row * bm.width ..][0..bm.width], src[0..bm.width]);
    }
    return .{ .width = bm.width, .height = bm.rows, .pixels = pixels, .origin = .{ slot.*.bitmap_left, -slot.*.bitmap_top } };
}

fn insertGlyph(atlas: Atlas, key: Atlas.Key, bm: Coverage) Error!?Atlas.Tile {
    return atlas.insert(key, .{
        .width = bm.width,
        .height = bm.height,
        .pixels = bm.pixels,
        .origin = bm.origin,
    }) catch |err| switch (err) {
        error.AtlasFull => null,
        error.OutOfMemory => error.OutOfMemory,
        error.Upload => error.FontLoad,
    };
}

/// `bm` blurred by a Gaussian of `sigma` pixels, separably, into a bitmap three sigmas
/// larger on each side.
fn gaussian(gpa: std.mem.Allocator, bm: Coverage, sigma: f32) error{OutOfMemory}!Coverage {
    const r: u32 = @intFromFloat(@ceil(sigma * 3));
    const w = bm.width + 2 * r;
    const h = bm.height + 2 * r;
    const kernel = try gpa.alloc(f32, 2 * r + 1);
    defer gpa.free(kernel);
    var sum: f32 = 0;
    for (kernel, 0..) |*k, i| {
        const d = @as(f32, @floatFromInt(i)) - @as(f32, @floatFromInt(r));
        k.* = @exp(-d * d / (2 * sigma * sigma));
        sum += k.*;
    }
    for (kernel) |*k| k.* /= sum;
    // Across: from the glyph into a padded row; then down.
    const tmp = try gpa.alloc(f32, w * bm.height);
    defer gpa.free(tmp);
    for (0..bm.height) |y| for (0..w) |x| {
        var acc: f32 = 0;
        for (kernel, 0..) |k, i| {
            const sx = @as(i64, @intCast(x + i)) - 2 * @as(i64, r);
            if (sx >= 0 and sx < bm.width) acc += k * @as(f32, @floatFromInt(bm.pixels[y * bm.width + @as(usize, @intCast(sx))]));
        }
        tmp[y * w + x] = acc;
    };
    const out = try gpa.alloc(u8, w * h);
    for (0..h) |y| for (0..w) |x| {
        var acc: f32 = 0;
        for (kernel, 0..) |k, i| {
            const sy = @as(i64, @intCast(y + i)) - 2 * @as(i64, r);
            if (sy >= 0 and sy < bm.height) acc += k * tmp[@as(usize, @intCast(sy)) * w + x];
        }
        out[y * w + x] = @intFromFloat(@min(255, @round(acc)));
    };
    return .{ .width = w, .height = h, .pixels = out, .origin = .{ bm.origin[0] - @as(i32, @intCast(r)), bm.origin[1] - @as(i32, @intCast(r)) } };
}

/// The bitmap strike a font without outlines draws `px` from, in pixels per em: the smallest
/// strike at least as big, else the biggest, as Skia chooses; null for scalable fonts.
pub fn strikeFor(self: *const Fonts, id: FontId, px: f32) ?f32 {
    const ft = self.get(id).ft;
    if (ft == null) return null;
    if (ft.*.face_flags & c.FT_FACE_FLAG_SCALABLE != 0 or ft.*.num_fixed_sizes <= 0) return null;
    const sizes = ft.*.available_sizes[0..@intCast(ft.*.num_fixed_sizes)];
    var fit: ?usize = null;
    var biggest: usize = 0;
    for (sizes, 0..) |sz, i| {
        if (sz.y_ppem > sizes[biggest].y_ppem) biggest = i;
        if (@as(f32, @floatFromInt(sz.y_ppem)) / 64 >= px and (fit == null or sz.y_ppem < sizes[fit.?].y_ppem)) fit = i;
    }
    return @as(f32, @floatFromInt(sizes[fit orelse biggest].y_ppem)) / 64;
}

/// A color glyph at `px` shifted right by `sub` quarter pixels, premultiplied RGBA in the color
/// atlas. Bitmap strikes scale as Skia draws them: from the mipmap level nearest the scale, with
/// bilinear filtering, onto the pixels whose centers the scaled bitmap covers. COLRv1 glyphs are
/// painted by HarfBuzz and not shifted.
fn colorGlyph(self: *Fonts, atlas: Atlas, f: *Font, id: FontId, gid: u32, px: f32, sub_asked: u8) Error!?Atlas.Tile {
    // Chromium draws COLRv1 glyphs at the whole pixel left of their quarter-pixel position.
    const painted_font = c.hb_ot_color_has_paint(self.families.items[@backingInt(f.family)].face) != 0;
    const sub = if (painted_font) 0 else sub_asked;
    var h = std.hash.Wyhash.init(0xc010);
    h.update(std.mem.asBytes(&[_]u32{ @backingInt(id), gid, @bitCast(px), sub }));
    const key: Atlas.Key = .{ .kind = .poly, .id = h.final() };
    if (atlas.get(key)) |tile| return tile;

    if (has_drawn and f.drawn) {
        const p = try self.drawn.draw(self.gpa, gid, howDrawn(f), px, @as(f32, @floatFromInt(sub)) / subpixel_steps) orelse return null;
        defer self.gpa.free(p.pixels);
        return insertColor(atlas, key, p.width, p.height, p.pixels, p.origin);
    }
    if (painted_font) {
        const painted = (try self.paintGlyph(f, gid, px)) orelse return null;
        defer self.gpa.free(painted.pixels);
        return insertColor(atlas, key, painted.w, painted.h, painted.pixels, .{ @intFromFloat(painted.left), @intFromFloat(-painted.top) });
    }

    const shift = @as(f32, @floatFromInt(sub)) / subpixel_steps;
    const strike = self.strikeFor(id, px) orelse px;
    if (!(strike > 0)) return null;
    const bitmap = (try self.colorBitmap(f, gid, strike, px)) orelse return null;
    defer self.gpa.free(bitmap.pixels);
    const src = bitmap.pixels;
    const w = bitmap.w;
    const rows = bitmap.h;
    const left = bitmap.left;
    const top = bitmap.top;

    const scale = px / strike;
    if (scale == 1 and sub == 0) return insertColor(atlas, key, w, rows, src, .{ @intFromFloat(left), @intFromFloat(-top) });

    // Skia picks the level with a half-level sharpening bias, rounding to the nearest.
    const level: u32 = if (scale < 1) @intFromFloat(@floor(@max(-std.math.log2(scale) - 0.5, 0) + 0.5)) else 0;
    var mip = src;
    var mw = w;
    var mh = rows;
    var owned: ?[]u8 = null;
    defer if (owned) |o| self.gpa.free(o);
    for (0..level) |_| {
        if (mw == 1 and mh == 1) break;
        const next = try downsample(self.gpa, mip, mw, mh);
        if (owned) |o| self.gpa.free(o);
        owned = next.pixels;
        mip = next.pixels;
        mw = next.w;
        mh = next.h;
    }

    const x0 = @floor(left * scale + shift);
    const y0 = @floor(-top * scale);
    const across = @ceil((left + @as(f32, @floatFromInt(w))) * scale + shift) - x0;
    const down = @ceil((-top + @as(f32, @floatFromInt(rows))) * scale) - y0;
    if (!(across >= 1 and down >= 1 and across <= max_glyph and down <= max_glyph)) return null;
    const dw: usize = @intFromFloat(across);
    const dh: usize = @intFromFloat(down);
    const dst = try self.gpa.alloc(u8, dw * dh * 4);
    defer self.gpa.free(dst);
    const fw: f32 = @floatFromInt(w);
    const fh: f32 = @floatFromInt(rows);
    const kx = @as(f32, @floatFromInt(mw)) / fw;
    const ky = @as(f32, @floatFromInt(mh)) / fh;
    for (0..dh) |dy| {
        for (0..dw) |dx| {
            const out = dst[(dy * dw + dx) * 4 ..][0..4];
            const u = (x0 + @as(f32, @floatFromInt(dx)) + 0.5 - shift) / scale - left;
            const v = (y0 + @as(f32, @floatFromInt(dy)) + 0.5) / scale + top;
            if (u < 0 or v < 0 or u >= fw or v >= fh) {
                out.* = .{ 0, 0, 0, 0 };
                continue;
            }
            out.* = bilinear(mip, mw, mh, u * kx - 0.5, v * ky - 0.5);
        }
    }
    return insertColor(atlas, key, dw, dh, dst, .{ @intFromFloat(x0), @intFromFloat(y0) });
}

const ColorBitmap = struct {
    /// Premultiplied RGBA, owned.
    pixels: []u8,
    w: usize,
    h: usize,
    /// The bitmap's left and top edges from the pen, in its own pixels, y up.
    left: f32,
    top: f32,
};

/// The glyph's color bitmap at `strike` pixels per em: a PNG from a CBDT or sbix strike, decoded
/// here as FreeType would with libpng, or what FreeType renders (COLR layers) at `px`.
fn colorBitmap(self: *Fonts, f: *Font, gid: u32, strike: f32, px: f32) Error!?ColorBitmap {
    const face = self.families.items[@backingInt(f.family)].face;
    if (c.hb_ot_color_has_png(face) != 0) {
        var prev_x_ppem: c_uint = 0;
        var prev_y_ppem: c_uint = 0;
        c.hb_font_get_ppem(f.hb, &prev_x_ppem, &prev_y_ppem);
        defer c.hb_font_set_ppem(f.hb, prev_x_ppem, prev_y_ppem);
        const ppem: c_uint = @intFromFloat(strike);
        c.hb_font_set_ppem(f.hb, ppem, ppem);
        const blob = c.hb_ot_color_glyph_reference_png(f.hb, gid) orelse return null;
        defer c.hb_blob_destroy(blob);
        var len: c_uint = 0;
        const ptr = c.hb_blob_get_data(blob, &len);
        if (len == 0) return null;
        const img = png.decode(self.gpa, @as([*]const u8, @ptrCast(ptr))[0..len]) catch |err| switch (err) {
            error.OutOfMemory => return error.OutOfMemory,
            else => return null,
        };
        errdefer self.gpa.free(img.pixels);
        var p: usize = 0;
        while (p < img.pixels.len) : (p += 4) {
            const a: u32 = img.pixels[p + 3];
            for (img.pixels[p..][0..3]) |*ch| {
                const t = a * ch.* + 0x80;
                ch.* = @intCast((t + (t >> 8)) >> 8);
            }
        }
        // HarfBuzz gives the strike's bearings in font units, rounded from whole strike pixels.
        var ext: c.hb_glyph_extents_t = undefined;
        if (c.hb_font_get_glyph_extents(f.hb, gid, &ext) == 0) {
            self.gpa.free(img.pixels);
            return null;
        }
        const k = strike / f.upem;
        return .{
            .pixels = img.pixels,
            .w = img.width,
            .h = img.height,
            .left = @round(@as(f32, @floatFromInt(ext.x_bearing)) * k),
            .top = @round(@as(f32, @floatFromInt(ext.y_bearing)) * k),
        };
    }

    const ft = f.ft;
    const size: c.FT_F26Dot6 = @intFromFloat(@round(px * 64));
    if (f.char_size != size) {
        if (c.FT_Set_Char_Size(ft, 0, size, 72, 72) != 0) return null;
        f.char_size = size;
    }
    if (c.FT_Load_Glyph(ft, gid, @intCast(c.FT_LOAD_COLOR)) != 0) return null;
    const slot = ft.*.glyph;
    if (slot.*.format == c.FT_GLYPH_FORMAT_OUTLINE and c.FT_Render_Glyph(slot, c.FT_RENDER_MODE_NORMAL) != 0) return null;
    const bm = slot.*.bitmap;
    if (bm.pixel_mode != c.FT_PIXEL_MODE_BGRA or bm.width == 0 or bm.rows == 0) return null;
    // FreeType gives premultiplied BGRA; the atlas takes premultiplied RGBA.
    const w: usize = bm.width;
    const rows: usize = bm.rows;
    const out = try self.gpa.alloc(u8, w * rows * 4);
    for (0..rows) |y| {
        const line: [*]const u8 = @ptrCast(bm.buffer + y * @as(usize, @intCast(bm.pitch)));
        for (0..w) |x| {
            out[(y * w + x) * 4 ..][0..4].* = .{ line[x * 4 + 2], line[x * 4 + 1], line[x * 4], line[x * 4 + 3] };
        }
    }
    return .{
        .pixels = out,
        .w = w,
        .h = rows,
        .left = @floatFromInt(slot.*.bitmap_left),
        .top = @floatFromInt(slot.*.bitmap_top),
    };
}

/// A COLRv1 glyph painted by HarfBuzz at `px`: its paint graph of gradients, transforms, clips
/// and blend modes.
fn paintGlyph(self: *Fonts, f: *Font, gid: u32, px: f32) Error!?ColorBitmap {
    const p = self.painter orelse blk: {
        const p = c.hb_raster_paint_create_or_fail() orelse return error.OutOfMemory;
        self.painter = p;
        break :blk p;
    };
    const k = px / f.upem;
    c.hb_raster_paint_set_transform(p, k, 0, 0, k, 0, 0);
    var ext: c.hb_glyph_extents_t = undefined;
    if (c.hb_font_get_glyph_extents(f.hb, gid, &ext) == 0) return null;
    if (@abs(@as(f32, @floatFromInt(ext.width))) * k > max_glyph or @abs(@as(f32, @floatFromInt(ext.height))) * k > max_glyph) return null;
    if (c.hb_raster_paint_set_glyph_extents(p, &ext) == 0) return null;
    if (c.hb_raster_paint_glyph_or_fail(p, f.hb, gid) == 0) {
        c.hb_raster_paint_clear(p);
        return null;
    }
    const image = c.hb_raster_paint_render(p) orelse return null;
    defer c.hb_raster_image_destroy(image);
    var e: c.hb_raster_extents_t = undefined;
    c.hb_raster_image_get_extents(image, &e);
    const buf = c.hb_raster_image_get_buffer(image) orelse return null;
    if (e.width == 0 or e.height == 0) return null;
    // HarfBuzz gives premultiplied BGRA rows bottom up; the atlas takes RGBA rows top down.
    const w: usize = e.width;
    const h: usize = e.height;
    const out = try self.gpa.alloc(u8, w * h * 4);
    for (0..h) |y| {
        const row = buf + (h - 1 - y) * @as(usize, e.stride);
        for (0..w) |x| {
            const s = row[x * 4 ..][0..4];
            out[(y * w + x) * 4 ..][0..4].* = .{ s[2], s[1], s[0], s[3] };
        }
    }
    return .{
        .pixels = out,
        .w = w,
        .h = h,
        .left = @floatFromInt(e.x_origin),
        .top = @floatFromInt(e.y_origin + @as(i32, @intCast(e.height))),
    };
}

fn insertColor(atlas: Atlas, key: Atlas.Key, w: usize, h: usize, pixels: []const u8, origin: [2]i32) Error!?Atlas.Tile {
    return atlas.insert(key, .{ .width = @intCast(w), .height = @intCast(h), .pixels = pixels, .origin = origin }) catch |err| switch (err) {
        error.AtlasFull => null,
        error.OutOfMemory => error.OutOfMemory,
        error.Upload => error.FontLoad,
    };
}

/// One mipmap level down, as Skia builds them: a 2-tap box, or a 1-2-1 filter along an odd
/// side, truncating.
fn downsample(gpa: std.mem.Allocator, src: []const u8, w: usize, h: usize) !struct { pixels: []u8, w: usize, h: usize } {
    const nw = @max(w / 2, 1);
    const nh = @max(h / 2, 1);
    const out = try gpa.alloc(u8, nw * nh * 4);
    const xs: []const u32 = if (w & 1 == 1 and w > 1) &.{ 1, 2, 1 } else if (w > 1) &.{ 1, 1 } else &.{1};
    const ys: []const u32 = if (h & 1 == 1 and h > 1) &.{ 1, 2, 1 } else if (h > 1) &.{ 1, 1 } else &.{1};
    var total: u32 = 0;
    for (xs) |a| for (ys) |b| {
        total += a * b;
    };
    const bits: u5 = @intCast(std.math.log2_int(u32, total));
    for (0..nh) |y| {
        for (0..nw) |x| {
            var acc: [4]u32 = .{ 0, 0, 0, 0 };
            for (ys, 0..) |wy, j| {
                const sy = @min(2 * y + j, h - 1);
                for (xs, 0..) |wx, i| {
                    const sx = @min(2 * x + i, w - 1);
                    const p = src[(sy * w + sx) * 4 ..][0..4];
                    for (0..4) |ch| acc[ch] += wx * wy * p[ch];
                }
            }
            for (0..4) |ch| out[(y * nw + x) * 4 + ch] = @intCast(acc[ch] >> bits);
        }
    }
    return .{ .pixels = out, .w = nw, .h = nh };
}

/// A bilinear sample at texel-space `x`, `y` (texel centers at whole numbers), clamped to edges.
fn bilinear(src: []const u8, w: usize, h: usize, x: f32, y: f32) [4]u8 {
    const fx = @floor(x);
    const fy = @floor(y);
    const tx = x - fx;
    const ty = y - fy;
    const max_x: f32 = @floatFromInt(w - 1);
    const max_y: f32 = @floatFromInt(h - 1);
    const xa: usize = @intFromFloat(std.math.clamp(fx, 0, max_x));
    const xb: usize = @intFromFloat(std.math.clamp(fx + 1, 0, max_x));
    const ya: usize = @intFromFloat(std.math.clamp(fy, 0, max_y));
    const yb: usize = @intFromFloat(std.math.clamp(fy + 1, 0, max_y));
    var out: [4]u8 = undefined;
    for (0..4) |ch| {
        const a: f32 = @floatFromInt(src[(ya * w + xa) * 4 + ch]);
        const b: f32 = @floatFromInt(src[(ya * w + xb) * 4 + ch]);
        const cc: f32 = @floatFromInt(src[(yb * w + xa) * 4 + ch]);
        const d: f32 = @floatFromInt(src[(yb * w + xb) * 4 + ch]);
        const top_row = a + (b - a) * tx;
        const bottom = cc + (d - cc) * tx;
        out[ch] = @intFromFloat(@round(top_row + (bottom - top_row) * ty));
    }
    return out;
}

test {
    if (has_drawn) _ = Drawn;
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
    try fonts.shape(regular, "Hello", &.{}, &a);
    try fonts.shape(bold, "Hello", &.{}, &b);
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

test "tabular figures give every digit the same advance" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const outfit = try fonts.font(try fonts.addFamily("Outfit", @import("bundled_fonts").outfit), 500);
    var plain: std.ArrayList(Shaped) = .empty;
    defer plain.deinit(gpa);
    var tabular: std.ArrayList(Shaped) = .empty;
    defer tabular.deinit(gpa);
    try fonts.shape(outfit, "10", &.{}, &plain);
    try fonts.shape(outfit, "10", &.{.on("tnum")}, &tabular);
    try std.testing.expect(plain.items[0].advance < plain.items[1].advance);
    try std.testing.expectEqual(tabular.items[1].advance, tabular.items[0].advance);
    try std.testing.expect(Features.of(&.{.on("tnum")}).eql(.of(&.{.on("tnum")})));
    try std.testing.expect(!Features.of(&.{.on("tnum")}).eql(.of(&.{.off("tnum")})));
}

/// An atlas in memory that keeps the last bitmap inserted, for tests.
const TestAtlas = struct {
    gpa: std.mem.Allocator,
    last: ?[]u8 = null,
    size: [2]u32 = .{ 0, 0 },

    fn atlas(self: *TestAtlas) Atlas {
        return .{ .ptr = self, .vtable = &.{ .get = lookupTile, .insert = insertTile } };
    }
    fn lookupTile(_: *anyopaque, _: Atlas.Key) ?Atlas.Tile {
        return null;
    }
    fn insertTile(ptr: *anyopaque, key: Atlas.Key, bitmap: Atlas.Bitmap) Atlas.Error!Atlas.Tile {
        const self: *TestAtlas = @ptrCast(@alignCast(ptr));
        if (self.last) |l| self.gpa.free(l);
        self.last = try self.gpa.dupe(u8, bitmap.pixels);
        self.size = .{ bitmap.width, bitmap.height };
        return .{ .kind = key.kind, .texture = 0, .uv = .{ 0, 0, 0, 0 }, .size = self.size, .origin = bitmap.origin };
    }
};

test "a blurred glyph grows by three sigmas, keeps its ink and softens its edges" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const f = try fonts.font(try fonts.addFamily("Outfit", @import("bundled_fonts").outfit), 400);
    var shaped: std.ArrayList(Shaped) = .empty;
    defer shaped.deinit(gpa);
    try fonts.shape(f, "H", &.{}, &shaped);
    const gid = shaped.items[0].id;
    var mem: TestAtlas = .{ .gpa = gpa };
    defer if (mem.last) |l| gpa.free(l);

    const sharp = try fonts.blurredGlyph(mem.atlas(), f, gid, 32, 0, 0) orelse return error.TestUnexpectedResult;
    var ink: f32 = 0;
    for (mem.last.?) |v| ink += @floatFromInt(v);
    var full: usize = 0;
    for (mem.last.?) |v| full += @intFromBool(v == 255);

    const soft = try fonts.blurredGlyph(mem.atlas(), f, gid, 32, 0, 2) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(sharp.size[0] + 12, soft.size[0]);
    try std.testing.expectEqual(sharp.size[1] + 12, soft.size[1]);
    try std.testing.expectEqual(sharp.origin[0] - 6, soft.origin[0]);
    var blurred_ink: f32 = 0;
    for (mem.last.?) |v| blurred_ink += @floatFromInt(v);
    var blurred_full: usize = 0;
    for (mem.last.?) |v| blurred_full += @intFromBool(v == 255);
    try std.testing.expectApproxEqRel(ink, blurred_ink, 0.02);
    try std.testing.expect(blurred_full < full / 2);
}

test "color emoji scale from their bitmap strike into the color atlas" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const outfit = try fonts.font(try fonts.addFamily("Outfit", @import("bundled_fonts").outfit), 400);
    const f = try fonts.emojiFont(outfit, 0x1F600) orelse return error.SkipZigTest;
    var shaped: std.ArrayList(Shaped) = .empty;
    defer shaped.deinit(gpa);
    try fonts.shape(f, "\u{1F600}", &.{}, &shaped);
    var mem: TestAtlas = .{ .gpa = gpa };
    defer if (mem.last) |l| gpa.free(l);
    const tile = try fonts.glyph(mem.atlas(), f, shaped.items[0].id, 20, 1, 0) orelse return error.TestUnexpectedResult;
    try std.testing.expectEqual(Atlas.Kind.poly, tile.kind);
    try std.testing.expect(tile.size[0] >= 20 and tile.size[0] <= 28);
    var opaque_pixels: usize = 0;
    var i: usize = 3;
    while (i < mem.last.?.len) : (i += 4) {
        if (mem.last.?[i] == 255) opaque_pixels += 1;
        // Premultiplied: no channel exceeds alpha.
        try std.testing.expect(mem.last.?[i - 1] <= mem.last.?[i] and mem.last.?[i - 3] <= mem.last.?[i]);
    }
    try std.testing.expect(opaque_pixels > 100);
}

test "COLRv1 glyphs are painted with their gradients" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const fam = try fonts.addFamily("COLRv1 Test", @import("bundled_fonts").colrv1_test);
    const f = try fonts.font(fam, 400);
    try std.testing.expect(fonts.get(f).color);
    var shaped: std.ArrayList(Shaped) = .empty;
    defer shaped.deinit(gpa);
    var mem: TestAtlas = .{ .gpa = gpa };
    defer if (mem.last) |l| gpa.free(l);
    // A repeating linear gradient, a sweep, and a radial gradient.
    for ([_][]const u8{ "\u{F0100}", "\u{F0200}", "\u{F0503}" }) |text| {
        shaped.clearRetainingCapacity();
        try fonts.shape(f, text, &.{}, &shaped);
        const tile = try fonts.glyph(mem.atlas(), f, shaped.items[0].id, 64, 0, 0) orelse return error.TestUnexpectedResult;
        try std.testing.expectEqual(Atlas.Kind.poly, tile.kind);
        try std.testing.expect(tile.size[0] > 20 and tile.size[1] > 20);
        var colors: std.AutoHashMapUnmanaged(u32, void) = .empty;
        defer colors.deinit(gpa);
        var i: usize = 0;
        while (i < mem.last.?.len) : (i += 4) {
            const px = mem.last.?[i..][0..4];
            try std.testing.expect(px[0] <= px[3] and px[1] <= px[3] and px[2] <= px[3]);
            if (px[3] != 0) try colors.put(gpa, std.mem.readInt(u32, px, .little), {});
        }
        try std.testing.expect(colors.count() > 16);
    }
}

test "files registered under one name are faces of one family" {
    const gpa = std.testing.allocator;
    const bundled = @import("bundled_fonts");
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    fonts.use_system = false;
    // Neither varies: a face of weight 400, and one made to stand for its bold.
    const regular = try fonts.addFamily("Sans", bundled.noto_sans);
    const bold = try fonts.addFamily("sans", bundled.noto_sans_symbols2);
    for ([_]FamilyId{ regular, bold }, [_]u16{ 400, 700 }) |f, w| {
        fonts.families.items[@backingInt(f)].weight = w;
        fonts.families.items[@backingInt(f)].wght = null;
    }
    const heavy = fonts.get(try fonts.font(regular, 600));
    try std.testing.expectEqual(bold, heavy.family);
    try std.testing.expect(!heavy.embolden);
    try std.testing.expectEqual(regular, fonts.get(try fonts.font(bold, 500)).family);
    // One registered later counts too.
    const italic = try fonts.addFamily("Sans", bundled.noto_sans);
    fonts.families.items[@backingInt(italic)].is_italic = true;
    const slanted = fonts.get(try fonts.fontStyled(regular, 400, .italic));
    try std.testing.expectEqual(italic, slanted.family);
    try std.testing.expect(!slanted.oblique);
    try std.testing.expectEqual(regular, fonts.get(try fonts.font(regular, 400)).family);
}

test "an installed family's bold and italic are its own faces" {
    if (builtin.os.tag != .linux) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const fam = try fonts.resolveFamily(&.{"Liberation Sans"}, 400, @fromBackingInt(0));
    if (fonts.families.items.len == 0) return error.SkipZigTest;
    const regular = fonts.get(try fonts.font(fam, 400)).*;
    const bold = fonts.get(try fonts.font(fam, 600)).*;
    try std.testing.expect(!bold.embolden and bold.family != regular.family);
    const italic = fonts.get(try fonts.fontStyled(fam, 400, .italic)).*;
    try std.testing.expect(!italic.oblique and italic.family != regular.family);
    // Named again once one face is there, it still finds the others.
    const again = try fonts.resolveFamily(&.{"Liberation Sans"}, 700, @fromBackingInt(0));
    try std.testing.expect(!fonts.get(try fonts.font(again, 700)).embolden);
}

test "bold a family cannot reach is synthesized by stroking its outlines" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const bundled = @import("bundled_fonts");
    const symbols = try fonts.addFamily("Noto Sans Symbols 2", bundled.noto_sans_symbols2);
    const outfit = try fonts.addFamily("Outfit", bundled.outfit);
    try std.testing.expect(!fonts.get(try fonts.font(outfit, 700)).embolden);
    try std.testing.expect(!fonts.get(try fonts.font(symbols, 500)).embolden);
    const regular = try fonts.font(symbols, 400);
    const bold = try fonts.font(symbols, 700);
    try std.testing.expect(fonts.get(bold).embolden);

    // The outline grows evenly on every side, while the advance stays.
    var shaped: std.ArrayList(Shaped) = .empty;
    defer shaped.deinit(gpa);
    try fonts.shape(regular, "\u{2654}", &.{}, &shaped);
    try fonts.shape(bold, "\u{2654}", &.{}, &shaped);
    try std.testing.expectEqual(shaped.items[0].advance, shaped.items[1].advance);
    var mem: TestAtlas = .{ .gpa = gpa };
    defer if (mem.last) |l| gpa.free(l);
    var ink: [2]f64 = .{ 0, 0 };
    var center: [2][2]f64 = undefined;
    for ([_]FontId{ regular, bold }, 0..) |f, i| {
        const tile = try fonts.glyph(mem.atlas(), f, shaped.items[0].id, 48, 0, 0) orelse return error.TestUnexpectedResult;
        var sum: [2]f64 = .{ 0, 0 };
        for (0..tile.size[1]) |y| for (0..tile.size[0]) |x| {
            const v: f64 = @floatFromInt(mem.last.?[y * tile.size[0] + x]);
            ink[i] += v;
            sum[0] += v * @as(f64, @floatFromInt(@as(i32, tile.origin[0]) + @as(i32, @intCast(x))));
            sum[1] += v * @as(f64, @floatFromInt(@as(i32, tile.origin[1]) + @as(i32, @intCast(y))));
        };
        center[i] = .{ sum[0] / ink[i], sum[1] / ink[i] };
    }
    try std.testing.expect(ink[1] > ink[0] * 11 / 10);
    try std.testing.expectApproxEqAbs(center[0][0], center[1][0], 0.2);
    try std.testing.expectApproxEqAbs(center[0][1], center[1][1], 0.2);
}

test "fontStyled synthesizes oblique for non-italic faces and caches distinct FontIds" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const outfit = try fonts.addFamily("Outfit", @import("bundled_fonts").outfit);
    const normal = try fonts.fontStyled(outfit, 400, .normal);
    const italic = try fonts.fontStyled(outfit, 400, .italic);
    const italic_again = try fonts.fontStyled(outfit, 400, .italic);
    try std.testing.expect(normal != italic);
    try std.testing.expectEqual(italic, italic_again);
    try std.testing.expect(!fonts.get(normal).oblique);
    try std.testing.expect(fonts.get(italic).oblique);

    var shaped: std.ArrayList(Shaped) = .empty;
    defer shaped.deinit(gpa);
    try fonts.shape(italic, "I", &.{}, &shaped);
    var mem: TestAtlas = .{ .gpa = gpa };
    defer if (mem.last) |l| gpa.free(l);
    const tile = try fonts.glyph(mem.atlas(), italic, shaped.items[0].id, 24, 0, 0) orelse return error.TestUnexpectedResult;
    try std.testing.expect(tile.size[0] > 0 and tile.size[1] > 0);
}

test "resolveFamily resolves registered names first and falls back to system font stacks" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const outfit = try fonts.addFamily("Outfit", @import("bundled_fonts").outfit);

    try std.testing.expectEqual(outfit, try fonts.resolveFamily(&.{ "Missing", "Outfit" }, 400, outfit));
    fonts.use_system = false;
    try std.testing.expectEqual(outfit, try fonts.resolveFamily(&.{ "NoSuchFont", "sans-serif" }, 400, outfit));
    try std.testing.expectEqual(@as(?FamilyId, null), try fonts.addSystemDefault());

    fonts.use_system = true;
    _ = try fonts.addSystemDefault();
    // `sans-serif` is the system's own pick, which `system-ui` need not share: Segoe UI and
    // Arial on Windows, SF and Helvetica on macOS, one family under fontconfig.
    if (try fonts.namedSystemFamily("sans-serif", 400)) |sans| {
        try std.testing.expect(sans != outfit);
        try std.testing.expectEqual(sans, try fonts.resolveFamily(&.{ "NoSuchFont", "sans-serif" }, 400, outfit));
    }
}

test "loadMatch handles owned font memory bytes and deduplicates by path and index" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();

    const makeMatch = struct {
        fn f(alloc: std.mem.Allocator) !system.Match {
            return .{
                .family = try alloc.dupe(u8, "OwnedOutfit"),
                .path = try alloc.dupeSentinel(u8, "mem:OwnedOutfit", 0),
                .index = 0,
                .data = try alloc.dupe(u8, @import("bundled_fonts").outfit),
            };
        }
    }.f;

    const f1 = (try fonts.loadMatch(try makeMatch(gpa), null)).?;
    const f2 = (try fonts.loadMatch(try makeMatch(gpa), null)).?;
    try std.testing.expectEqual(f1, f2);

    const font_id = try fonts.font(f1, 400);
    var shaped: std.ArrayList(Shaped) = .empty;
    defer shaped.deinit(gpa);
    try fonts.shape(font_id, "A", &.{}, &shaped);
    try std.testing.expectEqual(@as(usize, 1), shaped.items.len);
}

test "a system lookup opened early finds what one opened when needed does" {
    var early = try Fonts.init(std.testing.allocator);
    defer early.deinit();
    early.openSystemSoon();
    var late = try Fonts.init(std.testing.allocator);
    defer late.deinit();
    const a = try early.addFamily("Outfit", @import("bundled_fonts").outfit);
    const b = try late.addFamily("Outfit", @import("bundled_fonts").outfit);
    const fa = try early.resolveFamily(&.{"monospace"}, 400, a);
    const fb = try late.resolveFamily(&.{"monospace"}, 400, b);
    try std.testing.expectEqual(fa == a, fb == b);
    try std.testing.expectEqualStrings(early.families.items[@backingInt(fa)].name, late.families.items[@backingInt(fb)].name);
    // It came from what the thread prepared, without a lookup on this one.
    if (fa != a) try std.testing.expectEqual(@as(?Prepared, null), early.prepared[2 * prepare_weights.len]);
    // A second call starts nothing.
    early.openSystemSoon();
    try std.testing.expectEqual(@as(?std.Thread, null), early.opening);
}

test "a font whose character tables are damaged has no characters, and does no harm" {
    // ThreadSanitizer sees the longjmp but not the setjmp, and gives up.
    if (builtin.sanitize_thread) return error.SkipZigTest;
    const gpa = std.testing.allocator;
    const bytes = try gpa.dupe(u8, @import("bundled_fonts").outfit);
    defer gpa.free(bytes);
    const tables = std.mem.readInt(u16, bytes[4..6], .big);
    const cmap = for (0..tables) |i| {
        const entry = bytes[12 + 16 * i ..][0..16];
        if (std.mem.eql(u8, entry[0..4], "cmap")) break std.mem.readInt(u32, entry[8..12], .big);
    } else return error.NoTable;
    // Every subtable says it holds more than the file does. FreeType leaves each by longjmp.
    for (0..std.mem.readInt(u16, bytes[cmap + 2 ..][0..2], .big)) |i| {
        const at = cmap + std.mem.readInt(u32, bytes[cmap + 4 + 8 * i + 4 ..][0..4], .big);
        const wide = std.mem.readInt(u16, bytes[at..][0..2], .big) >= 8;
        @memset(bytes[at + @as(u32, if (wide) 12 else 6) ..][0..2], 0xff);
    }
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    fonts.use_system = false;
    const f = try fonts.font(try fonts.addFamily("Damaged", bytes), 400);
    try std.testing.expect(!fonts.has(f, 'a'));
}

test "a glyph's outline as path data, scaled, placed and y down" {
    var fonts = try Fonts.init(std.testing.allocator);
    defer fonts.deinit();
    const outfit = try fonts.font(try fonts.addFamily("Outfit", @import("bundled_fonts").outfit), 400);
    var gid: c.hb_codepoint_t = 0;
    try std.testing.expect(c.hb_font_get_nominal_glyph(fonts.get(outfit).hb, 'l', &gid) != 0);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(std.testing.allocator);
    try fonts.outlinePath(std.testing.allocator, outfit, gid, 20, .{ 100, 50 }, &out);
    try std.testing.expect(std.mem.startsWith(u8, out.items, "M"));
    try std.testing.expect(std.mem.endsWith(u8, out.items, "Z"));
    // An `l` stands on the baseline and reaches up most of an em, a little right of the origin.
    var path: @import("scene").Path = .{};
    defer path.deinit(std.testing.allocator);
    try @import("scene").svg.parse(std.testing.allocator, out.items, &path);
    var lo: [2]f32 = .{ std.math.inf(f32), std.math.inf(f32) };
    var hi: [2]f32 = .{ -std.math.inf(f32), -std.math.inf(f32) };
    for (path.points.items) |pt| for (0..2) |i| {
        lo[i] = @min(lo[i], pt[i]);
        hi[i] = @max(hi[i], pt[i]);
    };
    try std.testing.expect(lo[0] > 100 and lo[0] < 105);
    try std.testing.expect(@abs(hi[1] - 50) < 0.5);
    try std.testing.expect(hi[1] - lo[1] > 12 and hi[1] - lo[1] < 20);
    // A space has none.
    try std.testing.expect(c.hb_font_get_nominal_glyph(fonts.get(outfit).hb, ' ', &gid) != 0);
    out.clearRetainingCapacity();
    try fonts.outlinePath(std.testing.allocator, outfit, gid, 20, .{ 0, 0 }, &out);
    try std.testing.expectEqual(@as(usize, 0), out.items.len);
}

test "glyphs with no pixels are remembered, not loaded again" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    const f = try fonts.font(try fonts.addFamily("Outfit", @import("bundled_fonts").outfit), 400);
    var shaped: std.ArrayList(Shaped) = .empty;
    defer shaped.deinit(gpa);
    try fonts.shape(f, " a", &.{}, &shaped);
    var mem: TestAtlas = .{ .gpa = gpa };
    defer if (mem.last) |l| gpa.free(l);
    for (0..3) |_| try std.testing.expectEqual(@as(?Atlas.Tile, null), try fonts.glyph(mem.atlas(), f, shaped.items[0].id, 16, 0, 0));
    try std.testing.expectEqual(@as(u32, 1), fonts.blank.count());
    // Glyphs with pixels go to the atlas as before.
    try std.testing.expect(try fonts.glyph(mem.atlas(), f, shaped.items[1].id, 16, 0, 0) != null);
    try std.testing.expectEqual(@as(u32, 1), fonts.blank.count());
}

test "openSystemSoon followed immediately by finishOpening and deinit joins cleanly" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    fonts.openSystemSoon();
    fonts.finishOpening();
    try std.testing.expectEqual(@as(?std.Thread, null), fonts.opening);
    fonts.deinit();

    var fonts2 = try Fonts.init(gpa);
    fonts2.openSystemSoon();
    fonts2.deinit();
}

test "text of an absurd size draws nothing" {
    const gpa = std.testing.allocator;
    var fonts = try Fonts.init(gpa);
    defer fonts.deinit();
    var mem: TestAtlas = .{ .gpa = gpa };
    defer if (mem.last) |l| gpa.free(l);
    const id = try fonts.font(try fonts.addFamily("Outfit", @import("bundled_fonts").outfit), 400);
    for ([_]f32{ 0, -4, 9000, 1e9, std.math.inf(f32), std.math.nan(f32) }) |px|
        try std.testing.expectEqual(null, try fonts.glyph(mem.atlas(), id, 40, px, 0, 0));
}
