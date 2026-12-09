# weft

A GPU-accelerated, declarative UI library for Zig.

weft follows GPUI's model (state in entities, a fresh element tree each frame, a batched GPU
scene of SDF primitives) with Vue's ergonomics (reactive signals that track their readers,
styles with transitions, enter/leave animations) on top of SDL3, for Linux (Wayland and X11),
Windows and macOS.

Its first user is [B2Course](https://github.com/KevinTheDuck/B2Course), whose 0.4 release moves
from a Tauri webview to a fully native app. weft's scope is what that app needs to render with
1:1 visual parity and smoother motion than the web version; it is a general library, not a
B2Course component.

> **Status: design.** The documents below are the plan. The code is a build skeleton with the
> first dependency-free pieces (CSS-exact easing, CSS color parsing and `color-mix`).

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
- Native look-and-feel widgets. weft draws its own.

## Documents

| Document | Contents |
| --- | --- |
| [docs/requirements.md](docs/requirements.md) | What B2Course's UI uses, feature by feature, and what weft must provide |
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

| Path | Contents |
| --- | --- |
| `src/root.zig` | Module root and the planned module map |
| `src/easing.zig` | CSS timing functions (cubic-bezier solved as WebKit does, steps, springs) |
| `src/color.zig` | Color parsing (hex, `rgb()`, `rgba()`) and `color-mix(in srgb, …)` |
| `docs/` | Design documents |
