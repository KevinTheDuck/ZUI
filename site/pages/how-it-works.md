# Core concepts

## Views and elements

An app is a tree of **views**. A view is a struct that owns state and implements `render`, which returns a tree of **elements**.

Elements are lightweight descriptions of the interface. They are allocated for one render and rebuilt on the next. ZUI matches each element to its predecessor by position, or by `.key` if one is set, and preserves its focus, scroll position and running transitions.

## Rendering

A view renders again when a signal it read changes, or when `cx.notify()` is called. Each frame has four stages:

1. **Render** the views that changed. Other views reuse their previous tree.
2. **Layout** with the CSS flexbox, grid and block algorithms. Subtrees that did not change keep their layout.
3. **Paint** into a list of quads, shadows, glyphs and paths.
4. **Draw** the list on the GPU in batches.

Frames are produced only when something changes, and presented only when they look different. With Vulkan, a frame that changes a small part of the window draws only that part. An idle window uses no CPU.

## Contexts

| Context | Available in | Used for |
| --- | --- | --- |
| `*zui.RenderCx` | `render` | Building elements, reading signals, binding handlers, mounting views |
| `*zui.EventCx` | Event handlers, `mounted` | Changing state, focus, windows, the clipboard |
| `*zui.App` | `main`, `deinit` | Configuration and resources shared by the whole app |

`render` must not change state. Change state in event handlers.

## Memory

- **Elements** are allocated in an arena owned by the view and freed after its next render. Do not store an `*zui.Element`.
- **Strings and `.style` values** passed to elements are copied.
- **Classes** (`.class = &.{&row}`) are stored by pointer and must outlive the frame. Declare them as container-level constants. Debug builds panic if a class points into the stack of `render`.
- **Handler arguments** are copied. The pointer a handler is bound to must be the view or a field of the view.
- **View resources** are released by the view in `deinit(self, app)`.

## Threads

Views, event handlers and `App` must be used from the main thread. Use a [job](jobs.html) to run work on another thread and receive the result on the main thread.

## Modules

| Module | Contents |
| --- | --- |
| `zui.ui` | Elements: containers, text, inputs, images, canvases |
| `zui.kit` | Components |
| `zui.charts` | Line, area, bar and pie charts |
| `zui.app.Headless` | Test driver |
| `zui.markdown`, `zui.syntax` | The parsers used by `kit.markdown` and `kit.codeBlock` |
