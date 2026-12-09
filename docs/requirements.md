# Requirements: what B2Course's UI needs

weft is a general library, but its first job is to render B2Course 0.4 at 1:1 parity with the
Vue 3 frontend of 0.3.6, faster. This file is the inventory that "parity" is measured against.
It was taken from `frontend/src` (about 19,000 lines: 45 Vue components, 5 stylesheets of
4,300 lines) and `packages/plugin-sdk`.

Each row says what the web app uses, how much, and what weft must provide. **P0** blocks the
first ported screen, **P1** blocks 0.4, **P2** can follow 0.4.

## Visual styling

| Web feature | Use in B2Course | weft feature | Pri |
| --- | --- | --- | --- |
| CSS custom properties as theme tokens | ~45 tokens × dark/light × 9 theme packs, plus custom packs derived at runtime (`customTheme.ts`) | `Theme` struct of typed tokens; packs as data; custom pack derivation ported to Zig | P0 |
| Root data attributes switching tokens (`data-theme`, `-pack`, `-accent`, `-uifont`, `-codefont`, `-uisize`, `-codesize`, `-density`, `-radius`, `-motion`, `-grid`, `-zen`, `-cursor`, `-wrap`) | 14 settings | `Settings → Theme` resolution; one frame re-render on change | P0 |
| `calc(36px * var(--d))` density scaling | everywhere | `Len.d(36)`: lengths scaled by the density factor at resolve time | P0 |
| `em` sizes relative to `--fs` | everywhere | `Len.em(0.93)` | P0 |
| Corner radius scale `--r-xs … --r-pill` | every rounded element | radius tokens; per-corner radii | P0 |
| `border` (1px, token colors) | everywhere | per-side border widths and colors in the quad shader | P0 |
| `box-shadow`, multiple, including `inset` | 40 | SDF shadow primitive (outer and inset), several per element | P0 |
| `linear-gradient` (incl. the `--sheen` layer over a panel color) | 35 | gradient paint on quads, layered backgrounds | P0 |
| `radial-gradient` (ellipse at x% y%) | 28 (theme-pack textures, ripple) | radial gradient paint | P1 |
| `repeating-linear-gradient` | theme textures | repeating gradient mode | P1 |
| SVG data-URI background tiles | theme textures | SVG rasterized once to a texture, tiled image paint | P1 |
| `color-mix(in srgb, …)` | 73 | resolved at style time (`Color.mix`, done) | P0 |
| `opacity` | many | element and group opacity (offscreen layer when children overlap) | P0 |
| `backdrop-filter: blur(2–10px)` | 4 (scrims, floating bars) | backdrop blur primitive (dual Kawase) | P1 |
| `filter: brightness()` | 1 (button hover) | color multiply on the element | P2 |
| `mask` | logo only | alpha mask from an SVG | P2 |
| `mix-blend-mode` | view transition only | not needed (theme reveal is built in) | – |
| `::selection` wash | reader, editor | selection color token | P0 |
| Styled scrollbars (10px, rounded thumb) | everywhere | scrollbar paint in `ScrollView`, overlay or gutter | P0 |
| Dot-grid / texture background layer | `.bg-grid` | background layer element; textures as above | P1 |

## Layout

| Web feature | Use | weft feature | Pri |
| --- | --- | --- | --- |
| Flexbox: direction, wrap, grow/shrink/basis, align, justify, gap, min/max sizes | the main layout model | full CSS flexbox | P0 |
| CSS Grid | 32 uses, all explicit tracks: `px`, `fr`, `minmax(0, 1fr)`, `minmax(280px, 1fr)`, `repeat(n, …)`, `auto` | grid with explicit tracks and spans; no auto-fill, no named areas needed | P0 |
| Absolute/fixed positioning with `inset` | overlays, badges, toasts | absolute positioning; overlay layer for fixed | P0 |
| `overflow: hidden/auto`, scrolling | everywhere | clip and `ScrollView` | P0 |
| `text-overflow: ellipsis`, `white-space: nowrap` | 24 | single-line truncation | P0 |
| `-webkit-line-clamp` | 1 | multi-line clamp with ellipsis | P1 |
| `@media (max-width: 900px)` | 14 | window-size queries | P0 |
| `@container (max-width: 620/500/400px)` | workspace toolbar | container queries (size of an ancestor from layout) | P1 |
| `writing-mode: vertical-rl` | theme strip names | rotated text (transform) is enough | P2 |
| `<Teleport>` | 3 (modals, menus) | overlay layer / portal | P0 |
| `ResizeObserver` | heatmap, studio width | layout callbacks with the element's size | P0 |

## Motion

The reason for the port. The web app has 22 `@keyframes`, 101 `transition:` declarations,
24 Vue `<Transition>`s, staggered entrances and a circular theme reveal.

| Web feature | Use | weft feature | Pri |
| --- | --- | --- | --- |
| `transition:` on paint properties (color, background, border, shadow, opacity, transform) | ~100 | implicit transitions: changing a styled value animates it | P0 |
| `transition:` on layout properties (`width` of side panels 0.46s, `left`, `top`, `max-height`, `margin`) | ~20 | animated layout inputs, relayout of the affected subtree per frame | P0 |
| `transition-delay`, including per-item (`calc(var(--i) * 32ms + 90ms)`) | rail items, strip labels | delay and per-index delay | P0 |
| `@keyframes` enter animations (`rise`, `pop`, `fade`, `sheetIn`, `toastIn`) | `.enter`, `.pop`, `.stagger > *` | keyframe tracks on enter | P0 |
| Infinite animations (`spin`, `pulse`, `shimmer`, `flow`, `ts-drift`, `te-drift`) | spinners, progress, theme textures | looping keyframes; only drive frames while visible | P0 |
| `stroke-dashoffset` animations (`draw`, `flow`), SVG progress ring | checks, diagrams, top bar | dashed path strokes with animatable offset | P1 |
| Vue `<Transition>` enter/leave, `mode="out-in"` (breadcrumbs) | 24 | presence: keyed children keep painting while their leave animation runs | P0 |
| Easing `cubic-bezier(.2,.8,.2,1)` and an overshooting spring `cubic-bezier(.34,1.56,.64,1)` | everywhere | CSS-exact bezier solver (done) | P0 |
| Circular theme reveal (View Transitions API, ripple fallback) | theme and pack changes | built-in snapshot + circle clip reveal | P0 |
| `data-motion="reduced"` | setting | global motion scale (0 = jump to end) | P0 |
| `will-change`, `translateZ(0)` | 3 | not needed: everything is GPU-composited | – |

## Text

| Web feature | Use | weft feature | Pri |
| --- | --- | --- | --- |
| Web fonts: Outfit, Inter, Space Grotesk (UI); JetBrains Mono, IBM Plex Mono, Fira Code (code) | loaded from Google Fonts at runtime today | bundled font files (all OFL); fallback to system fonts for missing glyphs | P0 |
| Font weights 300–600 | everywhere | weight selection (static or variable fonts) | P0 |
| Grayscale antialiasing (`-webkit-font-smoothing: antialiased`) | global | grayscale glyph atlas with subpixel positioning; gamma tuned to match | P0 |
| Rich text: markdown rendered to HTML (`markdown-it`, 8 `v-html`) | lessons, agent chat | rich text runs, block layout for markdown | P0 |
| Syntax-highlighted code blocks (own keyword highlighter) | lessons | code view with token colors (`--c-kw` …) | P0 |
| Text selection across paragraphs + floating "Ask about this" button at the selection rect | reader | selection areas spanning many text runs, selection bounds | P1 |
| Text inputs, textareas, selects | settings, search, agent prompt, plugins | `TextInput`, `TextArea`, `Select`; IME composition; clipboard | P0 |
| Emoji, CJK in course content | possible in books | fallback fonts; color glyphs | P1 |

## Interaction

| Web feature | Use | weft feature | Pri |
| --- | --- | --- | --- |
| `:hover`, `:active`, `:focus-visible`, `:disabled` | all controls | interaction states as style variants | P0 |
| Global keyboard handling, capture phase, vim layer (`engine.ts`), leader key, which-key HUD, `:` command bar | app-wide | actions, keymaps, key contexts, multi-key sequences with pending state | P0 |
| `Ctrl+K` palette, `Ctrl+J`, `Ctrl+\`, `Ctrl+,`, `Ctrl+S`, `Ctrl+Enter` | app-wide | keymap | P0 |
| Drag to resize split panes (studio editor width, output height) | studio | drag handlers, pointer capture, cursor shapes | P0 |
| Tooltips (`title`) | many | tooltip | P1 |
| Custom title bar: drag region, window controls on Windows/Linux | desktop | hit-test regions (drag, caption buttons), window commands | P0 |
| Open links in the system browser, save to Downloads, open-file dialog | desktop | platform services | P0 |
| Accessibility (`aria-label`, roles) | throughout | accessibility tree (AccessKit) | P2 |

## Content components that are libraries today

| Today | Use | 0.4 replacement | Pri |
| --- | --- | --- | --- |
| CodeMirror 6 + `@replit/codemirror-vim` + 8 language modes + lint | studio editor | `weft.editor`: rope buffer, tree-sitter highlighting, vim mode, diagnostics, line numbers, active line, cursor shapes, wrap | P1 |
| Mermaid 11 (lazy-loaded) | diagrams | Mermaid → SVG in native code (merman), then weft's SVG image with pan and zoom | P1 |
| Inline SVG icons (`AppIcon.vue`) | everywhere | icon set as vector paths, rasterized into the atlas per size | P0 |
| Frontend plugins: JS modules mounting into a DOM element (`registerBlock`, `registerWorkspacePane`) | `interview-drill` | not a library concern: B2Course needs a native plugin UI contract (see the 0.4 plan) | P1 |

## Non-functional targets

| Metric | Target |
| --- | --- |
| Frame time, typical screen, mid-range laptop at 1440p | ≤ 2 ms CPU, ≤ 2 ms GPU |
| Frame time, worst case (theme reveal, studio with editor and output, panel resize) | ≤ 6 ms CPU, never a dropped frame at 120 Hz |
| Idle | 0% CPU: no frames are produced unless something changed or a visible animation runs |
| Startup to first frame | ≤ 150 ms |
| Memory | ≤ 120 MB RSS with a course open in studio |
| Input latency | one frame |
| Platforms | Linux (Wayland and X11, x86_64 and ARM64), Windows 10+ (x86_64), macOS 12+ (Apple Silicon and Intel) |
| Without a working GPU driver | still runs (software Vulkan/D3D12 or a CPU renderer) |
