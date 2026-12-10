//! System fonts, by family name and for characters no registered family has. On Linux it asks
//! fontconfig the way Chromium does: a named family must match exactly, while a generic one
//! (`sans-serif`, `system-ui`) takes what fontconfig picks; a character gets the first TrueType or
//! CFF file with it among the fonts sorted for a pattern of just that character
//! (`gfx::GetFallbackFontForChar`). fontconfig is loaded at run time, so it is optional. Other
//! systems find nothing yet.

const std = @import("std");
const builtin = @import("builtin");

pub const Match = struct {
    /// Owned by the caller.
    family: []u8,
    path: [:0]u8,
    index: u32,
    bold: bool,
};

pub const Lookup = if (builtin.os.tag == .linux) Fontconfig else None;

const None = struct {
    pub fn open() ?None {
        return null;
    }
    pub fn close(_: *None) void {}
    pub fn find(_: *None, _: std.mem.Allocator, _: u21) !?Match {
        return null;
    }
    pub fn family(_: *None, _: std.mem.Allocator, _: []const u8, _: u16) !?Match {
        return null;
    }
};

const Pattern = opaque {};
const CharSet = opaque {};
const Config = opaque {};
const FontSet = extern struct {
    nfont: c_int,
    sfont: c_int,
    fonts: [*]*Pattern,
};
const match_pattern = 0;
const result_match = 0;
const weight_medium = 100;

const Fontconfig = struct {
    lib: std.DynLib,
    config: *Config,
    fn_: Fns,

    const Fns = struct {
        FcInitLoadConfigAndFonts: *const fn () callconv(.c) ?*Config,
        FcConfigDestroy: *const fn (*Config) callconv(.c) void,
        FcPatternCreate: *const fn () callconv(.c) ?*Pattern,
        FcPatternDestroy: *const fn (*Pattern) callconv(.c) void,
        FcPatternAddCharSet: *const fn (*Pattern, [*:0]const u8, *CharSet) callconv(.c) c_int,
        FcPatternAddBool: *const fn (*Pattern, [*:0]const u8, c_int) callconv(.c) c_int,
        FcPatternGetString: *const fn (*Pattern, [*:0]const u8, c_int, *?[*:0]const u8) callconv(.c) c_int,
        FcPatternGetInteger: *const fn (*Pattern, [*:0]const u8, c_int, *c_int) callconv(.c) c_int,
        FcPatternGetBool: *const fn (*Pattern, [*:0]const u8, c_int, *c_int) callconv(.c) c_int,
        FcPatternGetCharSet: *const fn (*Pattern, [*:0]const u8, c_int, *?*CharSet) callconv(.c) c_int,
        FcCharSetCreate: *const fn () callconv(.c) ?*CharSet,
        FcCharSetDestroy: *const fn (*CharSet) callconv(.c) void,
        FcCharSetAddChar: *const fn (*CharSet, u32) callconv(.c) c_int,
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
        const config = fns.FcInitLoadConfigAndFonts() orelse {
            lib.close();
            return null;
        };
        return .{ .lib = lib, .config = config, .fn_ = fns };
    }

    pub fn close(self: *Fontconfig) void {
        self.fn_.FcConfigDestroy(self.config);
        self.lib.close();
    }

    pub fn find(self: *Fontconfig, gpa: std.mem.Allocator, cp: u21) !?Match {
        const f = &self.fn_;
        const charset = f.FcCharSetCreate() orelse return error.OutOfMemory;
        defer f.FcCharSetDestroy(charset);
        _ = f.FcCharSetAddChar(charset, cp);
        const pattern = f.FcPatternCreate() orelse return error.OutOfMemory;
        defer f.FcPatternDestroy(pattern);
        _ = f.FcPatternAddCharSet(pattern, "charset", charset);
        _ = f.FcPatternAddBool(pattern, "scalable", 1);
        _ = f.FcConfigSubstitute(self.config, pattern, match_pattern);
        f.FcDefaultSubstitute(pattern);
        var result: c_int = 0;
        const set = f.FcFontSort(self.config, pattern, 0, null, &result) orelse return null;
        defer f.FcFontSetDestroy(set);

        for (set.fonts[0..@intCast(set.nfont)]) |font| {
            if (!self.usable(font)) continue;
            var cs: ?*CharSet = null;
            if (f.FcPatternGetCharSet(font, "charset", 0, &cs) != result_match) continue;
            if (f.FcCharSetHasChar(cs.?, cp) == 0) continue;
            return self.match(gpa, font);
        }
        return null;
    }

    /// The installed family `name` at `weight` (100–900), or what fontconfig picks for a generic.
    pub fn family(self: *Fontconfig, gpa: std.mem.Allocator, name: []const u8, weight: u16) !?Match {
        const f = &self.fn_;
        const z = try gpa.dupeSentinel(u8, name, 0);
        defer gpa.free(z);
        const pattern = f.FcPatternCreate() orelse return error.OutOfMemory;
        defer f.FcPatternDestroy(pattern);
        _ = f.FcPatternAddString(pattern, "family", z);
        _ = f.FcPatternAddInteger(pattern, "weight", f.FcWeightFromOpenType(weight));
        _ = f.FcPatternAddBool(pattern, "scalable", 1);
        _ = f.FcConfigSubstitute(self.config, pattern, match_pattern);
        f.FcDefaultSubstitute(pattern);
        var result: c_int = 0;
        const font = f.FcFontMatch(self.config, pattern, &result) orelse return null;
        defer f.FcPatternDestroy(font);
        if (!self.usable(font)) return null;
        if (!generic(name)) {
            var i: c_int = 0;
            while (true) : (i += 1) {
                var fam: ?[*:0]const u8 = null;
                if (f.FcPatternGetString(font, "family", i, &fam) != result_match) return null;
                if (std.ascii.eqlIgnoreCase(std.mem.span(fam.?), name)) break;
            }
        }
        return try self.match(gpa, font);
    }

    fn generic(name: []const u8) bool {
        for ([_][]const u8{ "sans-serif", "serif", "monospace", "system-ui", "cursive", "fantasy" }) |g| {
            if (std.ascii.eqlIgnoreCase(name, g)) return true;
        }
        return false;
    }

    fn usable(self: *Fontconfig, font: *Pattern) bool {
        const f = &self.fn_;
        var format: ?[*:0]const u8 = null;
        if (f.FcPatternGetString(font, "fontformat", 0, &format) != result_match) return false;
        const fmt = std.mem.span(format.?);
        if (!std.mem.eql(u8, fmt, "TrueType") and !std.mem.eql(u8, fmt, "CFF")) return false;
        // Color fonts wait for color glyph support.
        var color: c_int = 0;
        return !(f.FcPatternGetBool(font, "color", 0, &color) == result_match and color != 0);
    }

    fn match(self: *Fontconfig, gpa: std.mem.Allocator, font: *Pattern) !?Match {
        const f = &self.fn_;
        var file: ?[*:0]const u8 = null;
        if (f.FcPatternGetString(font, "file", 0, &file) != result_match) return null;
        var fam: ?[*:0]const u8 = null;
        if (f.FcPatternGetString(font, "family", 0, &fam) != result_match) return null;
        var index: c_int = 0;
        _ = f.FcPatternGetInteger(font, "index", 0, &index);
        var weight: c_int = 0;
        _ = f.FcPatternGetInteger(font, "weight", 0, &weight);
        const name = try gpa.dupe(u8, std.mem.span(fam.?));
        errdefer gpa.free(name);
        return .{
            .family = name,
            .path = try gpa.dupeSentinel(u8, std.mem.span(file.?), 0),
            // Named instances of variable fonts are in the high bits.
            .index = @intCast(index & 0xffff),
            .bold = weight > weight_medium,
        };
    }
};

test "fontconfig finds a font for a character when present" {
    var lookup = Lookup.open() orelse return error.SkipZigTest;
    defer lookup.close();
    const gpa = std.testing.allocator;
    const m = try lookup.find(gpa, 'A') orelse return error.SkipZigTest;
    defer {
        gpa.free(m.family);
        gpa.free(m.path);
    }
    try std.testing.expect(m.path.len > 0);
}

test "a named family must be installed while a generic takes fontconfig's pick" {
    var lookup = Lookup.open() orelse return error.SkipZigTest;
    defer lookup.close();
    const gpa = std.testing.allocator;
    try std.testing.expectEqual(null, try lookup.family(gpa, "No Such Family Anywhere", 400));
    const m = try lookup.family(gpa, "sans-serif", 400) orelse return error.SkipZigTest;
    gpa.free(m.family);
    gpa.free(m.path);
}
