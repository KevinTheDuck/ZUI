//! The families Chromium on Windows tries for a character before asking DirectWrite
//! (`GetFallbackFamily` in Blink's font_fallback_win.cc): emoji fonts, fonts for symbol and math
//! blocks, a font per script, per plane for supplementary characters, then fonts with wide
//! coverage. Han is taken as Simplified Han, the choice for a system in a non-CJK locale.

const std = @import("std");
const unicode_data = @import("../../unicode_data.zig");
const Kind = @import("../../system.zig").Kind;
const Script = unicode_data.Script;

pub const Choice = struct {
    /// Tried in order: from the first list with an installed family, that family is used if it
    /// has the character. The last list holds one family, used whether installed or not.
    lists: [3][]const []const u8,
    /// Then each of these that has the character.
    wide: []const []const u8,
};

pub fn choose(cp: u21, kind: Kind) Choice {
    var out: Choice = .{ .lists = .{ &.{}, &.{}, &.{} }, .wide = &common_fonts };
    switch (kind) {
        .emoji => out.lists[0] = &.{ "Segoe UI Emoji", "Segoe UI Symbol" },
        .emoji_text => out.lists[0] = &mono_emoji,
        .text => out.lists[0] = byBlock(unicode_data.block(cp)),
    }
    if (out.lists[0].len != 0) {
        // Chromium reports no script for these, so the wide fonts are the common ones.
        out.lists[1] = if (cp <= 0xFFFF) byScript(script(cp)) else &.{};
        out.lists[2] = plane(cp);
        return out;
    }
    const s = script(cp);
    if (s == .hans) out.wide = &cjk_fonts;
    out.lists[1] = if (cp <= 0xFFFF) byScript(s) else &.{};
    out.lists[2] = plane(cp);
    return out;
}

/// The script Chromium picks fonts by: ICU's, guessed from the block for Common and Inherited,
/// Han for full-width ASCII, and Han as Simplified Han.
fn script(cp: u21) Script {
    var s = unicode_data.script(cp);
    if (s == .common or s == .inherited) s = scriptByBlock(cp);
    if (cp > 0xFF00 and cp < 0xFF5F) s = .han;
    return if (s == .han) .hans else s;
}

/// Blink's `GetScriptBasedOnUnicodeBlock`.
fn scriptByBlock(cp: u21) Script {
    return switch (unicode_data.block(cp)) {
        .cjk_symbols_and_punctuation => .han,
        .hiragana, .katakana => .katakana_or_hiragana,
        .arabic, .arabic_supplement, .arabic_extended_a, .arabic_extended_b, .arabic_extended_c, .arabic_presentation_forms_a, .arabic_presentation_forms_b => .arabic,
        .thai => .thai,
        .greek_and_coptic => .greek,
        .devanagari => .devanagari,
        .armenian => .armenian,
        .georgian => .georgian,
        .kannada => .kannada,
        .gothic => .gothic,
        else => .common,
    };
}

const mono_emoji = [_][]const u8{ "Segoe UI Symbol", "Segoe UI Emoji" };
const math = [_][]const u8{ "Cambria Math", "Segoe UI Symbol", "Code2000" };

fn byBlock(b: unicode_data.Block) []const []const u8 {
    return switch (b) {
        .emoticons, .enclosed_alphanumeric_supplement => &mono_emoji,
        .playing_cards, .miscellaneous_symbols, .miscellaneous_symbols_and_arrows, .miscellaneous_symbols_and_pictographs, .transport_and_map_symbols, .alchemical_symbols, .dingbats, .gothic => &.{"Segoe UI Symbol"},
        .arrows, .mathematical_operators, .miscellaneous_technical, .geometric_shapes, .miscellaneous_mathematical_symbols_a, .supplemental_arrows_a, .supplemental_arrows_b, .miscellaneous_mathematical_symbols_b, .supplemental_mathematical_operators, .mathematical_alphanumeric_symbols, .arabic_mathematical_alphabetic_symbols, .geometric_shapes_extended => &math,
        else => &.{},
    };
}

fn plane(cp: u21) []const []const u8 {
    return switch (cp >> 16) {
        1 => &.{"code2001"},
        2 => if (cp >= 0x2EBF0 and cp <= 0x2EE5F) &.{"simsun-extg"} else &.{"simsun-extb"},
        3 => &.{"simsun-extg"},
        else => &.{"lucida sans unicode"},
    };
}

const cjk_fonts = [_][]const u8{ "arial unicode ms", "ms pgothic", "simsun", "gulim", "pmingliu", "wenquanyi zen hei", "ar pl shanheisun uni", "ar pl zenkai uni", "han nom a", "code2000" };
// "dejavu sasns" is spelled as in Chromium.
const common_fonts = [_][]const u8{ "tahoma", "arial unicode ms", "lucida sans unicode", "microsoft sans serif", "palatino linotype", "dejavu serif", "dejavu sasns", "freeserif", "freesans", "gentium", "gentiumalt", "ms pgothic", "simsun", "gulim", "pmingliu", "code2000" };

const historic = [_][]const u8{"Segoe UI Historic"};
const historic_symbol = [_][]const u8{ "Segoe UI Historic", "Segoe UI Symbol" };
const symbol = [_][]const u8{"Segoe UI Symbol"};
const ebrima = [_][]const u8{"Ebrima"};
const nirmala = [_][]const u8{"Nirmala UI"};
const japanese = [_][]const u8{ "Noto Sans JP", "Noto Sans CJK JP", "Meiryo", "Yu Gothic", "MS PGothic", "Microsoft YaHei" };
const traditional_han = [_][]const u8{ "Noto Sans TC", "Noto Sans CJK TC", "Microsoft JhengHei", "pmingli" };

/// Blink's `InitializeScriptFontMap`.
fn byScript(s: Script) []const []const u8 {
    return switch (s) {
        .arabic => &.{ "Tahoma", "Segoe UI" },
        .aran => &.{ "Noto Nastaliq Urdu", "Aldhabi", "Urdu Typesetting", "Tahoma", "Segoe UI" },
        .armenian => &.{ "Segoe UI", "Sylfaen" },
        .bengali => &.{ "Nirmala UI", "Vrinda" },
        .brahmi, .carian, .cuneiform, .cypriot, .egyptian_hieroglyphs, .imperial_aramaic, .inscriptional_pahlavi, .inscriptional_parthian, .kharoshthi, .lycian, .lydian, .old_persian, .old_south_arabian, .shavian => &historic,
        .braille, .coptic, .deseret, .zsym => &symbol,
        .buginese => &.{"Leelawadee UI"},
        .canadian_aboriginal => &.{ "Gadugi", "Euphemia" },
        .cherokee => &.{ "Gadugi", "Plantagenet" },
        .cyrillic, .greek, .latin => &.{"Times New Roman"},
        .devanagari => &.{ "Nirmala UI", "Mangal" },
        .ethiopic => &.{ "Nyala", "Abyssinica SIL", "Ethiopia Jiret", "Visual Geez Unicode", "GF Zemen Unicode", "Ebrima" },
        .georgian => &.{ "Sylfaen", "Segoe UI" },
        .glagolitic, .gothic, .meroitic_cursive, .ogham, .old_italic, .old_turkic, .runic => &historic_symbol,
        .gujarati => &.{ "Nirmala UI", "Shruti" },
        .gurmukhi => &.{ "Nirmala UI", "Raavi" },
        .hangul => &.{ "Noto Sans KR", "Noto Sans CJK KR", "Malgun Gothic", "Gulim" },
        .hebrew => &.{ "David", "Segoe UI" },
        .hiragana, .katakana, .katakana_or_hiragana => &japanese,
        .javanese => &.{"Javanese Text"},
        .kannada => &.{ "Tunga", "Nirmala UI" },
        .khmer => &.{ "Leelawadee UI", "Khmer UI", "Khmer OS", "MoolBoran", "DaunPenh" },
        .lao => &.{ "Leelawadee UI", "Lao UI", "DokChampa", "Saysettha OT", "Phetsarath OT", "Code2000" },
        .lisu => &.{"Segoe UI"},
        .malayalam => &.{ "Nirmala UI", "Kartika" },
        .meetei_mayek, .ol_chiki, .sora_sompeng => &nirmala,
        .mongolian => &.{"Mongolian Baiti"},
        .myanmar => &.{ "Myanmar Text", "Padauk", "Parabaik", "Myanmar3", "Code2000" },
        .new_tai_lue => &.{"Microsoft New Tai Lue"},
        .nko, .osmanya, .tifinagh, .vai => &ebrima,
        .oriya => &.{ "Kalinga", "ori1Uni", "Lohit Oriya", "Nirmala UI" },
        .phags_pa => &.{"Microsoft PhagsPa"},
        .hans => &.{ "Noto Sans SC", "Noto Sans CJK SC", "Microsoft YaHei", "simsun" },
        .sinhala => &.{ "Iskoola Pota", "AksharUnicode", "Nirmala UI" },
        .syriac => &.{ "Estrangelo Edessa", "Estrangelo Nisibin", "Code2000" },
        .tai_le => &.{"Microsoft Tai Le"},
        .tamil => &.{ "Nirmala UI", "Latha" },
        .telugu => &.{ "Nirmala UI", "Gautami" },
        .thaana => &.{"MV Boli"},
        .thai => &.{ "Tahoma", "Leelawadee UI", "Leelawadee" },
        .tibetan => &.{ "Microsoft Himalaya", "Jomolhari", "Tibetan Machine Uni" },
        .hant, .bopomofo => &traditional_han,
        .yi => &.{ "Microsoft Yi Baiti", "Nuosu SIL", "Code2000" },
        else => &.{},
    };
}

test "Chromium's Windows choices go by emoji, block, script and plane" {
    const eq = std.testing.expectEqualStrings;
    try eq("Segoe UI Emoji", choose(0x1F600, .emoji).lists[0][0]);
    try eq("Segoe UI Symbol", choose(0x2764, .emoji_text).lists[0][0]);
    try eq("Segoe UI Symbol", choose(0x2654, .text).lists[0][0]);
    try eq("Cambria Math", choose(0x222E, .text).lists[0][0]);
    const greek = choose(0x03B1, .text);
    try std.testing.expectEqual(0, greek.lists[0].len);
    try eq("Times New Roman", greek.lists[1][0]);
    try eq("Noto Sans SC", choose(0x4E2D, .text).lists[1][0]);
    try eq("arial unicode ms", choose(0x4E2D, .text).wide[0]);
    try eq("Noto Sans JP", choose(0x3042, .text).lists[1][0]);
    // Full-width ASCII takes the Han fonts; Common punctuation in CJK Symbols takes them too.
    try eq("Noto Sans SC", choose(0xFF21, .text).lists[1][0]);
    try eq("Noto Sans SC", choose(0x3001, .text).lists[1][0]);
    try eq("code2001", choose(0x10330, .text).lists[2][0]);
    try eq("tahoma", choose(0x0E01, .text).wide[0]);
}
