# Roadmap

Milestones are ordered so the riskiest assumptions are tested first and B2Course can start
porting screens as soon as the core exists (after M3). Each milestone has an exit check that a
person can run.

B2Course's screens are each milestone's test, not its limit. ZUI is general-purpose: a
milestone's features are built complete, on par with GPUI and modern UI libraries, including
the variants and platforms B2Course does not use.

## M0 · Toolchain spike

Prove the dependency stack builds with Zig 0.17.1 for all release targets before writing the
library on top of it.

- Package as Zig dependencies (vendored where upstream lacks a 0.17-compatible build):
  SDL3 (with SDL_GPU), FreeType, HarfBuzz, md4c, PlutoSVG/plutovg, tree-sitter + grammars
  (C, C++, Go, Python, Rust, JS/TS, JSON, YAML, Markdown, Zig).
- Cross-compile from Linux to `x86_64-linux`, `aarch64-linux`, `x86_64-windows`,
  `aarch64-macos`, `x86_64-macos` (macOS needs the SDK frameworks; decide between building on
  a macOS CI runner and an SDK path).
- Shader pipeline: one HLSL file → SPIR-V, MSL, DXIL; blobs committed.
- `examples/hello`: a window that draws one rounded, bordered, shadowed quad, on Wayland, X11,
  Windows and macOS, and idles at 0% CPU.

**Exit:** the CI matrix builds and runs `hello` on the three OSes (screenshot artifact).

**Status (local spike done, CI pending):**

- SDL3 3.4.18 from `allyourcodebase/SDL3` tag `1.0.13+3.4.18` (newer tags need Zig 0.18-dev).
- Shaders: SDL_shadercross is not packaged, so `zig build shaders` runs `glslc` (HLSL to
  SPIR-V), `spirv-cross` (MSL) and `dxc` (DXIL). The blobs are committed; DXIL is untested on
  D3D12.
- `hello` draws rounded, bordered, shadowed quads in paint-order batches, on Wayland and X11
  through Vulkan, with 0 CPU ticks over 3 s idle.
- Cross-compile: `x86_64-linux`, `aarch64-linux` and `x86_64-windows` link. Both macOS targets
  compile but fail to link SDL3 without the SDK frameworks, so macOS builds on a macOS runner.
- FreeType 2.14.3 and HarfBuzz 14.4.0 from `allyourcodebase` build for all five targets.
  Zig's HTTP client fails TLS to `download.savannah.gnu.org`, so the FreeType tarball needs a
  mirror.
- CI waits for a GitHub remote.

## M1 · Scene and renderer

- Primitives: quad (radii, borders, solid/linear/radial/repeating paints), shadow (outer,
  inset), mono and poly sprites, paths (fill, stroke, dash), backdrop blur, layers.
- Transforms and rounded clips; bounds-tree draw order; instanced batching.
- Atlas (shelf packing, eviction), HiDPI and fractional scale.
- Software adapter detection (lavapipe/WARP) and its reduced-effects mode.

**Exit:** a hand-built scene of the Library page's course card (panel, sheen, shadow, chips,
progress bar) matches a browser screenshot of the same card within the parity threshold.

**Status: done.**

- Quads with linear, radial and repeating gradients over the background color, opacity; outer
  and inset shadows (outer ones never paint under their box); rounded clip chains; affine
  transforms; draw orders from a bounds grid with batching by kind and atlas page; the atlas
  (shelf packing, 1024² pages, least-recently-used page eviction) with mono and poly sprites;
  HiDPI through a device scale; offscreen `snapshot` to PNG.
- Paths: fill (nonzero, even-odd) and stroke (caps, joins, miter limit, dashes), rasterized to
  exact-area coverage masks and cached in the atlas.
- Layers for group opacity, backdrop blur (Gaussian, mirrored edges, as Chromium), and a frozen
  copy of the last frame for the theme reveal.
- Software adapters (llvmpipe/lavapipe, SwiftShader, WARP) are detected by device name;
  `Scene.reduced_effects` then folds group opacity into primitives and skips backdrop blur.
- Exit: `examples/parity.sh card` renders the card in Chromium and in ZUI on the same measured
  boxes, with text hidden. 0.004% of pixels at 1× and 0.001% at 2× differ by more than 2%,
  all on curved 1px border antialiasing. The threshold for this card is 0.1%.
- `examples/parity.sh effects` checks group opacity, backdrop blur and SVG paths the same way:
  0.029% at 1× and 0.017% at 2×, on path edges and dash ends (Skia measures dashes along the
  curve, ZUI along its flattening). The blurred badge is within 26/255 of Chromium's.

## M2 · Text

- FreeType/HarfBuzz font system, bundled fonts, fallback lookup per OS, color emoji.
- Line layout cache, UAX #14 breaking, ellipsis, line clamp, letter spacing, weights.
- Hit testing, caret positions, selection across runs, copy.
- Gamma/contrast tuning against Chrome and WebKit grayscale rendering.

**Exit:** a paragraph, a heading and a code block in Outfit and JetBrains Mono at 13/14/16 px
match browser screenshots; 10,000 cached lines lay out in under 1 ms.

**Status (exit met; started):**

- Done: FreeType 2.14.3 and HarfBuzz 15.2.0 built from source; Outfit and JetBrains Mono
  bundled (`zui.bundled_fonts`); variable weights; HarfBuzz shaping; light-hinted glyphs at
  quarter-pixel positions with Skia's mask gamma, cached in the atlas; greedy line breaking
  at Chromium's opportunities, UAX #14 over the full Line_Break table under Blink's rules; `white-space` normal, nowrap, pre and pre-wrap; letter spacing;
  ellipsis and line clamp; Chromium's vertical metrics; hit testing and caret positions; a
  two-frame layout cache; rich text, with spans of their own font, size, line height, letter
  spacing and color wrapping as one paragraph; selection across paragraphs (drag, double and
  triple click, shift-click, select all) with Chromium's highlight, its bounds and copy to the
  clipboard and primary selection; pointer, key, clipboard and cursor support in the platform;
  font fallback through CSS-like family lists and fontconfig, CoreText or DirectWrite, as
  Chromium on each system picks fonts,
  with files and collection faces loaded from the system, and the bundled Noto Sans and Noto
  Sans Symbols 2 as last resorts; color emoji from bitmap strikes, COLR layers and COLRv1 paint
  graphs, with emoji sequences segmented as Chromium does; synthetic bold as Chromium fakes it; a PNG decoder.
- Exit: `examples/parity.sh text` (heading, paragraph, code block, rich text with inline code
  and a larger span, a line of CJK, Greek, Cyrillic and symbols from fallback fonts, a line of
  color emoji with skin tone, flag, keycap and ZWJ sequences, two lines of synthetic bold, two
  lines of COLRv1 gradients, transforms and blend modes, light-theme panel with clamp and
  ellipsis, a selection from the paragraph into the code block) differs from Chromium on 0.184%
  of pixels at 1× and 0.104% at 2×; the emoji line alone on 0.10% and 0.04%, the bold lines on
  0.35% and 0.21%, the COLRv1 lines on 0.15% and 0.04%. Noto Color Emoji's COLRv1 build in
  place of the system's bitmap font differs on 0.47% and 0.14% of its emoji, at their edges,
  where HarfBuzz and Skia antialias differently. Lines wrap
  identically and glyph positions match; what is left is rasterization detail inside glyphs.
  `text --bench` lays out 10,000 cached lines in 0.46 ms (ReleaseFast). Break opportunities
  agree with ICU on random strings of every Line_Break class, and with where Chromium wraps
  9,387 random strings of ASCII, Latin-1, CJK, Hangul, Indic, Hebrew and emoji in all but 5
  (shaping clusters, and lines Blink's restarted ICU sees as starting the text).
- Left: running the CoreText and DirectWrite lookups on macOS and Windows, which compile and
  pass their system-independent tests here, and parity checks against Chromium there.

## M3 · Core: reactive views, style, layout, input

- App, Window, entities (slot map), signals, derived values, views, auto-tracking, view caching.
- Elements and the element state map; frame arenas.
- Style resolution with tokens, classes, variants; the `Theme` type.
- Layout: flexbox, the grid subset, absolute, overlay, block; layout cache.
- Hitboxes, hover/active/focus, focus handles, actions, keymaps, key contexts, sequences.
- Inspector overlay and Tracy zones.
- Headless test platform and snapshot tests.
- `tools/csszig` (CSS subset → Zig) with its "not translated" report.

**Exit:** the B2Course shell (side rail, top bar, empty Library) renders from styles compiled
out of `tokens.css`, `layout.css` and `primitives.css`, with all 9 theme packs, both modes,
densities and radii switching live.

**Status: done.**

- Done: generational `SlotMap`; signals, derived values and effects with dependency tracking
  rebuilt per run and Reactively's clean/check/dirty propagation, so readers rerun only when a
  value they read changed; styles with lengths (`calc()` of px, density, em, %, viewport units
  and tokens), colors with `color-mix()` and `currentColor`, layered paints, shadows,
  transforms, transitions, typed theme tokens, CSS-ordered cascade with state variants, and
  computed values with inheritance; layout with flexbox (§9: base sizes, automatic minimums,
  wrapping, flexible lengths, align-content, stretch, auto margins, justify-content), grid
  (placement by lines and sparse auto-flow in rows or columns, §11 track sizing with `fr`,
  `minmax()`, `auto` and intrinsic tracks, item alignment), block flow with sibling margins
  collapsing, relative offsets, absolute and fixed boxes, and a per-node size cache. Flex,
  block and grid cases shaped like B2Course's agree with Chromium's rectangles. `div` and
  `text` elements with builders, global ids, text measured through the line cache, and paint
  in CSS order with snapping, gradients, shadows, clips, opacity and transforms; the course
  card is now built from elements and styles and matches Chromium, text included.
  Input: hit testing in paint order (rounded corners, clips, transforms), hover and active
  states, bubbling mouse and click handlers, focus with tab order and `focus_visible`,
  `outline`, key handlers, keymaps with key contexts and multi-key sequences, typed actions;
  the card's buttons hover, press and focus as in B2Course.
  App: views as graph observers with their own arenas, re-rendered only when a signal they
  read changed and otherwise reused across frames; a platform-free window frame loop, an SDL
  runner that sleeps when idle, and a headless driver with text snapshots of the laid-out
  tree; the card example is a view.
  `tools/csszig`: B2Course's tokens, theme variants and classes compile to a Zig file of
  tokens, overlays, a `compose` for the root's attributes and styles; `check-css` builds it
  against ZUI; rules under the root's attributes become `rooted` functions of the attributes,
  and `@media` width rules a class's `media`.
  The shell (`examples/shell`): side rail, top bar and empty Library built from styles
  generated out of `tokens.css`, `layout.css`, `primitives.css`, `views.css`, `agent.css` and
  the theme pack menu, with SVG icons, tiled gradient layers, baseline alignment and the
  static position of absolute boxes. All 9 packs, both modes, densities, radii and the closed
  rail switch live from keys and clicks, and match Chromium within 0.1% of pixels; the three
  packs with grain textures draw them as tiled SVG images (`url()` data URLs, which csszig
  parses into `zui.Svg`).
  Scrolling: containers keep their offsets across frames (or in a view's own `Scroll`),
  reserve classic scrollbar gutters and lay out again when bars appear, and scroll by wheel,
  keys, thumb drags and track presses; the bars are styled from B2Course's
  `::-webkit-scrollbar` rules. The shell's Library scrolled to any offset matches Chromium
  within 0.06%.
  Window regions: undecorated windows move from the app's drag regions and resize from
  their edges through SDL's hit test, and title bar buttons minimize, maximize and close.
  The shell follows B2Course's rule for when to draw its own title bar.
  Narrow windows: paint follows CSS stacking contexts, a `0%` flex basis is indefinite
  against an auto height, and the shell's rail becomes B2Course's drawer below 900 px.
  `SIZE=719,804 examples/parity.sh shell` matches Chromium within 0.04% with the drawer
  closed or open (`SET=drawer=open`).
  Smooth scrolling: wheel, key and track scrolls ease along Chromium's curves and keep their
  speed when more input comes, drawing frames until they end.
  The viewport scrolls: B2Course's narrow page grows past the window and scrolls with
  Chromium's default bars, by wheel, keys, arrows, thumb and track. Held arrows and tracks
  scroll on, and pressed parts paint pressed, both measured in Chromium (`MOUSE=` in
  parity.sh drives the mouse in both).
  `SET=fill=12,page=300 SIZE=719,804 examples/parity.sh shell` matches Chromium within 0.14%
  at any page offset (the reference is captured through DevTools, `examples/shot.mjs`, as
  headless `--screenshot` misplaces a scrolled document).
  Views take props and render again only when they change; stores (`app.global`) and
  watchers (`app.watch`) work as Pinia's and Vue's do; `ui.bind` carries handler arguments.
  Focus moves are scrolled into view as Blink does, and key and mouse-down handlers have a
  capture phase. The F12 inspector outlines and describes the box under the pointer with the
  frame's timings and counts, and `-Dtracy=true` adds Tracy zones to every phase.
- Exit met: the shell renders from styles compiled out of B2Course's CSS, with all 9 packs,
  both modes, densities, radii, the closed rail and the narrow drawer switching live, within
  0.1% of Chromium's pixels.
- Left for later milestones: touchpad momentum (SDL3 reports no scroll phases; a native
  backend), the CI matrix (M0) and macOS and Windows runs (M2, M7).

## M4 · Animation

- Transitions (paint and layout properties, delays, per-index delays, retargeting).
- Keyframes with iteration, direction, fill; comptime keyframe definitions.
- Presence (enter/leave, `out_in`), leave layers.
- Window reveal (circle), reduced motion, visibility-gated scheduling, occlusion.

**Exit:** every animation in the requirements' motion table runs in the shell and its pages at
the display's refresh rate with frame CPU under 2 ms, recorded with Tracy on the slowest
target machine (the Linux laptop where WebKitGTK stutters today).

## M5 · Components and rich content

- Kit: button, icon button, segmented control, select, checkbox/toggle, text input, text area,
  scroll view, split pane, modal/sheet, slide panel, toast, tooltip, menu, command palette,
  pager.
- Markdown view (md4c) with code blocks, tables, links; code view with token colors.
- SVG image with pan and zoom; icon set (from `AppIcon.vue`'s paths).
- IME composition, clipboard, drag and drop (files in).

**Exit:** Library, Course, Plugins and Settings screens ported in B2Course pass the parity
harness.

## M6 · Editor

- Rope buffer, undo tree, multi-cursor-free selections, soft wrap, line numbers, active line.
- tree-sitter incremental highlighting mapped to `--c-*` tokens.
- Vim mode: normal/insert/visual/visual-line, motions, operators, counts, text objects,
  registers, `.` repeat, search, `:` commands registered by the app; cursor shapes.
- Diagnostics (lint gutter and underlines), search panel.

**Exit:** the Studio screen with a C++ lab edits, saves, runs tests and shows diagnostics; the
vim test-suite (ported from `engine.test.ts` plus editor cases) passes.

## M7 · Platform polish (needed for B2Course 0.4)

- Client-side title bar on Windows and Linux (drag, snap, double-click maximize), traffic
  lights on macOS.
- File dialogs (portal on Linux), open URL, app data dirs, single-instance hook,
  light/dark system theme following.
- Window state persistence (size, position, maximized).

**Exit:** B2Course 0.4 release candidates installed and used on Linux (Wayland + X11,
NVIDIA + Intel/AMD), Windows 11 and macOS.

## After 0.4

- AccessKit accessibility tree.
- Bidirectional text.
- CPU scene renderer, if software Vulkan/D3D12 turn out not to be enough.
- Optional native platform backends (AppKit first) where SDL3 limits the app.
- Multiple windows, menus, system tray.

## Risks

| Risk | Impact | Mitigation |
| --- | --- | --- |
| SDL3 or a C dependency does not build with Zig 0.17.x | blocks everything | M0 first; vendor and patch build scripts; the zig-gamedev and allyourcodebase ports are references |
| Text does not look like the browser's | parity fails visibly on every screen | bundled fonts and one rasterizer everywhere; gamma tuning in M2 against screenshots |
| Editor + vim is the largest single piece | delays 0.4 | M6 can start right after M2 in parallel with M3–M5; scope vim to what `@replit/codemirror-vim` users touch |
| Mermaid parity and per-pack theme colors | diagrams look different | merman's theme variables; fall back to the course's own SVG; check with the parity harness |
| Wayland diversity (compositors, NVIDIA) | the original motivation | SDL3's Wayland backend, tested on Hyprland/GNOME/KDE in M7; X11 fallback |
| Scope creep into a browser | never finishes | the cascade is local, no selectors at runtime, the CSS compiler rejects what is not in requirements.md |
