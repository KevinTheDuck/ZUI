# Third-party software

An app built with ZUI contains the libraries below, whose licenses ask for a notice in what you ship.

| What | License | Used for |
| --- | --- | --- |
| [SDL](https://github.com/libsdl-org/SDL) | Zlib | Windows, input and the GPU |
| [FreeType](https://freetype.org) | FreeType License | Rasterizing glyphs |
| [HarfBuzz](https://github.com/harfbuzz/harfbuzz) | Old MIT | Shaping text |
| [libwebp](https://github.com/webmproject/libwebp) | BSD 3-Clause | WebP images |
| [md4c](https://github.com/mity/md4c) | MIT | Parsing Markdown |
| [stb_image](https://github.com/nothings/stb) | MIT or public domain | PNG, JPEG, GIF, BMP and TGA images |
| [Unicode data](https://www.unicode.org/license.txt) | Unicode License | Line breaks, directions and emoji |

[Tracy](https://github.com/wolfpld/tracy) (BSD 3-Clause) is added only by `-Dtracy=true`.

Bundled fonts are in an app only if it uses them. Outfit, JetBrains Mono, Noto Sans and Noto Sans Symbols 2 are under the SIL Open Font License, which is beside each in `assets/fonts`.

Some icons of `zui.kit.icons` follow the shapes of [Feather](https://github.com/feathericons/feather), under the MIT License, copyright (c) 2013-2023 Cole Bemis.

Portions of this software are copyright (c) The FreeType Project (https://freetype.org). All rights reserved.
