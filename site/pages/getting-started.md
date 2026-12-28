# Getting started

ZUI is a GPU-accelerated, declarative UI library for building desktop apps in Zig. This guide creates a counter app and a test for it.

## Requirements

- [Zig 0.17.1](https://ziglang.org/download/). Other versions are not supported.
- A GPU driver for Vulkan (Linux), Direct3D 12 (Windows) or Metal (macOS, experimental).
- On Linux, fontconfig, which desktop distributions include.
- On macOS, the Xcode command line tools.

SDL, FreeType and HarfBuzz are built from source by the Zig build system. No development packages are required.

> [!WARNING]
> macOS support is experimental and at an early stage. Expect bugs and missing features, and do not rely on it in production.

## Create a project

```sh
mkdir counter && cd counter
zig init
zig fetch --save git+https://github.com/KevinTheDuck/ZUI#v0.1.3
```

`zig fetch` adds ZUI to the dependencies in `build.zig.zon`. Replace the contents of `build.zig` with:

```example
app/build.zig
```

## Write the app

Replace the contents of `src/main.zig` with the code in this section, starting with the imports:

```zig
const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;
```

Define a view. A view is a struct with a `render` function that returns a tree of elements:

```example
app/src/main.zig view
```

`count` is a [signal](views.html#signals). Reading it with `get(cx)` inside `render` subscribes the view, and changing it with `set` causes the view to render again.

Create the app in `main` and run it with the view as the content of its first window:

```example
app/src/main.zig main
```

Add a test that clicks the button. `Headless` runs the app without opening a window:

```example
app/src/main.zig test
```

## Build and run

```sh
zig build run
zig build test
```

The first build compiles the C dependencies and takes a minute or two. Subsequent builds compile only the app.

Select **Run** to use the app in this page:

```live
counter A window that says "Clicked 0 times" above a button
```

## Next steps

- [Tutorial](first-app.html): build a task list with text input, styles and animation.
- [Core concepts](how-it-works.html): views, elements, contexts and memory.
- [Components](components.html): the controls in `zui.kit`.
- [Web browsers](browser.html): run the app in a page.
