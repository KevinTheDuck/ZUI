# Web browsers

> [!WARNING]
> Browser support is experimental. It requires the `main` branch of ZUI, and its interfaces can change.

An app runs in a web page as WebAssembly. It draws in a `canvas` with WebGPU, or with WebGL 2 in browsers without it, from the same source as on the desktop. The examples in this documentation run this way.

## Build

Call `installPage` in `build.zig` when the target is WebAssembly:

```zig
if (target.result.cpu.arch.isWasm()) {
    @import("zui").installPage(b, zui, exe, .{});
} else b.installArtifact(exe);
```

```sh
zig build -Dtarget=wasm32-wasi -Doptimize=ReleaseSmall
```

This creates the folder `zig-out/web`, which any web server can host:

| File | Contents |
| --- | --- |
| `index.html` | A page that starts the app and reports failures. Set `.page` to use your own. |
| `zui.js` | The script that connects the app to the page |
| `app.wasm` | The app |

A small app is about 1 MB when the server compresses it. No special headers are required.

## Use your own page

`start` runs an app in a canvas. A page can run several apps, each in its own canvas.

```html
<canvas></canvas>
<script type="module">
  import { start } from "./zui.js";
  const app = await start("app.wasm", { canvas: document.querySelector("canvas") });
</script>
```

| Option | Description |
| --- | --- |
| `canvas` | The canvas to draw in. If CSS does not set its size, it gets the size of the window. |
| `files` | Files to download before the app starts: `{ "fonts/arabic.ttf": "/fonts/arabic.ttf" }`. The app opens them by the first name. |
| `args` | The command-line arguments of the app |
| `progress` | A function called with the number of bytes downloaded and the total, or 0 if the total is unknown |
| `scale` | Device pixels per CSS pixel. Default: the scale of the display. |
| `graphics` | `"webgpu"` or `"webgl"` to use only that one. Default: WebGPU if the browser has it on a GPU, otherwise WebGL 2. |

`start` returns an object with two members. `close()` closes the window of the app. `ended` is a promise that resolves when the app ends.

If the app cannot start, `start` throws a `Failed` error. If it stops later, `ended` rejects with one. Its `reason` is one of:

- `"browser"`: the browser supports neither WebGPU nor WebGL 2, or cannot run the file.
- `"download"`: a file could not be downloaded.
- `"app"`: the app failed.

A content security policy must allow `script-src 'wasm-unsafe-eval'`, which WebAssembly requires.

### Appearance

An app is light or dark according to the `color-scheme` property of its canvas. If the property is not set or allows both, the app follows the system. When a page changes its theme with an attribute, class or style of `<html>` or `<body>`, its apps change with it:

```css
:root[data-theme="dark"] { color-scheme: dark; }
```

`cx.setScheme` in the app takes precedence.

### Focus and scrolling

- A canvas with the `autofocus` attribute receives keyboard input when the app starts.
- The mouse wheel scrolls the page when nothing under the pointer in the app can scroll.
- On touch screens, the app receives all gestures on its canvas. To let vertical swipes scroll the page, set `touch-action: pan-y` on the canvas. Swipes that the app uses, for example in a list or on a slider, still reach it.

Apps do not draw while their canvas is out of view.

## Differences from the desktop

| Feature | In a browser |
| --- | --- |
| Windows | One: the canvas. `cx.openWindow` opens windows inside it, which can be moved, resized, maximized and closed. They have no minimize button. Menus and popups stay inside the canvas. |
| Tray icon, notifications, system menu bar | No |
| Jobs | Run on the main thread, one after a frame. A long job blocks the page, so divide it into short ones. |
| Opening files | The browser reads the selected files into memory. Folders cannot be selected. |
| Saving files | A saved file is downloaded. |
| `App.dataDir` | Kept in the storage of the browser, about 5 MB |
| Clipboard | Text only. Reading it outside a paste can ask the user for permission. |
| Dragging files and text to other apps | No |
| App shaders | `wgsl` code for WebGPU and `glsl` code for WebGL 2. An app with only one of them needs the matching `graphics` option. |
| `RunOptions.gpu` | Used with WebGL 2 only |
| Fonts | The browser draws characters that the fonts of the app do not have. Name fonts of your own in `files`. |
| Screen readers | Yes |

## Supported browsers

| Browser | Support |
| --- | --- |
| Chrome, Edge and other browsers based on Chromium | Supported |
| Firefox | Supported |
| Safari on macOS and iOS | Supported |
| Browsers on Android | Not officially supported |
