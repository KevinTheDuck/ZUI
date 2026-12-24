# Platforms

| | Windowing | GPU | Fonts |
| --- | --- | --- | --- |
| Linux | Wayland and X11 | Vulkan | fontconfig |
| Windows | Win32 | Direct3D 12 | DirectWrite |
| macOS | Cocoa | Metal | Core Text |

## State of each

- **Linux** is where ZUI is developed and used.
- **Windows and macOS** build and pass the test suite on every change, but have had little use on real machines yet. Expect rough edges, and please [report them](https://github.com/KevinTheDuck/ZUI/issues).

What is missing: files dragged out to other apps work on Linux only, and [screen readers](accessibility.html#screen-readers) are not connected on any system.

## Building on Linux

SDL is built from source and needs these headers. On Debian and Ubuntu:

```sh
sudo apt install libx11-dev libxext-dev libxrandr-dev libxcursor-dev libxfixes-dev \
    libxi-dev libxss-dev libxtst-dev libxkbcommon-dev libwayland-dev wayland-protocols \
    libdbus-1-dev libudev-dev libgl-dev libvulkan-dev
```

They are needed only to build. The app loads what it finds on the user's machine when it starts.

## Building for another system

Zig builds for Windows from Linux:

```sh
zig build -Dtarget=x86_64-windows
```

Building for macOS needs a Mac, for Apple's SDK.

## Shipping

An app is one file: SDL, FreeType and HarfBuzz are linked in. The counter from [Getting started](getting-started.html) is 8 MB on Linux with `-Doptimize=ReleaseSmall`, and links only to the C library.

Give `App.create` an `.id` such as `com.example.notes`. The system groups the app's windows by it, and ZUI keeps remembered window sizes under it.

## Graphics

A GPU driver for Vulkan, Direct3D 12 or Metal is required. Software drivers work, and ZUI turns costly effects such as blur down on them. On a laptop with two GPUs, `RunOptions.gpu` chooses which one draws.
