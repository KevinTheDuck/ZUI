# ZUI

A GPU-accelerated, declarative UI library for Zig.

ZUI follows GPUI's model (state in entities, a fresh element tree each frame, a batched GPU
scene of SDF primitives) with Vue's ergonomics (reactive signals that track their readers,
styles with transitions, enter/leave animations) on top of SDL3, for Linux (Wayland and X11),
Windows and macOS.

ZUI is a general-purpose library, meant to build any desktop app, with a feature set on par with
GPUI and other modern UI libraries. Its first user is
[B2Course](https://github.com/KevinTheDuck/B2Course), whose 0.4 release moves from a Tauri
webview to a fully native app. Rendering that app with 1:1 visual parity against Chromium is
ZUI's first test, not its scope: every feature is built complete, including the parts B2Course
does not use.

> **Status: M3 done; M4 next.** The documents below are the plan. The renderer draws
> rounded, bordered, gradient-filled quads, outer and inset shadows, atlas sprites, vector paths,
> layers with group opacity and backdrop blur, clipped and transformed, through SDL_GPU, with a
> reduced-effects mode on software GPUs. Text is shaped with HarfBuzz, rasterized with FreeType
> as Chromium does, with system font fallback and color emoji, wrapped, clamped and cached, in one style or as
> rich text spans, and selectable across paragraphs with copy. Elements are styled, laid out (flexbox, grid,
> block) and painted from CSS-like styles. `examples/card` (built from elements),
> `examples/effects` and `examples/text` match Chromium screenshots (`examples/parity.sh`). CSS-exact easing, color
> parsing and `color-mix` are in place.

## Goals

- Look exactly like a carefully styled web app: rounded borders, layered shadows, gradients,
  blur, real typography with bundled fonts.
- Motion as cheap as it is on the GPU: transitions on any property, including layout ones,
  keyframes, enter/leave, a circular theme reveal, all at display refresh rate.
- Zero CPU when idle; frames only when something changed.
- Easy to write: views are Zig structs with a `render` function, state is signals, styles are
  data, and a changed style value animates by itself if the style says so.
- One codebase, three desktop platforms, cross-compiled from Linux.

## Non-goals

- A browser engine. No HTML, no runtime CSS selectors, no JavaScript.
- Mobile and web targets (for now).
- Native look-and-feel widgets. ZUI draws its own.

## Documents

| Document | Contents |
| --- | --- |
| [docs/requirements.md](docs/requirements.md) | What B2Course's UI uses, feature by feature, and what ZUI must provide |
| [docs/research.md](docs/research.md) | Why the webview is slow, what GPUI does, the Zig ecosystem, and the decisions taken |
| [docs/architecture.md](docs/architecture.md) | The frame pipeline, reactivity, styles, layout, renderer, text, animation, input, platform |
| [docs/api.md](docs/api.md) | What application code looks like, by porting real B2Course components |
| [docs/roadmap.md](docs/roadmap.md) | Milestones M0–M7 with exit checks, and risks |

## Building

Requires [Zig 0.17.1](https://ziglang.org/download/).

```bash
zig build test
```

## Layout

Feature-first: each folder in `src/` is one feature and one Zig module, with its allowed
imports declared in `build.zig`, so an undeclared import does not compile.
