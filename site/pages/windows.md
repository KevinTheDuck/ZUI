# Windows, menus and the tray

## Windows

`app.run` opens the first window. Event handlers can open more:

```example
windows.zig window
```

Each window has its own root view. All windows of an app share its signals and globals.

`cx` provides `setFullScreen`, `toggleMaximize`, `resizeWindow`, `moveWindow`, `setAlwaysOnTop`, `raiseWindow` and `closeWindow`. `moveWindow` and `setAlwaysOnTop` have no effect on Wayland.

[`RunOptions`](api-app.html#RunOptions) configures the initial size, position, state, icon and size limits of a window. Set `.remember` to restore its size and position on the next launch.

## Tray and notifications

```example
windows.zig main
```

Tray items and notification clicks dispatch [actions](events.html#actions-and-keys):

```example
windows.zig tray
```

## Menus

`app.setMenus` sets the app's menus. On macOS they appear in the system menu bar. On Linux and Windows, `kit.menuBar(cx, .{})` displays them in the window. See [Events and actions](events.html#actions-and-keys) for an example.

## File dialogs

```example
snippets.zig files
```

Set `.kind` to `.folder` to select a folder or `.save` to select a save location. `cx.openUrl` opens a URL in the default browser.

## App data

`cx.app.dataDir(gpa)` returns the folder for the app's own files, such as settings. It requires `.id` in `App.create`.

## Custom title bars

Open the window with `.decorated = false` and assign window regions to elements:

```example
snippets.zig title-bar
```

## Single instance

`zui.OnlyInstance.claim` restricts the app to one running instance. Later instances pass their arguments to the first one and exit. See [OnlyInstance](api-system.html#OnlyInstance).
