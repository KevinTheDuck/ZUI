# Distribution

An app is a single executable. SDL, FreeType and HarfBuzz are linked statically. On Linux, the executable depends only on the C library and loads the display, graphics and font libraries at run time.

```sh
zig build -Doptimize=ReleaseSmall
```

`ReleaseSmall` creates the smallest executable, `ReleaseFast` the fastest, and `ReleaseSafe` keeps the checks for memory and integer errors.

Set `.id` in `App.create` to a reverse domain name such as `com.example.notes`. The system uses it to group the windows of the app, and ZUI stores window positions and [settings](files.html) under it.

## Linux

To be compatible with older distributions, set the version of the C library:

```sh
zig build -Doptimize=ReleaseSmall -Dtarget=x86_64-linux-gnu.2.31
```

Desktops read the name and the icon of an app from a desktop file. Name it after the `.id`, so that the windows of the app are assigned to it, and install it in `/usr/share/applications` or `~/.local/share/applications`:

```ini
[Desktop Entry]
Type=Application
Name=Notes
Exec=notes
Icon=com.example.notes
Categories=Utility;
```

## Windows

Windows opens a console for the executable unless it is built for the graphical subsystem. Set it in `build.zig`, along with a resource file for the icon:

```zig
if (target.result.os.tag == .windows) {
    exe.subsystem = .windows;
    exe.root_module.addWin32ResourceFile(.{ .file = b.path("app.rc") });
}
```

The file `app.rc` contains one line:

```c
1 ICON "app.ico"
```

Windows apps can be built on Linux with `-Dtarget=x86_64-windows`.

## macOS

> [!WARNING]
> macOS support is experimental.

macOS apps must be built on macOS, because the Apple SDK is required. An app is a folder with the following structure:

```
Notes.app/Contents/Info.plist
Notes.app/Contents/MacOS/notes
Notes.app/Contents/Resources/notes.icns
```

`Info.plist` requires at least these keys:

```xml
<?xml version="1.0" encoding="UTF-8"?>
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>notes</string>
  <key>CFBundleIdentifier</key><string>com.example.notes</string>
  <key>CFBundleName</key><string>Notes</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleIconFile</key><string>notes</string>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
```

Apps downloaded from the internet must be signed and notarized by Apple to open without a warning.

## Web browsers

See [Web browsers](browser.html#build).

## Licenses

[THIRD_PARTY.md](https://github.com/KevinTheDuck/ZUI/blob/main/THIRD_PARTY.md) lists the licenses that apply to distributed apps.
