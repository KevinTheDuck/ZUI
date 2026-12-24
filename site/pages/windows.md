# Windows, menus and the tray

## Windows

`app.run` opens the first window. Handlers open more:

```example
windows.zig window
```

Every window has a view of its own. Windows of one app share its signals and globals.

`cx` also has `setFullScreen`, `toggleMaximize`, `resizeWindow`, `moveWindow`, `setAlwaysOnTop`, `raiseWindow` and `closeWindow`. Wayland does not let apps place their windows or keep them on top, so those two do nothing there.

[`RunOptions`](api-app.html#RunOptions) lists what a window can open with: its smallest size, icon, state, and a name to remember its size and place by.

## The tray and notifications

```example
windows.zig main
```

Items send [actions](events.html#actions-and-keys), which the views handle. So does a click on a notification:

```example
windows.zig tray
```

## Menus

`app.setMenus` sets the app's menus. macOS shows them in its menu bar. Elsewhere, `kit.menuBar(cx, .{})` shows them in the window. [Events and actions](events.html#actions-and-keys) has an example.

## Files

```example
snippets.zig files
```

`.kind = .folder` chooses a folder and `.save` a place to save. `cx.openUrl` opens a link in the browser.

## A title bar of your own

Open the window with `.decorated = false`, and mark which boxes move and control it:

```example
snippets.zig title-bar
```

## One copy at a time

`zui.OnlyInstance.claim` lets one copy of the app run. A later one hands its arguments to the first and ends. See the [reference](api-system.html#OnlyInstance).
