//! Glyphs into the atlas: coverage at the four positions within a pixel, blurred for shadows, and in color from
//! bitmaps, layers and gradients; and as outlines.

const std = @import("std");
const c = @import("fonts");
const Atlas = @import("scene").Atlas;
const gamma = @import("gamma.zig");
const Color = @import("core").Color;
const png = @import("core").png;
const Fonts = @import("Fonts.zig");

const Error = Fonts.Error;
const Font = Fonts.Font;
const FontId = Fonts.FontId;
const boldStroke = Fonts.boldStroke;
const has_drawn = Fonts.has_drawn;
const howDrawn = Fonts.howDrawn;
const load_no_bitmap = Fonts.load_no_bitmap;
const load_no_hinting = Fonts.load_no_hinting;
const load_no_scale = Fonts.load_no_scale;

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
        return colorGlyph(self, atlas, f, id, gid, px, sub);
    const bm = try coverage(self, f, gid, px, sub) orelse {
        try self.blank.put(self.gpa, key.id, {});
        return null;
    };
    defer self.gpa.free(bm.pixels);
    if (self.gamma_tables[lum] == null) self.gamma_tables[lum] = gamma.table(lum);
    const correct = &self.gamma_tables[lum].?;
    for (bm.pixels) |*v| v.* = correct[v.*];
    return insertGlyph(atlas, key, bm);
}

pub const TextLevel = struct { color: Color = .black, level: u8 = 0 };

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
    const bm = try coverage(self, f, gid, px, sub) orelse {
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
        const painted = (try paintGlyph(self, f, gid, px)) orelse return null;
        defer self.gpa.free(painted.pixels);
        return insertColor(atlas, key, painted.w, painted.h, painted.pixels, .{ @intFromFloat(painted.left), @intFromFloat(-painted.top) });
    }

    const shift = @as(f32, @floatFromInt(sub)) / subpixel_steps;
    const strike = strikeFor(self, id, px) orelse px;
    if (!(strike > 0)) return null;
    const bitmap = (try colorBitmap(self, f, gid, strike, px)) orelse return null;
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

const Shaped = Fonts.Shaped;
const TestAtlas = Fonts.TestAtlas;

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
