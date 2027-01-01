# Template for ZUI

[![CI](https://github.com/OWNER/zui-template/actions/workflows/ci.yml/badge.svg)](https://github.com/OWNER/zui-template/actions/workflows/ci.yml)
[![License: MIT](https://img.shields.io/badge/license-MIT-4f7fe0)](LICENSE)
[![Zig 0.17.1](https://img.shields.io/badge/zig-0.17.1-e0a34f)](https://ziglang.org/download/)

What Template is, in a sentence. It is an extension for [ZUI](https://github.com/KevinTheDuck/ZUI), a UI library for Zig.

```zig
template.view(cx, .{ .text = "Hello" })
```

## Features

- **First.** What it does.

## Installation

Add Template to a project that uses ZUI:

```sh
zig fetch --save git+https://github.com/OWNER/zui-template
```

Add the module in `build.zig`, after the import of ZUI:

```zig
@import("zui").addExtensions(app, &.{"template"});
```

`app` is the module that imports `zui`. Template requires ZUI 0.0.0 or later.

## Example

```sh
zig build run
```

## Contributing

Issues and pull requests are welcome. Run the formatter and the tests before opening a pull request:

```sh
zig fmt --check src example build.zig
zig build test
```

## License

Template is licensed under the [MIT License](LICENSE).
