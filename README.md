<p align="center">
  <img src="brand/banner.jpg" alt="ZUI" width="100%">
</p>

# ZUI

[![CI](https://github.com/KevinTheDuck/ZUI/actions/workflows/ci.yml/badge.svg)](https://github.com/KevinTheDuck/ZUI/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-4f7fe0)](LICENSE)
[![Zig 0.17.1](https://img.shields.io/badge/zig-0.17.1-e0a34f)](https://ziglang.org/download/)
[![Documentation](https://img.shields.io/badge/docs-online-4f7fe0)](https://kevintheduck.github.io/ZUI/)

ZUI is a GPU-accelerated, declarative UI library for Zig. It builds desktop apps for Linux, Windows and macOS from one codebase, without a web view.

You write views as plain structs with a `render` function, and style them with the properties of CSS. ZUI lays them out, draws them, and draws them again when their state changes.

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

## Status

ZUI is pre-1.0, and minor versions may break its API. The [changelog](CHANGELOG.md) says what to change. It needs Zig 0.17.1.

It is developed and used on Linux. Windows and macOS pass the same test suite on every change, but have had little use on real machines yet. Screen readers work on Linux only so far. [Platforms](https://kevintheduck.github.io/ZUI/platforms.html) has the details.

## Getting started

```sh
zig fetch --save git+https://github.com/KevinTheDuck/ZUI
```

Then in `build.zig`:

```zig
const zui = b.dependency("zui", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("zui", zui.module("zui"));
```

[Getting started](https://kevintheduck.github.io/ZUI/getting-started.html) goes from an empty folder to a tested app. On Linux, install [the headers SDL needs](https://kevintheduck.github.io/ZUI/platforms.html#building-on-linux) first.

## Features

- **Reactive views.** Signals know which views read them, and only those render again. Nothing is drawn while nothing changes.
- **CSS's layout and styles.** Flexbox, grid, sticky positioning, gradients, shadows, blur and states, as typed Zig values.
- **Motion in the style.** Transitions on any property, layout included, keyframes, and elements that animate in and out.
- **Components.** More than forty, from buttons to virtual tables, trees and docks, each usable from the keyboard.
- **Text.** HarfBuzz shaping, system fallback fonts, color emoji, right-to-left scripts, IME, selection across elements, and an editor for large files.
- **Drawing.** Canvases, charts, SVG, images, pixels and shaders. ZUI draws [its own banner](brand/banner.zig).
- **Desktop integration.** Several windows, native menus, tray icons, notifications, file dialogs, and drag and drop.
- **Testing.** Drive a whole app in a unit test, by the roles and names of its controls.

## Documentation

- [Guide](https://kevintheduck.github.io/ZUI/getting-started.html)
- [Components](https://kevintheduck.github.io/ZUI/components.html)
- [API reference](https://kevintheduck.github.io/ZUI/api-ui.html)

The examples in the documentation are in [`site/examples`](site/examples), and run from this repository:

```sh
zig build run-example-tasks
zig build run-example-styles
zig build run-example-drawing
```

## Contributing

Issues and pull requests are welcome. Before you send one:

```sh
zig fmt --check src tools site build.zig
zig build test
```

`zig build site` makes the documentation in `zig-out/site`, and fails on a broken link or an example that does not compile.

## Acknowledgments

ZUI's design owes much to [GPUI](https://github.com/zed-industries/zed), Vue and CSS. It is built on [SDL](https://libsdl.org), [FreeType](https://freetype.org) and [HarfBuzz](https://harfbuzz.github.io). [THIRD_PARTY.md](THIRD_PARTY.md) lists everything an app contains.

## License

[MIT](LICENSE)
