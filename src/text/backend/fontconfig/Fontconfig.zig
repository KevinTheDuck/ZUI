//! fontconfig, asked the way Chromium on Linux asks it: a named family must match exactly, while
//! a generic one (`sans-serif`, `system-ui`) takes what fontconfig picks; a character gets the
//! first TrueType or CFF file with it among all fonts, sorted once for the locale
//! (`gfx::GetFallbackFontForChar`). Loaded at run time, so it is optional.

const std = @import("std");
const system = @import("../../system.zig");
const Match = system.Match;
const Kind = system.Kind;

const Fontconfig = @This();

config: *Config,
fn_: Fns,
locale_buf: [32]u8 = undefined,
locale_len: u8 = 0,
/// All fonts sorted for the text locale and for the emoji script, made on first use.
sorted: [2]?*FontSet = .{ null, null },
/// Whether each was asked for: one fontconfig could not make is not asked for again.
asked: [2]bool = .{ false, false },

const Fns = struct {
    FcConfigReference: *const fn (?*Config) callconv(.c) ?*Config,
    FcConfigDestroy: *const fn (*Config) callconv(.c) void,
    FcPatternCreate: *const fn () callconv(.c) ?*Pattern,
    FcPatternDestroy: *const fn (*Pattern) callconv(.c) void,
    FcPatternAddBool: *const fn (*Pattern, [*:0]const u8, c_int) callconv(.c) c_int,
    FcPatternGetString: *const fn (*Pattern, [*:0]const u8, c_int, *?[*:0]const u8) callconv(.c) c_int,
    FcPatternGetInteger: *const fn (*Pattern, [*:0]const u8, c_int, *c_int) callconv(.c) c_int,
    FcPatternGetCharSet: *const fn (*Pattern, [*:0]const u8, c_int, *?*CharSet) callconv(.c) c_int,
    FcCharSetHasChar: *const fn (*CharSet, u32) callconv(.c) c_int,
    FcConfigSubstitute: *const fn (*Config, *Pattern, c_int) callconv(.c) c_int,
    FcDefaultSubstitute: *const fn (*Pattern) callconv(.c) void,
    FcFontSort: *const fn (*Config, *Pattern, c_int, ?*?*CharSet, *c_int) callconv(.c) ?*FontSet,
    FcFontSetDestroy: *const fn (*FontSet) callconv(.c) void,
    FcFontMatch: *const fn (*Config, *Pattern, *c_int) callconv(.c) ?*Pattern,
    FcPatternAddString: *const fn (*Pattern, [*:0]const u8, [*:0]const u8) callconv(.c) c_int,
    FcPatternAddInteger: *const fn (*Pattern, [*:0]const u8, c_int) callconv(.c) c_int,
    FcWeightFromOpenType: *const fn (c_int) callconv(.c) c_int,
};

pub fn open() ?Fontconfig {
    var lib = std.DynLib.open("libfontconfig.so.1") catch return null;
    var fns: Fns = undefined;
    inline for (@typeInfo(Fns).@"struct".field_names) |name| {
        @field(fns, name) = lib.lookup(@FieldType(Fns, name), name) orelse {
            lib.close();
            return null;
        };
    }
    // The process's own configuration, loaded by the first to ask. fontconfig uses it anyway,
    // so one apart would read every font twice.
    const config = fns.FcConfigReference(null) orelse return null;
    var self: Fontconfig = .{ .config = config, .fn_ = fns };
    self.initLocale();
    return self;
}

// Read while the caller of `open` holds the environment's lock.
extern "c" fn getenv(name: [*:0]const u8) ?[*:0]const u8;

fn initLocale(self: *Fontconfig) void {
    for ([_][*:0]const u8{ "LC_ALL", "LC_CTYPE", "LANG" }) |env_name| {
        if (getenv(env_name)) |raw| {
            if (parseLocale(std.mem.span(raw), &self.locale_buf)) |tag| {
                self.locale_len = @intCast(tag.len);
                return;
            }
        }
    }
    const fallback = "en-US";
    @memcpy(self.locale_buf[0..fallback.len], fallback);
    self.locale_buf[fallback.len] = 0;
    self.locale_len = fallback.len;
}

fn textLocale(self: *const Fontconfig) [*:0]const u8 {
    if (self.locale_len == 0) return "en-US";
    return @ptrCast(&self.locale_buf);
}

/// Normalizes a POSIX locale (e.g. `ja_JP.UTF-8@variant`) into a BCP-47 tag (`ja-JP`).
pub fn parseLocale(raw: []const u8, buf: *[32]u8) ?[:0]const u8 {
    var s = std.mem.trim(u8, raw, " \t\r\n");
    if (std.mem.indexOfAny(u8, s, ".@")) |i| s = s[0..i];
    if (s.len == 0 or s.len >= buf.len) return null;
    if (std.ascii.eqlIgnoreCase(s, "c") or std.ascii.eqlIgnoreCase(s, "posix")) return null;
    for (s, 0..) |ch, i| {
        if (ch == '_') {
            buf[i] = '-';
        } else if (std.ascii.isAlphanumeric(ch) or ch == '-') {
            buf[i] = ch;
        } else return null;
    }
    buf[s.len] = 0;
    return buf[0..s.len :0];
}

/// The library stays loaded: what it keeps for the process would be lost with it, and loaded
/// again by the next to open it.
pub fn close(self: *Fontconfig) void {
    for (self.sorted) |set| if (set) |x| self.fn_.FcFontSetDestroy(x);
    self.fn_.FcConfigDestroy(self.config);
}

/// Emoji, as text or not, are asked for in the emoji script, which ranks color emoji fonts first,
/// as Chromium does.
/// Chromium asks fontconfig per character regardless of weight.
pub fn find(self: *Fontconfig, gpa: std.mem.Allocator, cp: u21, kind: Kind, _: u16) !?Match {
    const f = &self.fn_;
    const set = try self.sortedFor(kind != .text) orelse return null;
    const fonts = set.fonts orelse return null;
    for (fonts[0..@intCast(@max(0, set.nfont))]) |font| {
        if (!self.usable(font)) continue;
        var cs: ?*CharSet = null;
        if (f.FcPatternGetCharSet(font, "charset", 0, &cs) != result_match) continue;
        if (f.FcCharSetHasChar(cs.?, cp) == 0) continue;
        return self.match(gpa, font);
    }
    return null;
}

fn sortedFor(self: *Fontconfig, emoji: bool) !?*FontSet {
    const slot = &self.sorted[@intFromBool(emoji)];
    if (slot.* != null or self.asked[@intFromBool(emoji)]) return slot.*;
    const f = &self.fn_;
    const pattern = f.FcPatternCreate() orelse return error.OutOfMemory;
    defer f.FcPatternDestroy(pattern);
    const lang: [*:0]const u8 = if (emoji) "und-Zsye" else self.textLocale();
    _ = f.FcPatternAddString(pattern, "lang", lang);
    _ = f.FcPatternAddBool(pattern, "scalable", 1);
    _ = f.FcConfigSubstitute(self.config, pattern, match_pattern);
    f.FcDefaultSubstitute(pattern);
    var result: c_int = 0;
    self.asked[@intFromBool(emoji)] = true;
    slot.* = f.FcFontSort(self.config, pattern, 0, null, &result);
    return slot.*;
}

/// The installed family `name` at `weight` (100–900), or what fontconfig picks for a generic.
pub fn family(self: *Fontconfig, gpa: std.mem.Allocator, name: []const u8, weight: u16, italic: bool) !?Match {
    const f = &self.fn_;
    const z = try gpa.dupeSentinel(u8, name, 0);
    defer gpa.free(z);
    const pattern = f.FcPatternCreate() orelse return error.OutOfMemory;
    defer f.FcPatternDestroy(pattern);
    _ = f.FcPatternAddString(pattern, "family", z);
    _ = f.FcPatternAddInteger(pattern, "weight", f.FcWeightFromOpenType(weight));
    // FC_SLANT_ITALIC
    if (italic) _ = f.FcPatternAddInteger(pattern, "slant", 100);
    _ = f.FcPatternAddBool(pattern, "scalable", 1);
    _ = f.FcConfigSubstitute(self.config, pattern, match_pattern);
    f.FcDefaultSubstitute(pattern);
    var result: c_int = 0;
    const font = f.FcFontMatch(self.config, pattern, &result) orelse return null;
    defer f.FcPatternDestroy(font);
    if (!self.usable(font)) return null;
    if (!system.generic(name)) {
        var i: c_int = 0;
        while (true) : (i += 1) {
            var fam: ?[*:0]const u8 = null;
            if (f.FcPatternGetString(font, "family", i, &fam) != result_match) return null;
            if (std.ascii.eqlIgnoreCase(std.mem.span(fam.?), name)) break;
        }
    }
    return try self.match(gpa, font);
}

fn usable(self: *Fontconfig, font: *Pattern) bool {
    const f = &self.fn_;
    var format: ?[*:0]const u8 = null;
    if (f.FcPatternGetString(font, "fontformat", 0, &format) != result_match) return false;
    const fmt = std.mem.span(format.?);
    return std.mem.eql(u8, fmt, "TrueType") or std.mem.eql(u8, fmt, "CFF");
}

fn match(self: *Fontconfig, gpa: std.mem.Allocator, font: *Pattern) !?Match {
    const f = &self.fn_;
    var file: ?[*:0]const u8 = null;
    if (f.FcPatternGetString(font, "file", 0, &file) != result_match) return null;
    var fam: ?[*:0]const u8 = null;
    if (f.FcPatternGetString(font, "family", 0, &fam) != result_match) return null;
    var index: c_int = 0;
    _ = f.FcPatternGetInteger(font, "index", 0, &index);
    const name = try gpa.dupe(u8, std.mem.span(fam.?));
    errdefer gpa.free(name);
    return .{
        .family = name,
        .path = try gpa.dupeSentinel(u8, std.mem.span(file.?), 0),
        // Named instances of variable fonts are in the high bits.
        .index = @intCast(index & 0xffff),
    };
}

const Pattern = opaque {};
const CharSet = opaque {};
const Config = opaque {};
const FontSet = extern struct {
    nfont: c_int,
    sfont: c_int,
    fonts: ?[*]*Pattern,
};
const match_pattern = 0;
const result_match = 0;

test "parseLocale normalizes POSIX locales and rejects C/POSIX" {
    var buf: [32]u8 = undefined;
    try std.testing.expectEqualStrings("ja-JP", parseLocale("ja_JP.UTF-8", &buf).?);
    try std.testing.expectEqualStrings("sr-RS", parseLocale("sr_RS.utf8@latin", &buf).?);
    try std.testing.expectEqualStrings("fr", parseLocale(" fr ", &buf).?);
    try std.testing.expectEqual(@as(?[:0]const u8, null), parseLocale("C.UTF-8", &buf));
    try std.testing.expectEqual(@as(?[:0]const u8, null), parseLocale("POSIX", &buf));
    try std.testing.expectEqual(@as(?[:0]const u8, null), parseLocale("", &buf));
}
