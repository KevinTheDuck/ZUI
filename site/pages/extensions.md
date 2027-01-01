# Extensions

Extensions add components to ZUI, such as candlestick charts. Each extension is a Zig package.

## Available extensions

| Extension | Provides |
| --- | --- |
| [Candles](https://github.com/KevinTheDuck/zui-candles) | Interactive candlestick charts with zones, levels, lines and points |

```picture
candles A candlestick chart with an average, a zone, a target, a stop and a point
```

## Add an extension

Add the package to a project:

```sh
zig fetch --save git+https://github.com/KevinTheDuck/zui-candles#v0.1.0
```

Add the extension in `build.zig`, after the import of ZUI:

```zig
const zui = b.dependency("zui", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("zui", zui.module("zui"));
@import("zui").addExtensions(exe.root_module, &.{"candles"});
```

Import it in the app:

```zig
const candles = @import("candles");
```

`addExtensions` accepts any number of names. Extensions use the same ZUI module, target and optimization mode as the app.

### Versions

`build.zig.zon` stores the version of each extension. To update an extension, run `zig fetch --save` with the new version. To remove it, delete its entry in `build.zig.zon` and its name in `build.zig`.

The readme of an extension lists the versions of ZUI it supports.

### Local copies

To use a local copy of an extension, replace its `.url` and `.hash` in `build.zig.zon` with a path:

```zig
.zui_candles = .{ .path = "../zui-candles" },
```

## Write an extension

`zig build extension` creates a project for an extension. Run it in the ZUI repository with a name, a folder and a GitHub account:

```sh
zig build extension -- maps ../zui-maps your-github-name
```

The project contains a component, an example, tests, a readme, a changelog, a license and a GitHub Actions workflow:

```sh
cd ../zui-maps
zig build run
zig build test
```

A component is a function that takes a `*zui.RenderCx` and returns an element:

```example
extension/src/root.zig
```

`build.zig` declares the module, the example and the tests:

```example
extension/build.zig
```

### Names

| Item | Name |
| --- | --- |
| Module, as in `@import("maps")` | `maps` |
| Package, in `build.zig.zon` | `zui_maps` |
| Repository | `zui-maps` |

`addExtensions` requires these names for the module and the package.

### Guidelines

- Take colors from tokens or from `kit.look(cx)`, so that the extension follows the theme of the app in light and dark mode.
- Draw with a [canvas](drawing.html), which works on every platform.
- Mount a [child view](views.html#child-views) for state that changes often, such as the position of the pointer. Only that view renders when it changes.
- Accept `.key`, `.class` and `.style`, and describe the content in `.a11y`. See [Accessibility](accessibility.html).
- Test with [`Headless`](testing.html), which needs no window or GPU.

### Publish

Push the project to a Git repository and create a tag for each version, such as `v0.1.0`.
