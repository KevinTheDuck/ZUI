# Files and settings

## Settings

`app.dataDir` returns the folder for the app's own files. The app needs an `.id`, a reverse domain name that does not change between versions:

```example
saved.zig main
```

| System | Folder |
| --- | --- |
| Linux | `~/.local/share/com.example.reader/` |
| Windows | `%APPDATA%\com.example.reader\` |
| macOS | `~/Library/Application Support/com.example.reader/` |
| Web browsers | Kept in the storage of the browser |

This example stores a struct as JSON. Fields that are missing from the file get their default values, and unknown fields are ignored. This allows different versions of the app to read the same file:

```example
saved.zig file
```

The view loads the settings when it is mounted and saves them when a control changes:

```example
saved.zig view
```

```live
saved A slider for the text size, a checkbox to wrap lines, and a line of text
```

To share settings between views, store them in [global state](views.html#global-state).

The size and position of a window are saved by setting `.remember`. See [Windows](windows.html#windows).

## Opening and saving

File dialogs are described in [Windows, menus and the tray](windows.html#file-dialogs). Read and write large files in a [job](jobs.html), so that the interface continues to respond.

Files can also be [dropped on the window](drag-and-drop.html).
