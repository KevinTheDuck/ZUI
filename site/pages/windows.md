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

`cx.app.dataDir(gpa)` returns the folder for the app's own files. See [Files and settings](files.html) for how to store settings in it.

## Custom title bars

Open the window with `.decorated = false`, then display `kit.titleBar` at the top of its view:

```example
title_bar.zig bar
```

```picture
title_bar A window whose title bar has a sidebar button, a title, a Share button and the window buttons
```

The title bar moves the window and ends with buttons to minimize, maximize and close it. Buttons, fields and other controls in it work as elsewhere. The edges of the window resize it.

To design the bar yourself, use `kit.windowButtons` on its own, or set `.window_region` on elements: `.drag` for the area that moves the window, and `.minimize`, `.maximize` and `.close` for buttons.

## Single instance

`zui.OnlyInstance.claim` restricts the app to one running instance. Later instances pass their arguments to the first one and exit. See [OnlyInstance](api-system.html#OnlyInstance).
