//! CoreText, asked the way Chromium on macOS asks it. A character gets the font CoreText's cascade
//! list substitutes for it (`CTFontCreateForString`), starting from Times as Chromium does for web
//! fonts it draws without CoreText; emoji drawn as text that land on Apple Color Emoji go to Apple
//! Symbols instead, and emoji in color to Apple Color Emoji. A family is matched among its
//! installed faces by the CSS weight search over OS/2 weights; generics take Chromium's defaults.
//! CoreText and CoreFoundation are opened at run time, so builds need no SDK.

const std = @import("std");
const system = @import("../../system.zig");
const unicode_data = @import("../../unicode_data.zig");
const Match = system.Match;
const Kind = system.Kind;

const CoreText = @This();

ct: std.DynLib,
cf: std.DynLib,
fn_: AllFns,
attr: Attrs,
/// Where substitution starts: Chromium's Times for fonts it has no CoreText font for.
base: Ref,

const Ref = *opaque {};
const Index = isize;
const Range = extern struct { location: Index, length: Index };
const utf8 = 0x08000100;
const utf32le = 0x1c000100;
const number_int = 9;
const number_double = 13;
const ui_font_system = 2;
const trait_italic = 1 << 0;
const trait_expanded = 1 << 5;
const trait_condensed = 1 << 6;

fn tableTag(comptime s: *const [4]u8) u32 {
    return std.mem.readInt(u32, s, .big);
}

const Fns = struct {
    CFRelease: *const fn (Ref) callconv(.c) void,
    CFStringCreateWithBytes: *const fn (?Ref, [*]const u8, Index, u32, u8) callconv(.c) ?Ref,
    CFStringGetLength: *const fn (Ref) callconv(.c) Index,
    CFStringGetMaximumSizeForEncoding: *const fn (Index, u32) callconv(.c) Index,
    CFStringGetCString: *const fn (Ref, [*]u8, Index, u32) callconv(.c) u8,
    CFStringCompare: *const fn (Ref, Ref, u32) callconv(.c) Index,
    CFURLGetFileSystemRepresentation: *const fn (Ref, u8, [*]u8, Index) callconv(.c) u8,
    CFArrayCreate: *const fn (?Ref, [*]const Ref, Index, ?*const anyopaque) callconv(.c) ?Ref,
    CFArrayGetCount: *const fn (Ref) callconv(.c) Index,
    CFArrayGetValueAtIndex: *const fn (Ref, Index) callconv(.c) Ref,
    CFDictionaryCreate: *const fn (?Ref, [*]const Ref, [*]const Ref, Index, ?*const anyopaque, ?*const anyopaque) callconv(.c) ?Ref,
    CFDictionaryGetValue: *const fn (Ref, Ref) callconv(.c) ?Ref,
    CFNumberGetValue: *const fn (Ref, Index, *anyopaque) callconv(.c) u8,
    CFDataGetLength: *const fn (Ref) callconv(.c) Index,
    CFDataGetBytePtr: *const fn (Ref) callconv(.c) [*]const u8,
};

const CtFns = struct {
    CTFontCreateWithName: *const fn (Ref, f64, ?*const anyopaque) callconv(.c) ?Ref,
    CTFontCreateForString: *const fn (Ref, Ref, Range) callconv(.c) ?Ref,
    CTFontCreateUIFontForLanguage: *const fn (u32, f64, ?Ref) callconv(.c) ?Ref,
    CTFontCreateWithFontDescriptor: *const fn (Ref, f64, ?*const anyopaque) callconv(.c) ?Ref,
    CTFontCopyAttribute: *const fn (Ref, Ref) callconv(.c) ?Ref,
    CTFontGetGlyphsForCharacters: *const fn (Ref, [*]const u16, [*]u16, Index) callconv(.c) bool,
    CTFontCopyFamilyName: *const fn (Ref) callconv(.c) ?Ref,
    CTFontCopyPostScriptName: *const fn (Ref) callconv(.c) ?Ref,
    CTFontCopyTable: *const fn (Ref, u32, u32) callconv(.c) ?Ref,
    CTFontCopyDefaultCascadeListForLanguages: *const fn (Ref, ?Ref) callconv(.c) ?Ref,
    CTFontDescriptorCreateWithAttributes: *const fn (Ref) callconv(.c) ?Ref,
    CTFontDescriptorCopyAttribute: *const fn (Ref, Ref) callconv(.c) ?Ref,
    CTFontCollectionCreateFromAvailableFonts: *const fn (?Ref) callconv(.c) ?Ref,
    CTFontCollectionCreateMatchingFontDescriptorsForFamily: *const fn (Ref, Ref, ?Ref) callconv(.c) ?Ref,
};

/// CoreText's attribute keys and CoreFoundation's callbacks, which are data symbols.
const Attrs = struct {
    kCTFontURLAttribute: Ref,
    kCTFontTraitsAttribute: Ref,
    kCTFontSymbolicTrait: Ref,
    kCTFontWeightTrait: Ref,
    kCTFontNameAttribute: Ref,
    kCTFontCascadeListAttribute: Ref,
    kCFTypeArrayCallBacks: *const anyopaque,
    kCFTypeDictionaryKeyCallBacks: *const anyopaque,
    kCFTypeDictionaryValueCallBacks: *const anyopaque,
};

const AllFns = struct { cf: Fns, ct: CtFns };

pub fn open() ?CoreText {
    var cf = std.DynLib.open("/System/Library/Frameworks/CoreFoundation.framework/CoreFoundation") catch return null;
    var ct = std.DynLib.open("/System/Library/Frameworks/CoreText.framework/CoreText") catch {
        cf.close();
        return null;
    };
    var self: CoreText = .{ .ct = ct, .cf = cf, .fn_ = undefined, .attr = undefined, .base = undefined };
    if (!self.load()) {
        ct.close();
        cf.close();
        return null;
    }
    const times = self.string("Times") orelse return self.fail();
    defer self.fn_.cf.CFRelease(times);
    self.base = self.fn_.ct.CTFontCreateWithName(times, 16, null) orelse return self.fail();
    return self;
}

fn fail(self: *CoreText) ?CoreText {
    self.ct.close();
    self.cf.close();
    return null;
}

fn load(self: *CoreText) bool {
    inline for (@typeInfo(Fns).@"struct".field_names) |name| {
        @field(self.fn_.cf, name) = self.cf.lookup(@FieldType(Fns, name), name) orelse return false;
    }
    inline for (@typeInfo(CtFns).@"struct".field_names) |name| {
        @field(self.fn_.ct, name) = self.ct.lookup(@FieldType(CtFns, name), name) orelse return false;
    }
    inline for (@typeInfo(Attrs).@"struct".field_names) |name| {
        const lib = if (comptime std.mem.startsWith(u8, name, "kCF")) &self.cf else &self.ct;
        const T = @FieldType(Attrs, name);
        @field(self.attr, name) = if (T == Ref)
            (lib.lookup(*const Ref, name) orelse return false).*
        else
            lib.lookup(*const anyopaque, name) orelse return false;
    }
    return true;
}

pub fn close(self: *CoreText) void {
    self.fn_.cf.CFRelease(self.base);
    self.ct.close();
    self.cf.close();
}

/// `weight` picks the face of the substitute's family, as Chromium's
/// `CreateCopyWithTraitsAndWeightFromFont` does, when that face has the character.
pub fn find(self: *CoreText, gpa: std.mem.Allocator, cp: u21, kind: Kind, weight: u16) !?Match {
    const f = &self.fn_;
    if (kind == .emoji) {
        const font = self.named("Apple Color Emoji") orelse return null;
        defer f.cf.CFRelease(font);
        return self.match(gpa, font);
    }
    var bytes: [4]u8 = undefined;
    std.mem.writeInt(u32, &bytes, cp, .little);
    const str = f.cf.CFStringCreateWithBytes(null, &bytes, 4, utf32le, 0) orelse return error.OutOfMemory;
    defer f.cf.CFRelease(str);
    const range: Range = .{ .location = 0, .length = f.cf.CFStringGetLength(str) };
    var font = f.ct.CTFontCreateForString(self.base, str, range) orelse return null;
    defer f.cf.CFRelease(font);
    if (self.nameIs(f.ct.CTFontCopyPostScriptName(font), "LastResort", false)) return null;
    // An emoji asked for as text gets Apple Symbols, with the color font's cascade behind it.
    if (unicode_data.in(&unicode_data.emoji, cp) and self.isColorEmoji(font)) {
        if (self.monoEmoji(font, str, range)) |mono| {
            f.cf.CFRelease(font);
            font = mono;
        }
    }
    if (weight != 400) {
        if (f.ct.CTFontCopyFamilyName(font)) |fam| {
            defer f.cf.CFRelease(fam);
            if (self.bestInFamily(fam, weight)) |best| {
                defer f.cf.CFRelease(best);
                if (self.hasChar(best, cp)) return self.match(gpa, best);
            }
        }
    }
    return self.match(gpa, font);
}

fn isColorEmoji(self: *CoreText, font: Ref) bool {
    const name = self.fn_.ct.CTFontCopyFamilyName(font);
    defer if (name) |n| self.fn_.cf.CFRelease(n);
    const n = name orelse return false;
    return self.same(n, "Apple Color Emoji", true) or self.same(n, ".Apple Color Emoji UI", true);
}

fn monoEmoji(self: *CoreText, color: Ref, str: Ref, range: Range) ?Ref {
    const f = &self.fn_;
    const en = self.string("en") orelse return null;
    defer f.cf.CFRelease(en);
    const langs = f.cf.CFArrayCreate(null, &[_]Ref{en}, 1, self.attr.kCFTypeArrayCallBacks) orelse return null;
    defer f.cf.CFRelease(langs);
    const cascade = f.ct.CTFontCopyDefaultCascadeListForLanguages(color, langs) orelse return null;
    defer f.cf.CFRelease(cascade);
    const symbols = self.string("Apple Symbols") orelse return null;
    defer f.cf.CFRelease(symbols);
    const attrs = f.cf.CFDictionaryCreate(
        null,
        &[_]Ref{ self.attr.kCTFontNameAttribute, self.attr.kCTFontCascadeListAttribute },
        &[_]Ref{ symbols, cascade },
        2,
        self.attr.kCFTypeDictionaryKeyCallBacks,
        self.attr.kCFTypeDictionaryValueCallBacks,
    ) orelse return null;
    defer f.cf.CFRelease(attrs);
    const desc = f.ct.CTFontDescriptorCreateWithAttributes(attrs) orelse return null;
    defer f.cf.CFRelease(desc);
    const mono = f.ct.CTFontCreateWithFontDescriptor(desc, 16, null) orelse return null;
    defer f.cf.CFRelease(mono);
    return f.ct.CTFontCreateForString(mono, str, range);
}

/// The installed family `name` at the face nearest `weight` (100–900), or Chromium's default
/// for a generic.
pub fn family(self: *CoreText, gpa: std.mem.Allocator, name: []const u8, weight: u16) !?Match {
    const f = &self.fn_;
    if (std.ascii.eqlIgnoreCase(name, "system-ui")) {
        // One variable font, at any weight.
        const font = f.ct.CTFontCreateUIFontForLanguage(ui_font_system, 16, null) orelse return null;
        defer f.cf.CFRelease(font);
        return self.match(gpa, font);
    }
    const real = genericFamily(name) orelse name;
    const z = try gpa.dupeSentinel(u8, real, 0);
    defer gpa.free(z);
    const cf_name = self.string(z) orelse return error.OutOfMemory;
    defer f.cf.CFRelease(cf_name);
    if (self.bestInFamily(cf_name, weight)) |best| {
        defer f.cf.CFRelease(best);
        return self.match(gpa, best);
    }
    // A PostScript name names one face.
    const font = f.ct.CTFontCreateWithName(cf_name, 16, null) orelse return null;
    defer f.cf.CFRelease(font);
    if (!self.nameIs(f.ct.CTFontCopyPostScriptName(font), real, true)) return null;
    return self.match(gpa, font);
}

/// Chromium's default fonts on macOS for the generic families.
fn genericFamily(name: []const u8) ?[]const u8 {
    const map = [_][2][]const u8{
        .{ "sans-serif", "Helvetica" },   .{ "serif", "Times" },     .{ "monospace", "Menlo" },
        .{ "cursive", "Apple Chancery" }, .{ "fantasy", "Papyrus" },
    };
    for (map) |m| if (std.ascii.eqlIgnoreCase(name, m[0])) return m[1];
    return null;
}

/// Chromium's `BestStyleMatchForFamily`: the family's faces in CoreText's order, preferring
/// upright normal-width faces, then the CSS weight search over OS/2 weights. The caller
/// releases it.
fn bestInFamily(self: *CoreText, name: Ref, weight: u16) ?Ref {
    const f = &self.fn_;
    const all = f.ct.CTFontCollectionCreateFromAvailableFonts(null) orelse return null;
    defer f.cf.CFRelease(all);
    const faces = f.ct.CTFontCollectionCreateMatchingFontDescriptorsForFamily(all, name, null) orelse return null;
    defer f.cf.CFRelease(faces);
    var best: ?Ref = null;
    var best_traits: u32 = 0;
    var best_weight: i32 = 0;
    for (0..@intCast(f.cf.CFArrayGetCount(faces))) |i| {
        const desc = f.cf.CFArrayGetValueAtIndex(faces, @intCast(i));
        const font = f.ct.CTFontCreateWithFontDescriptor(desc, 16, null) orelse continue;
        const t = self.traits(desc);
        const w = self.os2Weight(font) orelse t.weight;
        if (best == null or betterChoice(weight, best_traits, best_weight, t.symbolic, w)) {
            if (best) |b| f.cf.CFRelease(b);
            best = font;
            best_traits = t.symbolic;
            best_weight = w;
            if (w == weight and best_traits & important == 0) break;
        } else f.cf.CFRelease(font);
    }
    return best;
}

fn hasChar(self: *CoreText, font: Ref, cp: u21) bool {
    var units: [2]u16 = undefined;
    const n: usize = if (cp < 0x10000) blk: {
        units[0] = @intCast(cp);
        break :blk 1;
    } else blk: {
        units = .{ @intCast(0xD800 + ((cp - 0x10000) >> 10)), @intCast(0xDC00 + ((cp - 0x10000) & 0x3FF)) };
        break :blk 2;
    };
    var glyphs: [2]u16 = .{ 0, 0 };
    return self.fn_.ct.CTFontGetGlyphsForCharacters(font, &units, &glyphs, @intCast(n)) and glyphs[0] != 0;
}

const important = trait_condensed | trait_expanded | trait_italic;

fn betterChoice(desired: u16, chosen_traits: u32, chosen: i32, candidate_traits: u32, candidate: i32) bool {
    for ([_]u32{ trait_condensed, trait_expanded, trait_italic }) |mask| {
        const chosen_unwanted = chosen_traits & mask != 0;
        const candidate_unwanted = candidate_traits & mask != 0;
        if (!candidate_unwanted and chosen_unwanted) return true;
        if (!chosen_unwanted and candidate_unwanted) return false;
    }
    return betterWeight(desired, chosen, candidate);
}

/// The CSS Fonts 4 weight search: above 500 heavier first, below 400 lighter first, in between
/// up to 500 first, then lighter, then heavier; then the nearer weight.
pub fn betterWeight(desired: u16, chosen: i32, candidate: i32) bool {
    const d: i32 = desired;
    if (d > 500) {
        const chosen_above = chosen >= d;
        const candidate_above = candidate >= d;
        if (chosen_above != candidate_above) return candidate_above;
    } else if (d < 400) {
        const chosen_below = chosen <= d;
        const candidate_below = candidate <= d;
        if (chosen_below != candidate_below) return candidate_below;
    } else {
        const rank = struct {
            fn f(want: i32, w: i32) u2 {
                if (w >= want and w <= 500) return 0;
                return if (w < want) 1 else 2;
            }
        }.f;
        if (rank(d, chosen) != rank(d, candidate)) return rank(d, candidate) < rank(d, chosen);
    }
    return @abs(candidate - d) < @abs(chosen - d);
}

const Traits = struct { symbolic: u32, weight: i32 };

fn traits(self: *CoreText, desc: Ref) Traits {
    const f = &self.fn_;
    var out: Traits = .{ .symbolic = 0, .weight = 400 };
    const dict = f.ct.CTFontDescriptorCopyAttribute(desc, self.attr.kCTFontTraitsAttribute) orelse return out;
    defer f.cf.CFRelease(dict);
    if (f.cf.CFDictionaryGetValue(dict, self.attr.kCTFontSymbolicTrait)) |n| {
        var v: i32 = 0;
        if (f.cf.CFNumberGetValue(n, number_int, &v) != 0) out.symbolic = @bitCast(v);
    }
    if (f.cf.CFDictionaryGetValue(dict, self.attr.kCTFontWeightTrait)) |n| {
        var v: f64 = 0;
        if (f.cf.CFNumberGetValue(n, number_double, &v) != 0) out.weight = cssWeight(v);
    }
    return out;
}

/// Chromium's `ToCssFontWeight`: CoreText's -1…1 weight to CSS.
fn cssWeight(ct: f64) i32 {
    const bands = [_]struct { f64, i32 }{
        .{ -0.70, 100 }, .{ -0.45, 200 }, .{ -0.10, 300 }, .{ 0.10, 400 },
        .{ 0.27, 500 },  .{ 0.35, 600 },  .{ 0.50, 700 },  .{ 0.60, 800 },
    };
    if (ct < -1 or ct > 1) return 400;
    for (bands) |b| if (ct <= b[0]) return b[1];
    return 900;
}

/// `usWeightClass` from the OS/2 table; null for variable fonts, whose OS/2 table describes only
/// the default instance.
fn os2Weight(self: *CoreText, font: Ref) ?i32 {
    const f = &self.fn_;
    if (f.ct.CTFontCopyTable(font, tableTag("fvar"), 0)) |fvar| {
        f.cf.CFRelease(fvar);
        return null;
    }
    const os2 = f.ct.CTFontCopyTable(font, tableTag("OS/2"), 0) orelse return null;
    defer f.cf.CFRelease(os2);
    if (f.cf.CFDataGetLength(os2) < 6) return null;
    const w = std.mem.readInt(u16, f.cf.CFDataGetBytePtr(os2)[4..6], .big);
    if (w >= 10 and w <= 1000) return w;
    return if (w >= 1) @as(i32, w) * 100 else null;
}

fn named(self: *CoreText, name: [:0]const u8) ?Ref {
    const s = self.string(name) orelse return null;
    defer self.fn_.cf.CFRelease(s);
    return self.fn_.ct.CTFontCreateWithName(s, 16, null);
}

fn string(self: *CoreText, s: [:0]const u8) ?Ref {
    return self.fn_.cf.CFStringCreateWithBytes(null, s.ptr, @intCast(s.len), utf8, 0);
}

/// Whether the owned string `s` is `want`; releases `s`.
fn nameIs(self: *CoreText, s: ?Ref, want: []const u8, ignore_case: bool) bool {
    const str = s orelse return false;
    defer self.fn_.cf.CFRelease(str);
    return self.same(str, want, ignore_case);
}

/// Whether the string `str`, still the caller's, is `want`.
fn same(self: *CoreText, str: Ref, want: []const u8, ignore_case: bool) bool {
    const want_cf = self.fn_.cf.CFStringCreateWithBytes(null, want.ptr, @intCast(want.len), utf8, 0) orelse return false;
    defer self.fn_.cf.CFRelease(want_cf);
    // kCFCompareCaseInsensitive = 1
    return self.fn_.cf.CFStringCompare(str, want_cf, if (ignore_case) 1 else 0) == 0;
}

fn copyString(self: *CoreText, gpa: std.mem.Allocator, s: ?Ref) !?[]u8 {
    const str = s orelse return null;
    defer self.fn_.cf.CFRelease(str);
    const f = &self.fn_.cf;
    const max_len = f.CFStringGetMaximumSizeForEncoding(f.CFStringGetLength(str), utf8) + 1;
    if (max_len <= 0) return null;
    var stack: [256]u8 = undefined;
    if (max_len <= stack.len) {
        if (f.CFStringGetCString(str, &stack, stack.len, utf8) == 0) return null;
        return try gpa.dupe(u8, std.mem.sliceTo(&stack, 0));
    }
    const heap = try gpa.alloc(u8, @intCast(max_len));
    defer gpa.free(heap);
    if (f.CFStringGetCString(str, heap.ptr, max_len, utf8) == 0) return null;
    const nul = std.mem.indexOfScalar(u8, heap, 0) orelse return null;
    return try gpa.dupe(u8, heap[0..nul]);
}

fn copyUrlPath(self: *CoreText, gpa: std.mem.Allocator, url: Ref) error{OutOfMemory}!?[:0]u8 {
    const f = &self.fn_.cf;
    var stack: [1024]u8 = undefined;
    if (f.CFURLGetFileSystemRepresentation(url, 1, &stack, stack.len) != 0) {
        return try gpa.dupeSentinel(u8, std.mem.sliceTo(&stack, 0), 0);
    }
    var cap: usize = 2048;
    while (cap <= 65536) : (cap *= 2) {
        const heap = try gpa.alloc(u8, cap);
        defer gpa.free(heap);
        if (f.CFURLGetFileSystemRepresentation(url, 1, heap.ptr, @intCast(cap)) != 0) {
            const nul = std.mem.indexOfScalar(u8, heap, 0) orelse continue;
            return try gpa.dupeSentinel(u8, heap[0..nul], 0);
        }
    }
    return null;
}

/// The file of `font`, with its PostScript name to find the face in a collection.
fn match(self: *CoreText, gpa: std.mem.Allocator, font: Ref) !?Match {
    const f = &self.fn_;
    const url = f.ct.CTFontCopyAttribute(font, self.attr.kCTFontURLAttribute) orelse return null;
    defer f.cf.CFRelease(url);
    const path = try self.copyUrlPath(gpa, url) orelse return null;
    errdefer gpa.free(path);
    const fam = try self.copyString(gpa, f.ct.CTFontCopyFamilyName(font)) orelse return null;
    errdefer gpa.free(fam);
    const ps = try self.copyString(gpa, f.ct.CTFontCopyPostScriptName(font));
    errdefer if (ps) |p| gpa.free(p);
    return .{
        .family = fam,
        .path = path,
        .index = 0,
        .postscript = ps,
    };
}

test "the CSS weight search prefers the direction the weight asks for" {
    // 600 asked: 700 beats 500, though both are 100 away.
    try std.testing.expect(betterWeight(600, 500, 700));
    // 300 asked: 200 beats 400.
    try std.testing.expect(betterWeight(300, 400, 200));
    // 400 asked: 500 beats 300, and 300 beats 600.
    try std.testing.expect(betterWeight(400, 300, 500));
    try std.testing.expect(betterWeight(400, 600, 300));
    try std.testing.expectEqual(@as(i32, 700), cssWeight(0.4));
    try std.testing.expectEqual(@as(i32, 400), cssWeight(0));
}
