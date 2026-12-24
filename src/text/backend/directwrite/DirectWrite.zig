//! DirectWrite, asked the way Chromium on Windows asks it. A character first tries Chromium's
//! hardcoded families (`hardcoded.zig`), then DirectWrite's system fallback (`MapCharacters`), the
//! path Skia's `matchFamilyStyleCharacter` takes. A family is the system collection's face nearest
//! the weight; generics take Chromium's defaults, and `system-ui` the system's message font.
//! DirectWrite and user32 ship with every Windows; their COM interfaces are declared here by
//! vtable slot.

const std = @import("std");
const system = @import("../../system.zig");
const hardcoded = @import("hardcoded.zig");
const Match = system.Match;
const Kind = system.Kind;

const DirectWrite = @This();

factory: *Com,
collection: *Com,
fallback: *Com,

const HRESULT = i32;
const Guid = extern struct { a: u32, b: u16, c: u16, d: [8]u8 };

/// Any COM interface: a pointer to its table of methods, called by slot.
const Com = extern struct {
    vtbl: [*]const *const anyopaque,

    fn method(self: *Com, comptime slot: usize, comptime F: type) *const F {
        return @ptrCast(self.vtbl[slot]);
    }

    fn release(self: *Com) void {
        _ = self.method(2, fn (*Com) callconv(.winapi) u32)(self);
    }
};

const iid_factory2: Guid = .{ .a = 0x0439fc60, .b = 0xca44, .c = 0x4994, .d = .{ 0x8d, 0xee, 0x3a, 0x9a, 0xf7, 0xb7, 0x32, 0xec } };
const iid_local_loader: Guid = .{ .a = 0xb2d9f3ec, .b = 0xc9fe, .c = 0x4a11, .d = .{ 0xa2, 0xec, 0xd8, 0x62, 0x08, 0xf7, 0xc0, 0xa2 } };
const iid_unknown: Guid = .{ .a = 0, .b = 0, .c = 0, .d = .{ 0xc0, 0, 0, 0, 0, 0, 0, 0x46 } };
const iid_analysis_source: Guid = .{ .a = 0x688e1a58, .b = 0x5094, .c = 0x47c8, .d = .{ 0xad, 0xc8, 0xfb, 0xce, 0xa6, 0x0a, 0xe9, 0x2b } };

const style_normal = 0;
const style_italic = 2;
const stretch_normal = 5;

extern "dwrite" fn DWriteCreateFactory(kind: u32, iid: *const Guid, factory: *?*Com) callconv(.winapi) HRESULT;
extern "user32" fn SystemParametersInfoW(action: u32, param: u32, out: *anyopaque, flags: u32) callconv(.winapi) i32;

pub fn open() ?DirectWrite {
    var factory: ?*Com = null;
    // DWRITE_FACTORY_TYPE_SHARED; IDWriteFactory2 has the system fallback (Windows 8.1).
    if (DWriteCreateFactory(0, &iid_factory2, &factory) < 0 or factory == null) return null;
    const f = factory.?;
    var collection: ?*Com = null;
    if (f.method(3, fn (*Com, *?*Com, i32) callconv(.winapi) HRESULT)(f, &collection, 0) < 0 or collection == null) {
        f.release();
        return null;
    }
    var fallback: ?*Com = null;
    if (f.method(26, fn (*Com, *?*Com) callconv(.winapi) HRESULT)(f, &fallback) < 0 or fallback == null) {
        collection.?.release();
        f.release();
        return null;
    }
    return .{ .factory = f, .collection = collection.?, .fallback = fallback.? };
}

pub fn close(self: *DirectWrite) void {
    self.fallback.release();
    self.collection.release();
    self.factory.release();
}

pub fn find(self: *DirectWrite, gpa: std.mem.Allocator, cp: u21, kind: Kind, weight: u16) error{OutOfMemory}!?Match {
    const choice = hardcoded.choose(cp, kind);
    lists: for (choice.lists) |list| {
        for (list) |name| {
            const f = try self.font(gpa, name, weight, false) orelse continue;
            defer f.release();
            if (hasChar(f, cp)) return try match(gpa, f);
            break :lists;
        }
    }
    for (choice.wide) |name| {
        const f = try self.font(gpa, name, weight, false) orelse continue;
        defer f.release();
        if (hasChar(f, cp)) return try match(gpa, f);
    }
    const f = self.mapCharacter(cp, weight) orelse return null;
    defer f.release();
    return if (hasChar(f, cp)) try match(gpa, f) else null;
}

/// The installed family `name` at the face nearest `weight` (100–900), or Chromium's default
/// for a generic.
pub fn family(self: *DirectWrite, gpa: std.mem.Allocator, name: []const u8, weight: u16, italic: bool) error{OutOfMemory}!?Match {
    var ui: [96]u8 = undefined;
    const real = if (std.ascii.eqlIgnoreCase(name, "system-ui")) messageFont(&ui) else genericFamily(name) orelse name;
    const f = try self.font(gpa, real, weight, italic) orelse return null;
    defer f.release();
    return try match(gpa, f);
}

/// Chromium's default fonts on Windows for the generic families; ClearType's Consolas for
/// monospace.
fn genericFamily(name: []const u8) ?[]const u8 {
    const map = [_][2][]const u8{
        .{ "sans-serif", "Arial" },      .{ "serif", "Times New Roman" }, .{ "monospace", "Consolas" },
        .{ "cursive", "Comic Sans MS" }, .{ "fantasy", "Impact" },
    };
    for (map) |m| if (std.ascii.eqlIgnoreCase(name, m[0])) return m[1];
    return null;
}

const LogFont = extern struct {
    height: i32,
    width: i32,
    escapement: i32,
    orientation: i32,
    weight: i32,
    flags: [8]u8,
    face: [32]u16,
};

const NonClientMetrics = extern struct {
    size: u32,
    border: i32,
    scroll_width: i32,
    scroll_height: i32,
    caption_width: i32,
    caption_height: i32,
    caption_font: LogFont,
    small_caption_width: i32,
    small_caption_height: i32,
    small_caption_font: LogFont,
    menu_width: i32,
    menu_height: i32,
    menu_font: LogFont,
    status_font: LogFont,
    message_font: LogFont,
    padded_border: i32,
};

/// The system's message font, which Chromium draws `system-ui` with; Segoe UI if unknown.
fn messageFont(buf: *[96]u8) []const u8 {
    const fallback = "Segoe UI";
    var m: NonClientMetrics = undefined;
    m.size = @sizeOf(NonClientMetrics);
    // SPI_GETNONCLIENTMETRICS
    if (SystemParametersInfoW(0x29, m.size, &m, 0) == 0) return fallback;
    const face = std.mem.sliceTo(&m.message_font.face, 0);
    const n = std.unicode.utf16LeToUtf8(buf, face) catch return fallback;
    return buf[0..n];
}

/// The face of installed family `name` nearest `weight`, of normal width.
fn font(self: *DirectWrite, gpa: std.mem.Allocator, name: []const u8, weight: u16, italic: bool) error{OutOfMemory}!?*Com {
    const wide = std.unicode.utf8ToUtf16LeAllocZ(gpa, name) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
    defer gpa.free(wide);
    var index: u32 = 0;
    var exists: i32 = 0;
    const c = self.collection;
    if (c.method(5, fn (*Com, [*:0]const u16, *u32, *i32) callconv(.winapi) HRESULT)(c, wide.ptr, &index, &exists) < 0 or exists == 0) return null;
    var fam: ?*Com = null;
    if (c.method(4, fn (*Com, u32, *?*Com) callconv(.winapi) HRESULT)(c, index, &fam) < 0 or fam == null) return null;
    defer fam.?.release();
    var out: ?*Com = null;
    if (fam.?.method(7, fn (*Com, u32, u32, u32, *?*Com) callconv(.winapi) HRESULT)(fam.?, faceWeight(weight), stretch_normal, if (italic) style_italic else style_normal, &out) < 0) return null;
    return out;
}

/// What DirectWrite takes for a weight; it refuses any other.
fn faceWeight(weight: u16) u32 {
    return std.math.clamp(weight, 1, 999);
}

fn hasChar(f: *Com, cp: u21) bool {
    var has: i32 = 0;
    return f.method(12, fn (*Com, u32, *i32) callconv(.winapi) HRESULT)(f, cp, &has) >= 0 and has != 0;
}

/// DirectWrite's system fallback for one character, from no base family, in US English.
fn mapCharacter(self: *DirectWrite, cp: u21, weight: u16) ?*Com {
    var source: Source = .{};
    source.len = @intCast(std.unicode.utf16CodepointSequenceLength(cp) catch return null);
    if (source.len == 1) source.text[0] = @intCast(cp) else {
        const high: u16 = @intCast(0xD800 + ((cp - 0x10000) >> 10));
        const low: u16 = @intCast(0xDC00 + ((cp - 0x10000) & 0x3FF));
        source.text = .{ high, low };
    }
    var mapped_len: u32 = 0;
    var mapped: ?*Com = null;
    var scale: f32 = 1;
    const fb = self.fallback;
    const Map = fn (*Com, *Source, u32, u32, *Com, ?[*:0]const u16, u32, u32, u32, *u32, *?*Com, *f32) callconv(.winapi) HRESULT;
    if (fb.method(3, Map)(fb, &source, 0, source.len, self.collection, null, faceWeight(weight), style_normal, stretch_normal, &mapped_len, &mapped, &scale) < 0) return null;
    return mapped;
}

/// The text DirectWrite's fallback reads: one character, left to right, in US English.
const Source = extern struct {
    vtbl: *const [8]*const anyopaque = &source_vtbl,
    text: [2]u16 = .{ 0, 0 },
    len: u32 = 0,

    const locale = std.unicode.utf8ToUtf16LeStringLiteral("en-us");

    fn queryInterface(self: *Source, iid: *const Guid, out: *?*anyopaque) callconv(.winapi) HRESULT {
        if (std.meta.eql(iid.*, iid_unknown) or std.meta.eql(iid.*, iid_analysis_source)) {
            out.* = self;
            return 0;
        }
        out.* = null;
        return @bitCast(@as(u32, 0x80004002));
    }
    fn addRef(_: *Source) callconv(.winapi) u32 {
        return 1;
    }
    fn release(_: *Source) callconv(.winapi) u32 {
        return 1;
    }
    fn textAt(self: *Source, pos: u32, text: *?[*]const u16, len: *u32) callconv(.winapi) HRESULT {
        if (pos < self.len) {
            text.* = self.text[pos..].ptr;
            len.* = self.len - pos;
        } else {
            text.* = null;
            len.* = 0;
        }
        return 0;
    }
    fn textBefore(self: *Source, pos: u32, text: *?[*]const u16, len: *u32) callconv(.winapi) HRESULT {
        if (pos > 0 and pos <= self.len) {
            text.* = &self.text;
            len.* = pos;
        } else {
            text.* = null;
            len.* = 0;
        }
        return 0;
    }
    fn direction(_: *Source) callconv(.winapi) u32 {
        return 0;
    }
    fn localeName(self: *Source, pos: u32, len: *u32, name: *?[*:0]const u16) callconv(.winapi) HRESULT {
        len.* = self.len -| pos;
        name.* = locale;
        return 0;
    }
    fn numberSubstitution(self: *Source, pos: u32, len: *u32, sub: *?*anyopaque) callconv(.winapi) HRESULT {
        len.* = self.len -| pos;
        sub.* = null;
        return 0;
    }
};

const source_vtbl = [8]*const anyopaque{
    &Source.queryInterface, &Source.addRef,    &Source.release,    &Source.textAt,
    &Source.textBefore,     &Source.direction, &Source.localeName, &Source.numberSubstitution,
};

/// The file of `font`, its stream bytes, and its face index and family's English name.
fn match(gpa: std.mem.Allocator, f: *Com) error{OutOfMemory}!?Match {
    var face: ?*Com = null;
    if (f.method(13, fn (*Com, *?*Com) callconv(.winapi) HRESULT)(f, &face) < 0 or face == null) return null;
    defer face.?.release();
    const GetFiles = fn (*Com, *u32, ?[*]?*Com) callconv(.winapi) HRESULT;
    var count: u32 = 0;
    if (face.?.method(4, GetFiles)(face.?, &count, null) < 0 or count == 0) return null;
    var files: [4]?*Com = @splat(null);
    count = @min(count, files.len);
    if (face.?.method(4, GetFiles)(face.?, &count, &files) < 0) return null;
    defer for (files[0..count]) |file| if (file) |x| x.release();
    const file = files[0] orelse return null;
    const index = face.?.method(5, fn (*Com) callconv(.winapi) u32)(face.?);

    var key: ?*const anyopaque = null;
    var key_size: u32 = 0;
    if (file.method(3, fn (*Com, *?*const anyopaque, *u32) callconv(.winapi) HRESULT)(file, &key, &key_size) < 0) return null;
    var loader: ?*Com = null;
    if (file.method(4, fn (*Com, *?*Com) callconv(.winapi) HRESULT)(file, &loader) < 0 or loader == null) return null;
    defer loader.?.release();

    const data = try readStream(gpa, loader.?, key, key_size) orelse return null;
    errdefer gpa.free(data);

    const name = try familyName(gpa, f) orelse return null;
    errdefer gpa.free(name);

    const path = (try localPath(gpa, loader.?, key, key_size)) orelse
        try std.fmt.allocPrintSentinel(gpa, "dwrite:{s}:{d}", .{ name, index }, 0);
    errdefer gpa.free(path);

    return .{ .family = name, .path = path, .index = index, .data = data };
}

fn readStream(gpa: std.mem.Allocator, loader: *Com, key: ?*const anyopaque, key_size: u32) error{OutOfMemory}!?[]u8 {
    // IDWriteFontFileLoader::CreateStreamFromKey (slot 3) -> IDWriteFontFileStream.
    var stream_opt: ?*Com = null;
    if (loader.method(3, fn (*Com, ?*const anyopaque, u32, *?*Com) callconv(.winapi) HRESULT)(loader, key, key_size, &stream_opt) < 0 or stream_opt == null) return null;
    const stream = stream_opt.?;
    defer stream.release();

    var file_size: u64 = 0;
    if (stream.method(5, fn (*Com, *u64) callconv(.winapi) HRESULT)(stream, &file_size) < 0) return null;
    if (file_size == 0 or file_size > 256 * 1024 * 1024) return null;

    var start: ?*const anyopaque = null;
    var frag_ctx: ?*anyopaque = null;
    if (stream.method(3, fn (*Com, *?*const anyopaque, u64, u64, *?*anyopaque) callconv(.winapi) HRESULT)(stream, &start, 0, file_size, &frag_ctx) < 0 or start == null) return null;
    defer stream.method(4, fn (*Com, ?*anyopaque) callconv(.winapi) void)(stream, frag_ctx);

    const len: usize = @intCast(file_size);
    const out = try gpa.alloc(u8, len);
    @memcpy(out, @as([*]const u8, @ptrCast(start.?))[0..len]);
    return out;
}

fn localPath(gpa: std.mem.Allocator, loader: *Com, key: ?*const anyopaque, key_size: u32) error{OutOfMemory}!?[:0]u8 {
    var local: ?*Com = null;
    if (loader.method(0, fn (*Com, *const Guid, *?*Com) callconv(.winapi) HRESULT)(loader, &iid_local_loader, &local) < 0 or local == null) return null;
    defer local.?.release();
    var path_len: u32 = 0;
    if (local.?.method(4, fn (*Com, ?*const anyopaque, u32, *u32) callconv(.winapi) HRESULT)(local.?, key, key_size, &path_len) < 0) return null;
    const wide_path = try gpa.alloc(u16, path_len + 1);
    defer gpa.free(wide_path);
    if (local.?.method(5, fn (*Com, ?*const anyopaque, u32, [*]u16, u32) callconv(.winapi) HRESULT)(local.?, key, key_size, wide_path.ptr, path_len + 1) < 0) return null;
    return std.unicode.utf16LeToUtf8AllocZ(gpa, wide_path[0..path_len]) catch |err| switch (err) {
        error.OutOfMemory => return error.OutOfMemory,
        else => return null,
    };
}

fn familyName(gpa: std.mem.Allocator, f: *Com) error{OutOfMemory}!?[]u8 {
    var fam: ?*Com = null;
    if (f.method(3, fn (*Com, *?*Com) callconv(.winapi) HRESULT)(f, &fam) < 0 or fam == null) return null;
    defer fam.?.release();
    var names: ?*Com = null;
    if (fam.?.method(6, fn (*Com, *?*Com) callconv(.winapi) HRESULT)(fam.?, &names) < 0 or names == null) return null;
    const n = names.?;
    defer n.release();
    var index: u32 = 0;
    var exists: i32 = 0;
    const en = std.unicode.utf8ToUtf16LeStringLiteral("en-us");
    if (n.method(4, fn (*Com, [*:0]const u16, *u32, *i32) callconv(.winapi) HRESULT)(n, en, &index, &exists) < 0 or exists == 0) index = 0;
    var len: u32 = 0;
    if (n.method(7, fn (*Com, u32, *u32) callconv(.winapi) HRESULT)(n, index, &len) < 0) return null;
    const wide = try gpa.alloc(u16, len + 1);
    defer gpa.free(wide);
    if (n.method(8, fn (*Com, u32, [*]u16, u32) callconv(.winapi) HRESULT)(n, index, wide.ptr, len + 1) < 0) return null;
    return std.unicode.utf16LeToUtf8Alloc(gpa, wide[0..len]) catch |err| switch (err) {
        error.OutOfMemory => error.OutOfMemory,
        else => null,
    };
}
