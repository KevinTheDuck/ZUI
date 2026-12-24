# Getting started

ZUI is a library for building desktop apps in Zig. You describe the interface as a tree of elements made from your state. ZUI lays it out, draws it on the GPU, and draws it again when that state changes.

This page takes you from an empty folder to a window with a tested button.

## Requirements

- [Zig 0.17.1](https://ziglang.org/download/). ZUI follows Zig's releases, and other versions will not build it.
- On Linux, the headers SDL is built with. [Platforms](platforms.html#building-on-linux) has the packages to install. Windows needs nothing more, and macOS needs Xcode's command line tools.

## Create a project

```sh
mkdir counter && cd counter
zig init
zig fetch --save git+https://github.com/KevinTheDuck/ZUI#v0.1.0
```

`zig fetch` adds ZUI to `build.zig.zon`, pinned by its hash. Replace `build.zig` with:

```example
app/build.zig
```

## Write the app

Replace `src/main.zig` with these three parts. First, the imports and a view:

```zig
const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;
```

```example
app/src/main.zig view
```

A view is a struct with a `render` function. `count` is a signal: reading it with `get(cx)` in `render` subscribes the view, and setting it renders the view again.

Then `main`, which makes the app and opens a window on the view:

```example
app/src/main.zig main
```

And a test, which clicks the button without opening a window:

```example
app/src/main.zig test
```

## Run it

```sh
zig build run
zig build test
```

The first build compiles SDL, FreeType and HarfBuzz from source and takes a minute or two. Later builds compile only your app.

```picture
counter A window that says "Clicked 0 times" above a button
```

## Where to go next

- [Your first app](first-app.html) builds a task list: text input, lists, styles and animation.
- [How it works](how-it-works.html) explains views, rendering and memory.
- [Components](components.html) shows what `zui.kit` gives you.
