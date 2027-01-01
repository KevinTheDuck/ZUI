# Extensions

An extension is a package with components for a special purpose, such as a map or a candlestick chart. An app adds the ones it needs. The others are not downloaded and cost nothing.

## Available extensions

| Extension | Provides |
| --- | --- |
| [Candles](https://github.com/KevinTheDuck/zui-candles) | A candlestick chart that can be moved and zoomed, with zones, levels, lines and points |

```picture
candles A candlestick chart with an average, a zone, a target, a stop and a point
```

To have an extension listed here, open a pull request that adds it to the table.

## Add an extension

Fetch the package, as with ZUI itself:

```sh
zig fetch --save git+https://github.com/KevinTheDuck/zui-candles#v0.1.0
```

In `build.zig`, name the extension after the import of ZUI:

```zig
const zui = b.dependency("zui", .{ .target = target, .optimize = optimize });
exe.root_module.addImport("zui", zui.module("zui"));
@import("zui").addExtensions(exe.root_module, &.{"candles"});
```

Then import it where it is used:

```zig
const candles = @import("candles");
```

`addExtensions` accepts any number of names. The extension `candles` is the module of that name in the package `zui_candles`. It is built for the same target as the app and uses the ZUI of the app, so elements, styles and handlers pass between them.

### Versions

`build.zig.zon` stores the exact version and a hash of its content, so every build uses the same code. To update an extension, run `zig fetch` again with another version. To remove it, delete its entry in `build.zig.zon` and its name in `build.zig`.

An extension states in its readme which versions of ZUI it supports. The app decides which ZUI is used. An extension that does not fit it usually fails to compile.

### Local copies

To change an extension while working on an app, replace its `.url` and `.hash` in `build.zig.zon` with the path of a local copy:

```zig
.zui_candles = .{ .path = "../zui-candles" },
```

## Write an extension

In a copy of the ZUI repository, this starts an extension called `maps` in a new folder:

```sh
zig build extension -- maps ../zui-maps your-github-name
```

The folder is a complete project with a component, an example, tests, a readme, a changelog, a license and a workflow for GitHub Actions:

```sh
cd ../zui-maps
zig build run
zig build test
```

The component is a function that takes a `*zui.RenderCx` and returns an element, like the [components](components.html) of `kit`. In the extension this starts from, it is called `template`:

```example
extension/src/root.zig
```

Its `build.zig` declares the module. ZUI is a lazy dependency for the example and the tests, which apps do not download:

```example
extension/build.zig
```

### Names

| What | Name |
| --- | --- |
| Module, as in `@import("maps")` | `maps` |
| Package, in `build.zig.zon` | `zui_maps` |
| Repository | `zui-maps` |

`addExtensions` relies on the names of the module and the package.

### Guidelines

- Take colors from tokens or from `kit.look(cx)`, so that the extension follows the theme of the app in light and dark mode.
- Draw with a [canvas](drawing.html), which works on every platform.
- Mount a [child view](views.html#child-views) for state that changes often, such as the position of the pointer. Only that view renders when it changes.
- Accept `.key`, `.class` and `.style`, and describe the content in `.a11y`. See [Accessibility](accessibility.html).
- Test with [`Headless`](testing.html), which needs no window or GPU.

### Publish

Push the folder to a repository of that name and add a tag for each version, such as `v0.1.0`. Apps add it with `zig fetch --save`.
