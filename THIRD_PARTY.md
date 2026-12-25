# Third-party software

Apps built with ZUI include the following libraries. Their licenses require a notice in distributed apps.

| Library | License | Used for |
| --- | --- | --- |
| [SDL](https://github.com/libsdl-org/SDL) | Zlib | Windows, input and the GPU |
| [FreeType](https://freetype.org) | FreeType License | Rasterizing glyphs |
| [HarfBuzz](https://github.com/harfbuzz/harfbuzz) | Old MIT | Shaping text |
| [libwebp](https://github.com/webmproject/libwebp) | BSD 3-Clause | WebP images |
| [md4c](https://github.com/mity/md4c) | MIT | Parsing Markdown |
| [stb_image](https://github.com/nothings/stb) | MIT or public domain | PNG, JPEG, GIF, BMP and TGA images |
| [Unicode data](https://www.unicode.org/license.txt) | Unicode License | Line breaks, directions and emoji |

[Tracy](https://github.com/wolfpld/tracy) (BSD 3-Clause) is included only with `-Dtracy=true`.

The repository contains the fonts Outfit, JetBrains Mono, Noto Sans and Noto Sans Symbols 2 under the SIL Open Font License. The license texts are in `assets/fonts`. Fonts are included in an app only if it embeds them.

Some icons in `zui.kit.icons` are based on [Feather](https://github.com/feathericons/feather), under the MIT License, copyright (c) 2013-2023 Cole Bemis.

Portions of this software are copyright (c) The FreeType Project (https://freetype.org). All rights reserved.
