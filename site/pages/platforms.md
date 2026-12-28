# Platforms

> [!WARNING]
> macOS support is experimental and at an early stage. Expect bugs and missing features, and do not rely on it in production.

The table lists the system interfaces ZUI uses on each desktop platform. Apps also run in [web browsers](browser.html), which is experimental.

| | Linux | Windows | macOS (experimental) |
| --- | --- | --- | --- |
| Windowing | Wayland, X11 | Win32 | Cocoa |
| Graphics | Vulkan | Direct3D 12 | Metal |
| Font discovery | fontconfig | DirectWrite | Core Text |

## Feature support

| Feature | Linux | Windows | macOS |
| --- | --- | --- | --- |
| Receiving files and text from other apps | Yes | Yes | Yes |
| Dragging files and text to other apps | Yes | Yes | No |
| Screen readers | Yes | Yes | No |
| Positioning windows, always on top | X11 only | Yes | Yes |
| System menu bar | No, use `kit.menuBar` | No, use `kit.menuBar` | Yes |

## Graphics

A driver for Vulkan, Direct3D 12 or Metal is required. Software renderers are supported. They use reduced versions of expensive effects such as blur. `RunOptions.gpu` selects the GPU on systems with more than one.

When the GPU is lost, for example during a driver update, the app restarts it and redraws its windows. `App.run` returns an error if no GPU is available after 10 seconds.

## Cross-compiling

Windows apps can be built on Linux:

```sh
zig build -Dtarget=x86_64-windows
```

macOS apps must be built on macOS, because the Apple SDK is required.

## Distribution

An app is a single executable. SDL, FreeType and HarfBuzz are linked statically. On Linux, the executable depends only on the C library and loads the display, graphics and font libraries at run time.

```sh
zig build -Doptimize=ReleaseSmall
```

Set `.id` in `App.create` to a reverse domain name such as `com.example.notes`. The system uses it to group the windows of the app, and ZUI stores remembered window positions under it.

[THIRD_PARTY.md](https://github.com/KevinTheDuck/ZUI/blob/main/THIRD_PARTY.md) lists the licenses that apply to distributed apps.
