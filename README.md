<p align="center">
  <img src="brand/banner.jpg" alt="ZUI" width="100%">
</p>

# ZUI

[![CI](https://github.com/KevinTheDuck/ZUI/actions/workflows/ci.yml/badge.svg)](https://github.com/KevinTheDuck/ZUI/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-4f7fe0)](LICENSE)
[![Zig 0.17.1](https://img.shields.io/badge/zig-0.17.1-e0a34f)](https://ziglang.org/download/)
[![Documentation](https://img.shields.io/badge/docs-online-4f7fe0)](https://kevintheduck.github.io/ZUI/)

ZUI is a GPU-accelerated, declarative UI library for building desktop apps in Zig. It runs natively on Linux and Windows, with experimental support for macOS and web browsers.

Views are structs with a `render` function that returns a tree of elements. Elements are styled with typed equivalents of CSS properties, and views render again when their state changes.

```zig
const std = @import("std");
const zui = @import("zui");
const ui = zui.ui;
const kit = zui.kit;

const Counter = struct {
    count: zui.Signal(u32) = .init(0),

    pub fn render(self: *Counter, cx: *zui.RenderCx) *zui.Element {
        return ui.col(cx, .{ .style = .{ .padding = .px(24), .gap = .px(16) } }).children(.{
            ui.fmt(cx, "Clicked {d} times", .{self.count.get(cx)}),
            kit.button(cx, .{ .text = "Click me", .on_click = .on0(cx, self, click) }),
        });
    }

    fn click(self: *Counter, cx: *zui.EventCx) void {
        self.count.set(cx, self.count.peek() + 1);
    }
};

pub fn main(init: std.process.Init) !void {
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.run(try app.view(Counter, .{}), .{ .title = "Counter", .size = .{ 480, 320 } });
}
```

## Features

- **Reactive views.** Signals track the views that read them and render only those views when a value changes. An idle window uses no CPU.
- **CSS layout and styling.** Flexbox, grid, sticky positioning, gradients, shadows, blur and state variants, checked at compile time.
- **Animation.** Transitions on any property, including layout, keyframes, springs, and enter and exit animations.
- **Components.** More than forty accessible components with light and dark themes, including virtualized lists, tables and trees, docks and a command palette.
- **Text.** HarfBuzz shaping, system font fallback, color emoji, bidirectional text, IME input, selection across elements and a text area for large files.
- **Graphics.** Canvases, charts, images, SVG, pixel buffers and custom shaders.
- **Desktop integration.** Multiple windows, native menus, tray icons, notifications, file dialogs, and drag and drop.
- **Testing.** Headless tests that locate controls by accessible role and name.

## Requirements

- [Zig 0.17.1](https://ziglang.org/download/)
- Linux with Vulkan, Windows with Direct3D 12, or macOS with Metal (experimental)
- For web browsers (experimental): WebGPU or WebGL 2

> [!WARNING]
> macOS support is experimental and at an early stage. Expect bugs and missing features, and do not rely on it in production.

See [Platforms](https://kevintheduck.github.io/ZUI/platforms.html) for the features supported on each platform.

## Installation

Add ZUI to a project:

```sh
zig fetch --save git+https://github.com/KevinTheDuck/ZUI#v0.2.1
```

Import the module in `build.zig`:

```zig
const zui = b.dependency("zui", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("zui", zui.module("zui"));
```

ZUI is pre-1.0. Minor versions can include breaking changes, which are listed in the [changelog](CHANGELOG.md).

## Extensions

Extensions are packages with components for a special purpose. An app adds the ones it needs:

| Extension | Provides |
| --- | --- |
| [Candles](https://github.com/KevinTheDuck/zui-candles) | A candlestick chart that can be moved and zoomed, with zones, levels, lines and points |

See [Extensions](https://kevintheduck.github.io/ZUI/extensions.html) to add one or to write your own.

## Documentation

- [Getting started](https://kevintheduck.github.io/ZUI/getting-started.html)
- [Tutorial](https://kevintheduck.github.io/ZUI/first-app.html)
- [Components](https://kevintheduck.github.io/ZUI/components.html), each with a running example
- [Extensions](https://kevintheduck.github.io/ZUI/extensions.html)
- [Distribution](https://kevintheduck.github.io/ZUI/distribution.html)
- [Web browsers](https://kevintheduck.github.io/ZUI/browser.html)
- [API reference](https://kevintheduck.github.io/ZUI/api-ui.html)

## Examples

The examples in the [documentation](https://kevintheduck.github.io/ZUI/) run in the browser. Their source is in [`site/examples`](site/examples), and they also run as desktop apps:

```sh
zig build run-example-tasks
zig build run-example-layout
zig build run-example-plots
zig build run-example-components -- button
```

## Contributing

Issues and pull requests are welcome. Run the formatter and the tests before opening a pull request:

```sh
zig fmt --check src tools site build.zig
zig build test
```

`zig build test-desktop` tests ZUI in a real window with system input. It requires Node.js and, on Linux, `sway`, `wtype` and `grim`.

`zig build site` generates the documentation in `zig-out/site`.

## Acknowledgments

ZUI is built on [SDL](https://libsdl.org), [FreeType](https://freetype.org) and [HarfBuzz](https://harfbuzz.github.io). Its design is influenced by [GPUI](https://github.com/zed-industries/zed) and [Vue](https://vuejs.org). See [THIRD_PARTY.md](THIRD_PARTY.md) for the licenses of all dependencies.

## License

ZUI is licensed under the [MIT License](LICENSE).
