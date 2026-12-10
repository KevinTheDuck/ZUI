//! Fonts bundled with ZUI, under the SIL Open Font License (see each folder's OFL.txt).
//! Only what an app references is embedded.

pub const outfit = @embedFile("outfit/Outfit[wght].ttf");
pub const jetbrains_mono = @embedFile("jetbrains-mono/JetBrainsMono[wght].ttf");
/// Last-resort fallbacks for Latin, Greek and Cyrillic, and for symbols and arrows, where the
/// system has no font for a character: `Fonts.addLastResort`.
pub const noto_sans = @embedFile("noto-sans/NotoSans[wdth,wght].ttf");
pub const noto_sans_symbols2 = @embedFile("noto-sans-symbols2/NotoSansSymbols2-Regular.ttf");
