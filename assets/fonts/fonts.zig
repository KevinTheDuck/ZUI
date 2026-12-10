//! Fonts bundled with ZUI, under the SIL Open Font License (see each folder's OFL.txt), and
//! Google's COLRv1 test font under the Apache License (colrv1-test/LICENSE). Only what an app
//! references is embedded.

pub const outfit = @embedFile("outfit/Outfit[wght].ttf");
pub const jetbrains_mono = @embedFile("jetbrains-mono/JetBrainsMono[wght].ttf");
/// Last-resort fallbacks for Latin, Greek and Cyrillic, and for symbols and arrows, where the
/// system has no font for a character: `Fonts.addLastResort`.
pub const noto_sans = @embedFile("noto-sans/NotoSans[wdth,wght].ttf");
pub const noto_sans_symbols2 = @embedFile("noto-sans-symbols2/NotoSansSymbols2-Regular.ttf");
/// One glyph per COLRv1 paint feature (gradients, sweeps, transforms, blend modes) in the
/// Private Use Area, from github.com/googlefonts/color-fonts: for tests and the text example.
pub const colrv1_test = @embedFile("colrv1-test/test_glyphs-glyf_colr_1.ttf");
