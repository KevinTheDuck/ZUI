# Research: where the time goes today, what GPUI does, and what Zig has

## 1. Why the Tauri app is slow

B2Course 0.3.x renders a Vue app in the system webview: WebKitGTK on Linux, WebView2 on
Windows, WKWebView on macOS. The git history of 0.3.4–0.3.6 is mostly fighting this
(DMABUF and NVIDIA on Wayland, software-rendered WebKitGTK, skipping View Transitions on
WebKitGTK, moving drift animations onto composited layers). The costs are structural:

1. **Layout-affecting animations.** Side panels animate `width` over 0.46 s, the rail animates
   `width`, the theme strips animate `left` and `width`. Each frame of those runs style recalc,
   layout and paint for the whole affected subtree, which in studio includes CodeMirror's DOM.
   Browsers can only keep `transform` and `opacity` off the main thread.
2. **Theme changes restyle the whole document.** A theme or pack switch changes ~45 custom
   properties at the root; every element using them (most of them, through 73 `color-mix()`s)
   is restyled and repainted, then the View Transition snapshots the page twice.
3. **Effects that are expensive in WebKitGTK.** `backdrop-filter`, large `box-shadow`s that
   transition, layered gradients: cheap on a GPU, expensive when WebKitGTK falls back to
   software compositing, which it does on many Linux setups.
4. **The webview is a black box.** Its compositor, driver workarounds and frame pacing differ
   per platform and per WebKitGTK version, so the same CSS is smooth on macOS and stutters on a
   Linux laptop, and there is nothing in the app to tune.
5. **Two runtimes and an HTTP hop.** The Zig backend runs as a sidecar; every UI action is a
   JSON request over loopback plus a JS/Vue update.

A native renderer fixes 1–4 by construction: layout of a few thousand boxes takes tens of
microseconds in compiled code, theme tokens are a table swap, shadows and gradients are a few
ALU instructions per pixel in a shader, and the app owns frame pacing on every platform.
5 disappears when the UI links the backend directly.

## 2. GPUI (Zed's UI framework): what to copy

GPUI is the reference point the user picked, and its design fits these needs well.

**Hybrid immediate/retained model.** State lives in *entities* (retained, reference-counted,
owned by the `App`). Views are entities that implement `render`, which builds a fresh *element*
tree every frame (immediate). Elements are cheap, arena-allocated descriptions. A view only
re-renders when it is notified (`cx.notify()`); otherwise the previous frame's output for that
view is reused (view caching). This gives React/Vue-style declarative code with no virtual DOM
diff, and makes "what changed" explicit.

**Three-phase element lifecycle.** `request_layout` (build the layout tree, Taffy computes
flexbox/grid), `prepaint` (bounds are known: register hitboxes, compute scroll, prepare text),
`paint` (emit primitives). Hit testing uses the previous frame's hitboxes, so hover state is
immediate.

**A scene of primitives, batched by kind.** Painting produces flat arrays of quads (SDF rounded
rects with borders), shadows (analytic Gaussian blur of a rounded rect), underlines, monochrome
sprites (glyphs, icons from an atlas), polychrome sprites (images, color emoji), paths and
surfaces. A bounds tree assigns draw orders so non-overlapping primitives batch into one
instanced draw call per kind. A complex editor window is a few dozen draw calls.

**Text.** Platform text systems for font discovery and shaping (CoreText, DirectWrite, and
cosmic-text on Linux), glyphs rasterized into a texture atlas with subpixel-position variants, and
a line layout cache keyed by text and style that survives across frames.

**Styling.** A Tailwind-like builder (`div().flex().gap_2().bg(color).rounded_md()`), with
`hover`, `active`, `focus` variants.

**Input.** Actions (typed commands), keymaps with key contexts (bindings depend on what is
focused), multi-stroke bindings, focus handles.

**Animation.** `with_animation(id, Animation::new(duration).with_easing(f), |el, delta| …)`:
an element-level animator that requests the next frame while running.

**Platform and GPU.** GPUI owns its platform layers: AppKit on macOS, Win32 on Windows, Wayland
and X11 on Linux. Renderers: Metal on macOS, DirectX on Windows, and on Linux it moved from
Blade (Vulkan) to wgpu in late 2025/2026, with a CPU fallback renderer for machines without a
usable GPU ([zed#63936](https://github.com/zed-industries/zed/pull/63936),
[discussion #57066](https://github.com/zed-industries/zed/discussions/57066)).

**Where GPUI falls short of what B2Course needs.**

| Gap | Why it matters here | ZUI's answer |
| --- | --- | --- |
| No implicit transitions: animating a hover color or a width means writing an animator | B2Course has ~100 CSS transitions | styles carry `transition` specs; a changed value animates by itself |
| No leave animations: an element removed from the tree is gone that frame | 24 `<Transition>`s with leave animations | presence: removed keyed children keep painting while they leave |
| Limited transforms (no general transform on an element subtree) | `scale(0.95)` on press, `translateY` entrances, rotated text | every primitive carries an affine transform index |
| No gradients beyond linear, no backdrop blur, no inset shadows | used by the design | added to the quad and shadow shaders, blur as a pass |
| Closure-heavy API, Rust-only | — | Zig: bound handlers instead of closures (see api.md) |
| Very large, owns three platform layers | one person maintains B2Course | SDL3 as the first platform layer (see 4) |

## 3. The Zig ecosystem (December 2026)

| Project | What it is | Fit |
| --- | --- | --- |
| [DVUI](https://github.com/david-vanderson/dvui) ([devlog](https://david-vanderson.github.io/log/2026)) | The most mature Zig GUI. Immediate mode; backends SDL2/SDL3/raylib/web and a new `wio` backend (OpenGL); AccessKit integration | Good for tools; immediate mode and its widget styling do not reach this design's look or motion. Worth reading for its AccessKit and SDL3 integration |
| [wio](https://codeberg.org/y0z0ng/wio) | Zig platform abstraction: windows, events, clipboard, dialogs, GL/Vulkan WSI, recent Metal work | Promising, pure Zig, young; no published parity matrix for Wayland/macOS/Windows. Candidate for a later platform backend |
| [SDL3](https://wiki.libsdl.org/CategoryGPU) via [allyourcodebase/SDL3](https://github.com/allyourcodebase/SDL3) or [castholm's port](https://ziggit.dev/t/sdl3-ported-to-the-zig-build-system-with-example-games/7606) | Windows/input/IME/clipboard/file dialogs/hit testing on all platforms; SDL_GPU: Vulkan, Metal, D3D12. Builds with `zig build`, cross-compiles | First platform and GPU backend (decision below) |
| [Clay](https://github.com/nicbarker/clay) | C layout library, flexbox-like, microsecond layout | Not CSS-compatible (no grid, different sizing semantics): parity would drift. ZUI writes its own CSS-semantics layout, borrowing Taffy's algorithms |
| Slint-zig | Zig bindings to Slint (Rust) | Brings a Rust toolchain and its own markup; no |
| Ghostty (Zig terminal) | Not a library, but its font stack (FreeType + HarfBuzz + fontconfig, CoreText) is Zig-built and MIT | Reference for building and binding the text stack |

## 4. Decisions

| Question | Options | Decision and why |
| --- | --- | --- |
| Immediate, retained or hybrid | DVUI-style immediate; GTK-style retained; GPUI hybrid | **GPUI hybrid**, with Vue-style auto-tracking of state reads so views re-render without manual `notify` |
| Platform layer | own AppKit/Win32/Wayland/X11 (GPUI); wio; SDL3 | **SDL3 behind a `Platform` interface.** It is the most tested Wayland/X11/Win32/Cocoa layer available to C/Zig (fractional scaling, IME, xdg-decoration, hit testing for custom title bars, portals for file dialogs) and builds from source with `zig build`. The interface lets a native backend replace it per platform later if SDL3 limits something (macOS vibrancy, native menus) |
| GPU API | per-platform Metal/D3D/Vulkan (GPUI); wgpu (Rust); OpenGL; SDL_GPU | **SDL_GPU.** One API over Vulkan, Metal and D3D12 in a C library already in the build. wgpu means a Rust toolchain; OpenGL is deprecated on macOS; three hand-written backends triple the work |
| Shaders | per-API hand-written (GPUI); one source cross-compiled | **One HLSL source**, compiled offline to SPIR-V, MSL and DXIL (`glslc`, `spirv-cross`, `dxc`; SDL_shadercross once packaged); the generated blobs are committed so a normal build needs no shader tools. The shader set is small (quad, shadow, sprite, path, blur, composite) |
| No GPU | none; CPU renderer (GPUI has one) | **Software drivers first** (Mesa lavapipe on Linux, WARP on Windows; macOS always has Metal), a CPU scene renderer later only if that proves insufficient |
| Text | platform APIs per OS (GPUI); FreeType + HarfBuzz everywhere | **FreeType + HarfBuzz on every platform** with bundled fonts: identical metrics and line breaks on all three OSes, which 1:1 parity needs. System font lookup (fontconfig, CoreText, DirectWrite) only for fallback glyphs |
| Layout | Taffy port; Clay; Yoga | **Own engine with CSS semantics** (flexbox, the grid subset in requirements.md, absolute, block for rich text), following Taffy's algorithms and caching |
| Markdown | write a parser; md4c (C); cmark-gfm | **md4c**: small, fast, CommonMark + tables, a SAX-style API that maps directly onto building elements |
| Syntax highlighting (editor) | port CodeMirror's Lezer grammars; tree-sitter | **tree-sitter** (C, builds with Zig, grammars exist for every language B2Course highlights) |
| SVG (diagrams, icons, theme textures) | own parser; nanosvg; PlutoSVG; resvg | **PlutoSVG/plutovg** (C, MIT): rasterize to textures, re-rasterize after zoom settles. Icons are rasterized per pixel size into the atlas, as GPUI does |
| Mermaid | keep a webview for it; JS engine; native port | **[merman](https://docs.rs/crate/merman/latest)** (Rust reimplementation pinned to Mermaid 11, with a C ABI, `merman-ffi`) linked as a static library; [mmdr](https://github.com/1jehuang/mermaid-rs-renderer) as the alternative. This is the one Rust dependency and lives in B2Course, not in ZUI |
| Accessibility | none; AccessKit | **AccessKit (C bindings)**, designed in from the start (roles and labels on elements), shipped after 0.4 |
| Styling API | Tailwind-like chain; CSS strings; typed structs | **Typed style structs with decl literals** plus composable classes, and a build-time tool that compiles a CSS subset (tokens, classes, keyframes) to Zig to make porting the existing stylesheets mechanical |

## Sources

- [zed-industries/zed PR #63936: software rendering for systems without a GPU](https://github.com/zed-industries/zed/pull/63936)
- [zed-industries/zed discussion #57066: renderer selection, DirectX first on Windows, WGPU on Wayland/X11](https://github.com/zed-industries/zed/discussions/57066)
- [GPUI animation element source](https://docs.rs/gpui/0.2.1/src/gpui/elements/animation.rs.html) and [the GPUI book on animations](https://matinaniss.github.io/gpui-book/animations/animation.html)
- [SDL3 GPU API](https://wiki.libsdl.org/CategoryGPU), [allyourcodebase/SDL3](https://github.com/allyourcodebase/SDL3), [SDL3 on the Zig build system](https://ziggit.dev/t/sdl3-ported-to-the-zig-build-system-with-example-games/7606)
- [DVUI](https://github.com/david-vanderson/dvui), [DVUI devlog 2026](https://david-vanderson.github.io/log/2026)
- [wio](https://codeberg.org/y0z0ng/wio)
- [Clay](https://github.com/nicbarker/clay)
- [merman](https://docs.rs/crate/merman/latest), [mermaid-rs-renderer (mmdr)](https://github.com/1jehuang/mermaid-rs-renderer)
- [Zig 0.16 release notes (std.Io)](https://ziglang.org/download/0.16.0/release-notes.html)

Some of the GPUI renderer facts come from secondary write-ups; confirm against the `gpui` and
`gpui_wgpu` crates before relying on details. Everything here is a design input, not a
dependency on GPUI.
