# Architecture

ZUI combines three things: GPUI's rendering model (state in entities, a fresh element tree per
frame, a batched GPU scene), Vue's authoring model (reactive state that tracks its own readers,
styles with transitions, enter/leave animations) and SDL3's reach (one platform and GPU layer for
Linux, Windows and macOS).

```
 app code      views (render fns) · stores (signals) · actions & keymaps
 ───────────────────────────────────────────────────────────────────────────────
 ZUI           reactive ─► element tree ─► style resolve ─► layout ─► paint ─► scene
               (signals,     (per-frame       (tokens,       (flex,     (prims,
                views)        arena)           variants,      grid,      layers)
                                               transitions)   text)        │
               anim (timelines, presence) ─── feeds values into style ──┘   │
               text (FreeType, HarfBuzz, atlas, line cache)                │
 ───────────────────────────────────────────────────────────────────────────┼───
 backends      Platform: SDL3 (Wayland, X11, Win32, Cocoa)        GPU: SDL_GPU ◄┘
                                                                   (Vulkan, Metal, D3D12)
```

## 1. The frame

A frame is produced only when something asked for one: an input event, a signal write, a
running visible animation, a window resize, or an async result. Idle windows cost nothing.

1. **Events.** Platform events are dispatched against the *previous* frame's hitboxes and focus
   tree (as in GPUI), so hover and click targets are exact without waiting for layout.
2. **Update.** Handlers write signals. Each write marks the views that read that signal as
   dirty and schedules a frame.
3. **Render.** Dirty views run `render`, which returns an element tree allocated in the frame
   arena. Clean views reuse their previous subtree, layout and scene range (view caching).
4. **Style.** Each element's style is resolved as CSS specificity orders it: classes in order,
   then their variants for the states the element is in (`hover`, `focus_visible`, `selected`,
   `active`, `disabled`), then its own style and own variants, with token references looked up
   in the current `Theme`. If a resolved value differs from last frame and
   the element has a `transition` for that property, the animation system takes over the value.
5. **Layout.** Only subtrees whose inputs changed are laid out again (per-node cache keyed by
   style hash and constraints, as in Taffy). Text is measured through the line layout cache.
6. **Prepaint.** Final bounds are known: hitboxes are registered, scroll offsets clamped,
   container queries and layout callbacks run (a view whose query result changed is re-rendered
   in the same frame, at most twice).
7. **Paint.** Elements append primitives to the scene. Leaving elements (presence) replay their
   frozen primitives with the animated transform and opacity.
8. **Render.** The scene is sorted into batches and submitted with one instanced draw per batch.
   The swapchain presents with vsync; frame pacing comes from presentation feedback.

## 2. Reactivity (the Vue part)

```zig
const Courses = struct {
    list: Signal([]const Course),
    current_id: Signal(?CourseId),
    current: Derived(?*const Course),   // recomputed only when list or current_id change
};
```

- **`Signal(T)`** holds a value. `get(cx)` returns it and, when called during a view's
  `render`, records that view as a reader. `set(cx, v)` / `update(cx, f)` store the value,
  compare (for types that support `eql` or are plain data), and dirty the readers.
- **`Derived(T)`** is a memoized function of other signals (Vue `computed`). It records its own
  dependencies the same way, and is recomputed lazily on the next `get` after a dependency
  changed.
- **Views** are structs with `pub fn render(self: *Self, cx: *RenderCx) *Element`. A view is
  re-rendered when a signal it read changed, when its own fields were mutated through
  `cx.notify()`, or when its parent passed it different props.
- **Stores** are app-global entities (like Pinia stores): `cx.global(CoursesStore)`.
- **Effects** (`cx.watch(signal, handler)`) run after the update phase, for side effects such
  as persisting settings.

Dependency tracking is a list of `(signal id, view id)` edges rebuilt on each render of a view,
so a branch that stops reading a signal stops depending on it, as in Vue. Entities live in a
generational slot map; handles are 64-bit ids, so a stale handle is detected instead of
dangling.

Built so far (`app`):

- **Views.** `app.view(T, value)` makes a view, and its handle's `element(cx)` places it in a
  parent's tree. Each view is a graph observer with its own arena. A signal write marks the
  views that read it, and the next frame renders those views again, each inside `begin`/`end`
  so its edges are rebuilt.
- **Caching.** A view that is not dirty keeps its element tree from earlier frames. A view
  element is resolved by the frame to the view's current root and takes no box of its own, so
  parent and child render independently.
- **Retained layout.** A frame whose views, input states, theme, viewport and scale are all
  unchanged (a smooth scroll, a repaint) reuses the last layout. When only states changed (a
  hover), styles are resolved again for the boxes whose states or inherited values changed,
  and layout runs only if one of those changes a layout input. Anything else rebuilds the
  tree, reusing the resolved style of each element whose view kept its tree. A theme rewritten
  in place must go through `app.setTheme`, which bumps the version the frame compares.
- **Windows.** `Window` is the platform-free frame loop: events go to input, the graph is
  flushed, and changed views render, lay out and paint. `run` drives it with SDL and sleeps
  when idle. `Headless` drives it in tests, with simulated pointer and keys, a stub atlas, and
  `dump` for text snapshots of the laid-out tree.
- **Handlers.** `cx.on(self, View.select, .{i})` binds a method and its arguments, copied into
  the view's arena. The method takes `(self, *EventCx, args…)`, with the event or action
  after `*EventCx` when it has one; `EventCx` gives `app`, the window, `notify()` (render this
  view again), `focus`, `blur` and `reveal`. `Handler.of(ptr, fn)` and `ui.bind` remain for
  handlers outside views.
- **Props.** A view with a `props` field is placed with `child.withProps(cx, p)`: when `p`
  differs from what it has (compared by content, as `reactive.same` compares), it takes them
  and renders again; otherwise its tree is kept. `cx.mount(key, T, value)` does the same for
  child views the parent does not hold: it makes the view on first use, keeps it while the
  parent's renders place it under that key, and releases it when a render leaves it out.
- **Stores.** `app.global(T)` is the app's one `T`, made on first use from `T.init(app)` (which
  may fail and may ask for other stores) or from field defaults, and freed with the app,
  newest first.
- **Watchers.** `app.watch(&signal, ctx, f)` calls `f(ctx, old, new)` after each change of a
  `Signal` or `Derived`, not at first, when the graph is flushed after a frame's events and
  before it renders; `app.unwatch` stops it.

**Handlers without closures.** Zig has no closures, so event handlers are *bound methods*: a
function pointer, the receiving entity's id, and a small argument tuple copied into the frame
arena. A comptime-generated trampoline restores the types:

```zig
.on_click = cx.bind(self, Studio.selectStep, .{ idx })
// fn selectStep(self: *Studio, cx: *EventCx, ev: *const Click, idx: usize) void
```

**Async.** `cx.spawn(self, Studio.loadChapter, .{ id })` runs work on the background executor
(built on `std.Io`); its result is delivered to a method on the foreground thread, which writes
signals. UI code never blocks the frame.

## 3. Elements

Elements are plain data in the frame arena: kind, key, style reference, children, handlers,
accessibility info. The built-in kinds are deliberately few:

| Element | Purpose |
| --- | --- |
| `div` | box: layout container, background, border, shadow, clip, scroll, events |
| `text` | a run of styled text, or rich text (spans) |
| `img` | raster image or rasterized SVG |
| `icon` | an icon from the icon set, tinted with the text color |
| `path` | vector path: fill, stroke, dash, dash offset |
| `canvas` | custom paint callback (heatmap, progress rings, diagram overlays) |
| `view` | an embedded child view (its own render and cache boundary) |
| `overlay` | portal into the window's overlay layer (modals, menus, toasts, tooltips) |
| `presence` | keyed children with enter/leave animations |
| `custom` | any struct implementing the element interface (editor, markdown, scroll view) |

The **element interface** mirrors GPUI's: `requestLayout`, `prepaint`, `paint`, plus optional
`a11y`. Components that need retained per-element state across frames (scroll position, text
input cursor, animation state) keep it in an **element state map** keyed by the element's
*global id*: the path of keys from the view root. Keys are explicit for list items
(`.key = item.id`) and positional otherwise.

Built so far: `div` and `text`, made with `ui.div(cx, .{ .class = …, .style = … })`,
`ui.text` and `ui.textf` and nested with `.child()`. Builders never fail: when the arena runs
out they return `ui.none`, which appending ignores, and the frame reports the failure once.
Classes are shared static styles; an element's own style is copied into the arena. `Frame`
computes styles down the tree, builds the layout tree (text leaves measure through the line
cache, widths rounded up to Blink's 1/64 px), lays it out, and paints: outer shadows, the
background layers (a solid color and one gradient share a quad), the border, inset shadows,
text aligned per `text-align`, then children clipped to the padding box, in CSS paint order.
A stacking context (the root, a positioned box with a z-index, a fixed or sticky box, a
z-indexed flex or grid item, or a box with opacity, a transform or a backdrop blur) gathers
the positioned boxes and nested contexts in its subtree that no nearer context holds, and
paints them by level: negative z-index under its in-flow content, z-index auto and zero
over it in tree order, then positive z-index. Each paints inside its ancestors' clips and
bubbles events to its parent as usual, so a drawer with `z-index: 72` inside a plain
relative box covers a status bar with `z-index: 6` beside it, as in Chromium.

## 4. Style

A `Style` is a struct of optional properties, so styles merge field by field (the cascade):

```zig
pub const Style = struct {
    display: ?Display = null,          // flex, grid, block, none
    flex: ?FlexProps = null, grid: ?GridProps = null,
    width: ?Len = null, height: ?Len = null, min_width: ?Len = null, ...
    padding: ?Edges(Len) = null, margin: ?Edges(Len) = null, gap: ?Gap = null,
    position: ?Position = null, inset: ?Edges(Len) = null, z: ?i16 = null,
    overflow: ?Overflow = null,
    background: ?[]const Paint = null, // layered: solid, linear, radial, repeating, SVG image
    border: ?Border = null, radius: ?Corners(Len) = null,
    shadow: ?[]const Shadow = null,    // several, outer or inset
    opacity: ?f32 = null, transform: ?Transform = null, backdrop_blur: ?Len = null,
    font: ?FontRef = null, font_size: ?Len = null, weight: ?u16 = null, color: ?ColorRef = null,
    line_height: ?f32 = null, letter_spacing: ?Len = null, text_overflow: ?TextOverflow = null,
    line_clamp: ?u8 = null, white_space: ?WhiteSpace = null, cursor: ?Cursor = null,
    transition: ?[]const Transition = null,
    // state variants, merged on top when the state applies
    hover: ?*const Style = null, active: ?*const Style = null,
    focus_visible: ?*const Style = null, disabled: ?*const Style = null,
    selected: ?*const Style = null,
};
```

- **Lengths** are `px`, `d` (px × density, for `calc(Npx * var(--d))`), `em` (× font size),
  `pct`, `fr`, `auto`, and `min/max` of two lengths. Resolved at style time.
- **Colors and paints** reference theme tokens or literal colors; `color-mix()` and
  `currentColor` are resolved with the computed style, so painting never mixes colors.
- **Classes** are `const` styles, composed in order: `.class = &.{ cls.btn, cls.sm }`.
- **Tokens** are typed indices (`ColorToken`, `LenToken`, `EaseToken`, `FontToken`,
  `ShadowToken`, `PaintToken`) that the app names, one per CSS custom property; the generated
  styles refer to them (`.{ .token = tok.panel_2 }`).
- **Theme** holds the tokens' values, composed by the app from parts that switch on their own:
  a palette per pack and mode, radii per corner setting, sizes per font-size setting, and the
  density factor. A theme change swaps the struct and re-renders once.
- **Computed style** (`Computed.compute`) turns a cascaded style into values: tokens looked up,
  em, density and viewport units in pixels, inherited properties taken from the parent;
  percentages stay for layout. Paints, shadows and grid tracks go to the frame arena.
- **Media rules** sit on the style they refine: `.media = &.{ .{ .max_width = 1280, .style =
  &.{...} } }` applies after the classes' bases when the viewport matches, and under state
  variants, as CSS orders them.
- **The cascade is local.** There are no descendant selectors at runtime. The web app's
  descendant rules (`.app[data-theme=light] .x`, `.strip.open .label`) become either theme
  data or explicit props passed to children. This keeps style resolution O(own classes).

### Porting aid: the CSS-subset compiler

`tools/csszig` reads a CSS subset and emits one Zig file:

- `tok`: every custom property as a typed theme token (color, length, easing, font stack,
  shadow, paint), its kind read from its value; `--d` is the density factor and `--i` the
  sibling index.
- `variants` and `compose(attrs)`: the root class's tokens are the base theme, each root
  attribute rule (`.app[data-theme='light']`) a `Theme.Overlay`; `compose` applies the ones
  that match in cascade order (fewer attributes first, then source order), then computes
  tokens defined from others (`max(var(--r-md), calc(var(--r-xl) - 9px))`).
- `cls`: one `Style` per class or compound of classes (`.btn.sm` is `btn_sm`), with `:hover`,
  `:focus-visible`, `:active` and `:disabled` folded in as variants and later rules
  overriding earlier ones field by field.
- `rooted`: a function per class for rules under the root's attributes
  (`.app[data-theme='light'] .rail`), `fn rail(a: Attrs) Style`, merging the rules that match
  in cascade order; the app calls it when the attributes change and passes the result as a
  class.
- `@media` width and height conditions on plain class rules become the class's `media`.
- `.x ::-webkit-scrollbar` and its `-thumb` and `-track` parts become class `x`'s inherited
  `scrollbar`: the gutter's width, the colors, the thumb's radius, and the inset its
  transparent border gives with `background-clip: padding-box`.
- A report of every rule or declaration it did not translate, with file and line: other
  descendant and sibling selectors, pseudo-elements, other pseudo-classes, other `@media`,
  `@keyframes` and `animation` (until M4), `url()` images other than SVG data URLs, `min()`
  and unsupported properties.

An SVG data URL is parsed at generation time by ZUI's own SVG parser, so the generated styles
hold a ready `zui.Svg` and nothing is parsed at runtime.

Values cover lengths with `calc()` of px, density, em, %, viewport units and tokens, colors
with `color-mix()` and `currentColor`, layered linear and radial gradients and SVG data URLs
with `background-size` and `background-position` per layer, shadows, transforms, transitions with
per-index delays, and the flex, grid and text properties. Rules it reports are rewritten by
hand during the port. `zig build check-css -Dcss=a.css,b.css` generates from those files and
compiles the result against ZUI; an example built with `addStyledExample` generates its
`styles` module from its own `css/` folder and installs the report beside it. On the six
sheets the shell uses it translates about 2,750 declarations and reports about 320 things,
mostly descendant selectors.

## 5. Layout

CSS semantics, Taffy's algorithms, in Zig:

- **Flexbox**: the full algorithm (wrap, grow/shrink/basis, min/max clamping, `align-*`,
  `justify-*`, gaps, `order`, auto margins).
- **Grid**: track lists of lengths, `fr`, `auto`, `min-content`, `max-content` and
  `minmax(a, b)` (`repeat(n, …)` is expanded where the style is written), implicit tracks from
  `grid-auto-rows/columns`, placement by line numbers (negative from the end) or sparse auto
  placement in row or column flow, with spans; track sizing per §11 (intrinsic sizes, spanning
  items, maximizing, `fr` expansion, stretching `auto` tracks), `justify/align-content`, and
  `justify/align-items/self`. That covers all of B2Course's grids. No named lines or areas,
  no `dense`, no subgrid.
- **Block flow** for rich text: paragraphs, lists, headings, code blocks, tables; inline
  formatting is done by the text system.
- **Absolute** positioning with insets relative to the containing block, and without insets
  at the static position (in a flex container, aligned as its only item would be); **overlay**
  layer for `position: fixed` and teleported content.
- **Baselines**: text reports its first baseline, containers take their first item's, and
  flex rows align `baseline` items by it.
- **Text measurement** callback with caching by (text id, style, available width).
- **Scroll containers** (`overflow` `auto`, `scroll` or `hidden`) report how far their content
  reaches, end padding included. A showing scrollbar's gutter counts as border: the frame
  keeps room for the bars that showed last frame and lays out again when the content now
  needs others, as Chromium does when a scrollbar appears.
- **Container queries**: an element may declare breakpoints on its own width; prepaint compares
  the new width with last frame's and re-renders the owning view if a breakpoint was crossed.

Every box is `box-sizing: border-box`, as B2Course sets it globally. Inline-level boxes in block
flow are laid out as blocks that shrink to fit until the text system's inline formatting takes
them. Within one layout pass each node caches the sizes it was asked for, keyed by (known
dimensions, containing block, available space), so measuring a flex item several times does
not re-measure its subtree. Caching across frames keyed by style hash comes with the element
tree; animated layout properties will invalidate just their subtree.

## 6. Scene and GPU renderer

### Primitives

| Primitive | Shader | Notes |
| --- | --- | --- |
| `Quad` | rounded-box SDF | per-corner radii, per-side border width and color, background paint (solid, linear, radial, repeating; up to 8 stops in a storage buffer) tiled by its layer's size and position, opacity, transform, clip |
| `Shadow` | analytic Gaussian of a rounded box (Evan Wallace's approach, as GPUI) | outer and inset; spread; several per element, drawn under or over the quad |
| `MonoSprite` | atlas sample × color | glyphs, icons (SVG path data with fills, strokes and cut-out parts, rasterized like `Path`), SVG images (a document's shapes, each run of one color as one mask, fitted to a box or tiled over an area) |
| `PolySprite` | atlas sample | images, color emoji, rasterized SVG |
| `Path` | mono sprite | vector fills (nonzero, even-odd) and strokes with caps, joins and dashes; flattened and stroked on the CPU, rasterized to an exact-area coverage mask and cached in the atlas by (path, style, transform, sixteenth-pixel offset) |
| `Backdrop` | separable Gaussian | copies the region behind the element (downsampled past σ = 8 device px), blurs it with mirrored edges as Chromium does, and draws it under the element as a rounded poly sprite |
| `Layer` | poly sprite | offscreen target composited into its parent: group opacity, transforms of complex subtrees, frozen leaving elements |

Every primitive carries a `transform` index (2×3 affine in a storage buffer) and a `clip`
index (rounded rectangle, intersected up the tree). General transforms on subtrees are
therefore free unless group opacity needs a layer.

### Batching and draw order

Primitives get a draw order as in GPUI: one more than the highest order of anything drawn
earlier that overlaps it, found through a uniform grid of screen bounds (`BoundsGrid`). A
primitive that overlaps nothing shares the lowest order, so whole panels of non-overlapping quads
batch into one draw. The scene is sorted by (layer, order, kind, atlas page) and each run is one
instanced draw; the layer index sits in the high bits of the order. Layers render innermost
first into their own targets, and the window's frame last. A typical B2Course screen should be 10–40 draws. Primitives outside their clip
are dropped before ordering.

Clips are rounded rectangles chained to their parent clip and evaluated per fragment, so nested
`overflow: hidden` stays exact under transforms. Each primitive carries a transform index
(2×3 affine) and a clip index into per-frame storage buffers.

### Matching Chromium's geometry

Two Chromium rules the element layer must reproduce, found by the course-card parity check:

- **Pixel snapping.** Chromium paints a box at its layout rectangle rounded to device pixels
  (each edge rounded), not at fractional positions. Untransformed boxes snap; transformed ones
  do not.
- **Background positioning.** A background image (gradient) is laid out in the padding box and
  repeats under the border, so a vertical sheen shows its far end on the top border and its
  start on the bottom border.

### Shaders

One HLSL source per pipeline under `shaders/`, compiled offline to SPIR-V (Vulkan), MSL
(Metal) and DXIL (D3D12) with `glslc`, `spirv-cross` and `dxc`. The compiled blobs are committed and embedded
with `@embedFile`, so building ZUI needs no shader compiler; `zig build shaders` regenerates
them and CI checks they are current.

### Color and antialiasing

Colors are blended in sRGB space with premultiplied alpha, like browsers, so translucent tokens
(`rgba(255,255,255,0.075)` lines) look the same. Gradient stops interpolate premultiplied, as
CSS specifies. Edges are antialiased analytically in the SDF over one device pixel; no MSAA.

### Theme reveal

`window.reveal(.{ .circle = .{ .center = click, .duration_ms = 500, .ease = … } }, commit)`
keeps the last presented frame as a texture (`Renderer.freezeFrame`), runs `commit` (the theme
change), and for the duration draws the frozen frame (`Scene.addFrozenFrame`) with the new frame
over it inside a circular clip. This is the View
Transitions effect at the cost of one extra full-screen texture sample per frame.

### Without a GPU

SDL_GPU uses Vulkan on Linux, D3D12 on Windows and Metal on macOS. Machines without a GPU driver
get Mesa's lavapipe (Linux) or WARP (Windows); ZUI detects a software adapter by its device name
(`Renderer.isSoftware`) and builds scenes with `reduced_effects`, which skips backdrop blur and
draws layers inline with their opacity folded into each primitive. A CPU scene renderer can be added behind the same scene
format if that is not enough.

## 7. Text

- **Fonts**: FreeType loads bundled fonts (B2Course ships Outfit, Inter, Space Grotesk,
  JetBrains Mono, IBM Plex Mono and Fira Code instead of loading Google Fonts), font files and
  faces of collections.
- **Fallback**: as Chromium on each system. Each family has a list like the rest of a CSS
  `font-family`: registered families and system families by name, where a named family must be
  installed and a generic (`sans-serif`, `system-ui`, `monospace`) takes the system's pick.
  Characters none of them has go to the system, asked for the first character of each run of
  missing ones, as text, as an emoji drawn as text (Emoji property, no emoji presentation), or
  as a color emoji. The font found stays while it has the characters that follow, fonts already
  found in the run are tried before asking again, as Blink's fallback iterator does, and
  combining marks and joiners stay with the character before. After the system come last-resort
  families: the bundled Noto Sans (Latin, Greek, Cyrillic) and Noto Sans Symbols 2, for systems
  without a lookup or without a font for a character. With `line-height: normal`, fallback
  fonts' metrics count toward the line box as in Blink. Each lookup is a backend under
  `text/backend`, opened or linked without SDK headers:
  - fontconfig (Linux), as `gfx::GetFallbackFontForChar`: the first font with the character in
    the list fontconfig sorts for the locale (`en-US`, or the emoji script for emoji, drawn as
    text or not), built once per locale. Generics take what fontconfig picks. Opened at run
    time, so optional.
  - CoreText (macOS), as `GetSubstituteFont`: the font CoreText's cascade list substitutes from
    Times, Chromium's start for fonts it draws without CoreText; an emoji drawn as text that lands
    on Apple Color Emoji goes to Apple Symbols, and color emoji to Apple Color Emoji. The face of
    the substitute's family nearest the weight is used when it has the character. Families match
    by the CSS weight search over OS/2 weights; generics are Helvetica, Times, Menlo and the
    system UI font. CoreText and CoreFoundation are opened at run time.
  - DirectWrite (Windows): Chromium's hardcoded choices first (emoji fonts, Segoe UI Symbol and
    math fonts by block, a list per script from ICU's Script property, per plane above the
    BMP, then fonts with wide coverage), then DirectWrite's system fallback (`MapCharacters`).
    Families take the face nearest the weight; generics are Arial, Times New Roman, Consolas and
    the system message font.

  Still to come: Blink's serif default for stacks without a generic family (B2Course's stacks
  all end in one). The macOS and Windows lookups compile and their system-independent parts are
  tested; they have not run on those systems yet.
- **Shaping**: HarfBuzz, per run of one font and script. Variable fonts get their `wght` axis
  set per weight.
- **Synthetic bold**: bold a face cannot reach is faked as Chromium 159 decides it. A registered
  family is faked from weight 600 when its face is lighter than 600 and has no `wght` axis
  reaching past 400; a system family named in a stack when the weight asked is more than 200
  above what it reaches; a per-character fallback font from 600 when it is lighter than
  fontconfig's bold (700). Chromium on Linux rasterizes through Fontations, which fakes bold by
  stroking the hinted outline and filling it: the outline grows on every side by half of a
  stroke that is a 24th of the size up to 9 px and a 32nd from 36 px. ZUI gets the same from
  FreeType's emboldening, recentred. Advances stay, and color glyphs are not emboldened.
- **Rich text**: a paragraph is a list of spans that inherit the paragraph's style where unset
  (font, size, line height, letter spacing, color). White space collapses across span
  boundaries, consecutive spans in the same font shape together so kerning survives a color
  change, and lines break across spans. Unitless line heights scale with each span's size, as
  in CSS.
- **Line breaking**: opportunities where Chromium finds them, greedy fill as browsers do, with
  trailing spaces hanging past the line end; ellipsis and line clamp at layout time. The rules
  of UAX #14 run over the full Line_Break table as ICU applies them for CSS
  `line-break: normal`, the default Chromium's ICU is patched to. Blink's own rules come first:
  never before a space and always after a run of them, a table for pairs of Latin-1 characters
  (ICU's verdicts with Blink's ASCII choices: breaks after `-` and `?` and before `(`, none
  around `/`), a hyphen before a digit, and U+2019 as an apostrophe. The table data comes from
  the system's ICU through `tools/unicode.zig`, and a test checks the rules against that ICU.
  Blink restarts ICU at each line start, so a line that begins with a hyphen and a letter
  keeps them together; ZUI finds opportunities once per paragraph and does not. Bidirectional
  text is out of scope for 0.4 (B2Course content is LTR).
- **Rasterization**: what Chromium on Linux does with fontconfig's `hintslight`, found by the
  text parity check. Advances stay unrounded at every scale, glyphs sit at quarter-pixel
  positions on a whole-pixel baseline, outlines get FreeType's light hinting (vertical only),
  and coverage goes through Skia's mask gamma (exponent 1.2, contrast 0.2), a table per text
  luminance level that thickens light text on dark and thins dark text on light. Glyphs are
  cached in the mono atlas by (font, glyph, size, subpixel offset, luminance level).
- **Color emoji**: emoji presentation sequences (emoji by default or with VS16, flags, keycaps,
  skin tones, tag and ZWJ sequences) go to the color emoji font before the text's own fonts:
  one set with `Fonts.setEmojiFamily`, else the system's for the emoji script. Bitmap strikes
  (CBDT, sbix) come from HarfBuzz as PNG, decoded by `core.png`; COLRv0 layers come from
  FreeType. They scale as Skia draws them, from the nearest mipmap level with bilinear
  filtering, advance by the strike's whole-pixel advance scaled, sit at quarter pixels like
  other glyphs, and go into the color atlas. COLRv1 paint graphs (linear, radial and sweep
  gradients in every extend mode, transforms, clips and blend modes) are painted by HarfBuzz's
  rasterizer, `hb-raster`, and sit on the whole pixel left of their quarter-pixel position, as
  Chromium draws them; glyphs of such a font without paint are drawn as text. Google's COLRv1
  test font is bundled for the tests and the text example. The emoji property tables are
  generated from the system's ICU by `tools/unicode.zig`.
- **Line layout cache**: layouts keyed by (spans, style, width, scale), kept while used in
  the last two frames. A static lesson re-renders without shaping anything.
- **Vertical metrics**: as Blink, ascent and descent are rounded to device pixels and half the
  leading, floored, goes above the text. A line box spans the paragraph's strut and every span
  on the line, aligned at the baseline, so a larger span grows only its own line.
- **Hit testing and selection**: index ↔ position on every laid-out line. `text.Selection`
  joins many paragraphs in document order (a whole lesson) into one selectable range: a press
  picks the nearest paragraph and caret, two clicks select a word and three a paragraph, and a
  drag extends by the same unit. The highlight follows Chromium: each line's part fills the
  line box, hanging spaces included, and a selected line break adds a space's width. It gives
  the selected text (paragraphs joined by newlines) for the clipboard and primary selection,
  and its bounding box (for "Ask about this"). M3's `SelectionArea` element wraps it.
- **Input**: `TextInput` and `TextArea` build on the same layout with a caret, selection,
  undo, clipboard, and IME composition through SDL3's text editing events and
  `SDL_SetTextInputArea`.

## 8. Animation

The animation system owns values in motion. Everything is driven by one clock per window
(the presentation time of the frame being built), so all animations in a frame agree.

- **Transitions** (CSS `transition`). When a resolved style property of a keyed element
  changes, and a transition covers that property, an `Animated` record keyed by
  (element global id, property) interpolates from the *current* value to the new one with the
  given duration, delay and easing. Retargeting mid-flight starts from the current value, as
  CSS does. Layout properties (width, insets, gaps, grid tracks) are allowed and mark the
  subtree for relayout while running.
- **Keyframes** (CSS `@keyframes`). Comptime tracks of style properties at offsets, with
  duration, delay, `per_index_delay` (stagger), iteration count (`infinite`), direction and fill
  mode. Attached to an element as `.animation = …`, started on mount.
- **Presence** (Vue `<Transition>`). A `presence` element diffs its keyed children against last
  frame. New children play their `enter` animation. Removed children are *not* rendered again:
  their last painted primitives are kept in a layer and replayed with the `leave` animation,
  then dropped. `mode = .out_in` delays enters until leaves finish (the breadcrumbs).
- **Springs** for gesture-driven motion (dragging a split, flinging a scroll), with velocity
  carried across retargets.
- **Easing** is CSS-exact (`src/easing.zig`).
- **Scheduling**. A running animation requests the next frame only if its element was visible
  last frame (intersects its clip and the window). An off-screen spinner costs nothing. Windows
  that are minimized or fully occluded stop all animation frames.
- **Reduced motion** sets a global time scale of 0: transitions and enter/leave jump to their
  end state; infinite animations stop.

## 9. Input, focus, actions

- **Pointer**: hitboxes from the previous frame, topmost first; `hover`/`active` states per
  element; pointer capture during drags; cursor shape from the hit element's style.
- **Scroll**: smooth wheel scrolling with per-device deltas, momentum on touchpads (from the
  platform's phases), scrollbars that appear per the theme, `scrollIntoView` with animation.
- **Focus**: focus handles, tab order, `focus_visible` set only after keyboard navigation.
- **Actions and keymaps** (GPUI): typed actions, bindings per key context (`Studio > Editor`),
  multi-stroke sequences with a pending state exposed to the app (B2Course's leader key and
  which-key HUD are built on this), capture and bubble phases.
- **Window chrome**: `.window_region = .drag` / `.minimize` / `.maximize` / `.close` on
  elements; ZUI passes these to SDL3's hit-test callback so the custom title bar drags and
  snaps natively, including Windows Aero snap and Wayland interactive move.

Built so far (`input`): painting records a hit entry per box in paint order, with its corner
radii, ancestors' clips and inverse transform, so the topmost box under a point is found as
Chromium finds it (rounded corners excluded, `pointer-events: none` skipped). `Input.handle`
takes platform events against the frame last painted:

- Hover is the hit box and its ancestors, and active is the hovered path at press time. Both
  reach the style pass by global id through `Input.states()`. `afterPaint` re-hit-tests a still
  pointer after the layout moves.
- Mouse handlers (`on_mouse_down`, `on_mouse_up`, `on_mouse_move`, `on_click`) bubble from the
  target until one calls `stop()`. A click goes to the innermost box that both the press and
  the release were in. Moves go to the pressed box while a button is held.
- A press focuses the nearest box with a `.focus` name, or blurs. Tab and Shift+Tab move in
  tree order and turn on `focus_visible`.
- Keys reach `on_key_down` along the focused path first. Then the keymap matches the pending
  sequence against bindings whose context (`"Studio > Editor"`) is on the focused path, and
  the deepest context wins. A sequence prefix waits up to `sequence_timeout_ms` (`tick`,
  `deadline`, `pendingKeys` for a hint). Actions are values of any type, and they bubble to
  the first element with an `ActionHandler` for that type.

- Scrolling: the wheel (120 px a notch, as Chromium on Linux and Windows; Shift turns it
  sideways) and keys left unhandled (arrows 40 px, Page Up/Down and Space seven eighths of
  the box, Home and End) go to the innermost container that can move that way, from the
  pointer for the wheel and from the focused box, or else the pointer, for keys. A press on a
  thumb drags it, and a press elsewhere on the track pages toward the pointer.
- Smooth scrolling, ported from Chromium's `ScrollOffsetAnimationCurve`: wheel, key and
  scrollbar scrolls ease (cubic-bezier 0.42, 0, 0.58, 1) toward a target that further deltas
  add to. A wheel scroll takes 200 ms for a notch, down to 100 ms from 480 px, and an arrow
  or track press is timed the same by its size (measured in Chromium), a track's page being
  seven eighths of the box floored to device pixels; a key or page key 150 ms. A new delta mid-scroll starts a curve whose first control point keeps the current
  speed, bounded by how long that speed takes to arrive. Thumb drags jump, and
  `Input.smooth_scroll = false` makes everything jump.

Scroll state lives in the frame per container, by global id, or in a `Scroll` the view owns
and passes as `.scroll = &self.list` to scroll from code. Placing the tree moves a
container's content by its offset, snapped to device pixels, so paint, hit testing and text
positions follow without transforms; fixed boxes inside take the offset back. Content is
clipped to the padding box beside the gutters, and the bars paint over it: the track, then
the thumb inset from its part and rounded, as `::-webkit-scrollbar` styles it. `scrollbar`
is an inherited style, so a rule on the app's root reaches every container.

Window regions: an element's `.window_region` is `drag`, `minimize`, `maximize` or `close`.
`app.run` with `.decorated = false` opens a window without the system's title bar and
answers SDL's hit test from the last painted frame: the edges resize the window (unless it
is maximized or fullscreen), and a point whose innermost region is `drag` moves it, so the
system does the move with its own snapping. Interactive boxes inside a drag region (with
click or mouse handlers, or a focus name) stay clickable. A click on a button region is
returned as `Effects.window` and done by the run loop, and `App.maximized` is a signal the
title bar reads to draw maximize or restore, and `App.size` one for views that change
with the window beyond what `@media` rules do (B2Course turns its rail into a drawer).

A `Scroll`'s `motion` is the curve under way. Layout moves the offset along it to the frame's
time (`Env.now_ms`, the latest time the window's events and ticks brought), and
`Frame.animating` keeps the window drawing until it ends; frames are paced by the
swapchain's vsync. A window the pointer enters reports where, so the box under a pointer
that has not moved yet takes key scrolls.

The viewport scrolls too, as Chromium scrolls a document. A root with an auto height grows
to its content (at least the window's height), and where it overflows the window along an
axis on which its `overflow` is `visible`, `Frame.viewport` scrolls it, with Chromium's
default Linux bars: 15 px, a 9 px round thumb between 18 px arrow buttons, the arrows'
triangles placed and stepped as `NativeThemeFluent` draws them in device pixels. The bars
lie over the window's edge and take no hits for the page. The wheel and keys fall back to
the viewport when no container under the pointer or focus can move, a press on its arrows
steps a line, and its thumb and track drag and page like any other.

A held arrow or track goes on as Chromium's compositor does it: after 250 ms the offset
glides (`Scroll.glide`) at its step 20 times a second (800 px/s for an arrow), toward the
end for an arrow and until the thumb's edge reaches the pointer for the track, pausing
while the pointer is off the pressed part. A pressed thumb or arrow paints in the bar's
pressed color (`#636363` for Chromium's, whose arrow also shrinks to 7 px); its bars have
no hover state, and B2Course's styled bars have neither.

Focus moved with Tab, or from code with `Input.focus`, is scrolled into view as Blink does
(`Frame.scrollIntoView` with `center_if_needed`): a box that shows stays, a partly hidden one
comes to the nearest edge, and a hidden one is centered, in each scroll container around it
from the innermost out, then the page. `scrollIntoView` takes `start`, `center`, `end` and
`nearest` too, and a smooth scroll kind.

Capture handlers (`on_key_down_capture`, `on_mouse_down_capture`) run from the root down to
the target before any bubbling handler, as `addEventListener(…, true)` does; stopping the
event there ends it, so neither the target, the keymap nor focus sees it.

Touchpad momentum needs scroll phases and the wheel's source, which SDL3 does not report on
any platform; it waits for a native platform backend.

## 10. Platform layer

```zig
pub const Platform = struct {
    ptr: *anyopaque,
    vtable: *const VTable, // windows, events, clipboard, cursor, IME rect, dialogs, open URL,
                           // display scale, theme (light/dark), app dirs, timers, wakeups
};
```

The first implementation is SDL3. It runs the event loop on the main thread and uses
`SDL_WaitEventTimeout` with a wake event from the executor, so the process sleeps when idle.
A native backend can replace SDL3 on one platform without touching anything above this
interface.

## 11. Threads and memory

- **Main thread**: platform events, update, render, layout, paint, GPU submission. A frame is
  a few milliseconds of single-threaded work; this keeps the core free of locks.
- **Background executor** (`std.Io`): I/O, backend calls, file parsing, glyph rasterization of
  large runs, SVG rasterization, Mermaid layout. Results come back as foreground tasks.
- **Memory**: two frame arenas (current, previous) swapped each frame; entities in slot maps;
  atlases and caches with explicit budgets and LRU eviction. No allocation in steady-state
  painting.

## 12. Accessibility

Elements carry `role`, `label`, `value`, `state` (B2Course already writes `aria-*` everywhere,
so the information exists). The accessibility tree is built from the element tree each frame
and diffed into AccessKit updates. Implementation follows 0.4; the API is there from the start
so components are written with it.

## 13. Testing and tooling

- **Headless platform**: a test `Platform` and an offscreen render target; tests drive
  synthetic events and advance a fake clock.
- **Snapshot tests**: render a view at a fixed size, scale and theme to PNG and compare.
- **Parity harness** (B2Course side): the same screen rendered by the 0.3.x web build in a
  headless browser and by the native app, with the same fonts, size and data, compared per
  region. Thresholds are per screen; the report shows overlays. This is how "1:1" is checked.
- **Inspector** (F12, `app.Inspector`): outlines the box under the pointer in devtools' margin,
  border, padding and content colors and lists its classes (csszig names each class's style),
  box, display, spacing, font and backgrounds, with the last frame's views, layout, paint and
  render times, primitives, draw calls and layouts. It lays out its own tree after the app's.
  Porting a screen is mostly done in this inspector next to the browser's devtools.
- **Profiling**: Tracy zones around every phase (`zig build -Dtracy=true` builds the Tracy
  0.15 client in; the `trace` feature compiles to nothing otherwise): draw, views, layout,
  paint and render, with a frame mark per frame.
