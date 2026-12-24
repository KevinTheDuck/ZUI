# How it works

## Views, elements, frames

An app is a tree of **views**: structs you own the state of. When a view's state changes, ZUI calls its `render`, which returns a tree of **elements**. Elements are cheap descriptions, made anew each time, so there is no widget to keep in step with your data.

ZUI compares nothing you have to think about. It matches elements to the last tree's by their place, or by `.key`, and carries over what belongs to them: focus, scroll positions, running transitions.

A frame then goes through these steps:

1. Render the views that changed, and only those.
2. Lay the tree out: flexbox, grid and block, as CSS defines them.
3. Paint it to a list of quads, shadows, glyphs and paths.
4. Draw that list on the GPU in a few batches.

When nothing changes, no frame is made. A window at rest uses no CPU.

## The three contexts

| Context | Where you get it | What it is for |
| --- | --- | --- |
| `*zui.RenderCx` | `render` | Building elements, reading signals, binding handlers, mounting views |
| `*zui.EventCx` | Handlers | Changing state, focus, windows, the clipboard |
| `*zui.App` | `main`, `deinit` | Setup, and what the whole app shares |

`render` only reads. Change state in handlers.

## Memory

- **Elements** live in an arena that belongs to the view, and are freed after the next render. Never keep an `*zui.Element`.
- **Strings and `.style` values** given to elements are copied, so you can build them on the stack.
- **Classes** (`.class = &.{&row}`) are kept by pointer: make them `const`s of a file or a struct. In debug builds, one on `render`'s stack panics with a message that says so.
- **What a view owns**, it frees in `deinit(self, app)`.
- **Handler arguments** are copied. The pointer a handler is bound to must be the view, or something in it.

## Threads

Views, handlers and everything on `App` belong to the main thread. Work that would hold it up runs in a [job](jobs.html), which hands its result back to the view on the main thread.

## The parts

| Module | What it has |
| --- | --- |
| `zui.ui` | Elements: boxes, text, inputs, images, canvases |
| `zui.kit` | Components, from buttons to tables and docks |
| `zui.charts` | Line, area, bar and pie charts |
| `zui.app.Headless` | Driving an app in tests |
| `zui.markdown`, `zui.syntax` | The parsers behind `kit.markdown` and `kit.codeBlock` |
