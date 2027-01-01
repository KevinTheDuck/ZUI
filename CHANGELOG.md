# Changelog

ZUI follows [Semantic Versioning](https://semver.org). Before 1.0, minor versions can include breaking changes.

## Unreleased

### Fixed

- A view whose `render` returns only another view is displayed inside other views, and not just as the root of a window

## 0.2.2 - 2027-01-01

### Added

- The `.density` of a theme scales the padding, gaps and heights of components, and can change while the app runs
- `kit.Look.Palette.light` and `.dark`: the palettes of the default looks, to change some values of
- `.padding = .d(8)`: the same scaled length on all sides
- Extensions: packages that add components to ZUI. `addExtensions` adds them to an app in its `build.zig`
- `zig build extension` creates a project for an extension

### Fixed

- `cx.pixels` renders the view again when a length depends on the theme, so that the rows of a list or table follow it
- Windows: a window with the system's title bar can be moved and resized with the mouse, and its buttons work
- Windows and macOS: a window is drawn while the user resizes or moves it, instead of only once the mouse button is released

## 0.2.1 - 2027-01-01

### Added

- The `.description` of a `kit.Option`: a second line in a radio group and in the list of a select or combo box
- `kit.popover`: a button that opens a panel with any content beside it
- The `.end` of a `kit.button`: an element after its text, such as a count
- `cx.holdPointer`: hides the pointer and keeps it in place while a button is held, so that dragging continues past the edges of the screen
- `MouseEvent.delta`: the distance since the previous move
- `MouseEvent.keepFocus`: a press that leaves the focus where it was, for toolbars in apps with single-key shortcuts
- `App.setThemes`: an app's own tokens can have different values in light and in dark mode
- The `sdl3` module, for code that draws on a `.gpu` surface without importing all of ZUI

### Fixed

- `.on_mouse_up` runs on the element that was pressed wherever the button is released, as `.on_mouse_move` does, so that a drag that ends over another element is not left open
- `Headless.savePicture`: `.gpu` surfaces are drawn in every picture, not only in the first
- A menu is as tall as the window has room for, instead of at most 360 pixels, and keeps its separators when it scrolls
- Escape closes an open menu, popover or dialog before it runs an action of the content behind it that is bound to Escape

## 0.2.0 - 2026-12-29

### Breaking changes

- All lengths are `zui.Len`, written as `.px(4)` or `.rem(1)`. This changes border and outline widths, shadows, `.backdrop_blur`, scrollbars, media conditions, the `.gap` and `.margin` of overlays, the size of `ui.icon`, the padding of a span's `.box`, gutters, and the sizes in the options of `kit.list`, `kit.table`, `kit.tree`, `kit.splitPane`, `kit.dock` and `kit.spinner`, and the `.radius` of a `kit.Look.Palette`
- The `.max` of `kit.splitPane` is optional instead of infinite
- `ui.textf` is removed. Pass `ui.fmt` to `ui.text`, or as a child: `.child(ui.fmt(cx, "{d} items", .{n}))`
- `kit.select` displays its `.label` above the control, like the other fields. It also has `.description`, `.error_text`, `.check`, `.form` and `.row`, which replace a `kit.formField` around it. Without a label, the accessible name is the `.placeholder`
- Names in the API no longer need Zig's `@"…"` quotes. `.@"align"` is `.alignment`, `.@"error"` of a field is `.error_text`, `.kind = .@"error"` of a toast or banner is `.danger`, and the role `.@"switch"` is `.toggle_switch`
- `Style.weight` and `Span.weight` are `font_weight`, as in CSS
- `kit.Selection.only`, `add` and `toggle` and `kit.Tree.setOpen` take the `App` instead of an allocator, like the other state of components
- Setting a signal in `render` is a compile error

### Added

- `cx.pixels` returns a length in logical pixels and renders the view again when it changes
- Experimental: apps run in web browsers with WebGPU, or WebGL 2 where it is not available. `installPage` in `build.zig` creates the page
- `Shader.wgsl`: the code of an app's own shader for WebGPU
- `kit.titleBar` and `kit.windowButtons`: the title bar of a window opened with `.decorated = false`
- Diagonal resize cursors, `.nwse_resize` and `.nesw_resize`
- `App.dataDir`: the folder for the app's own files
- `.keyboard` on inputs and `kit.textField`: the on-screen keyboard to show
- `cx.refocus`: gives focus back to a field without bringing up the on-screen keyboard

### Changed

- The functions of `TextField` take a context or the `App`, like the other state of components: `self.name.set(cx, "")` and `self.name.deinit(app)`. An allocator is accepted as before
- Clicking the label of `kit.formField` focuses the control
- `.on(cx, self, handler, .{})` works in event handlers, as for the "Undo" of a toast
- Controls for an optional enum offer "None" before its fields. A control without options for any other type panics instead of showing none
- Clearer compile errors for handlers that do not fit their event and for children of the wrong type
- Rendering skips what opaque boxes hide and the empty middle of borders and shadows
- Blurred shadows are more exact and take less GPU time
- Text, layout and lists take less CPU time. A key typed in a text of several megabytes takes half as long
- A view that renders again lays out only what changed. A form of 360 controls takes less than a third of the time
- Frames that take longer to draw start earlier, so that they miss fewer refreshes
- A frame that would look the same as the one before is not given to the GPU
- On Vulkan, a frame that changes a small part of the window draws only that part
- On Vulkan, a window reserves about a third of the GPU memory it did

### Fixed

- macOS: a window goes back from full screen to the size and place it had. One the app had resized went back to its earlier size
- On touch screens, what is tapped shows its `.active` style briefly. Short taps did not show it
- Menu items, list rows, tabs and segments of the component kit react to fingers, with an `.active` style
- Grid columns are sized again once rows are, for items as wide as their height makes them, such as by `.aspect_ratio`
- Columns that wrap: boxes were narrower, taller or in more columns than in browsers in some cases, such as with negative margins or a `.max_height`
- A `.flex_basis` that is a percentage of an unknown height ignored `.aspect_ratio`, and percentages inside such an item were of its own `.height`
- Boxes between a top and a bottom inset: `.aspect_ratio` with a width limit, and the width of columns that wrap
- Windows and boxes that scroll reach what spills from the boxes in them, as in CSS. Content longer than a page with `.height = .pct(100)` was cut off
- Margins past the bottom of a box with a `.max_height` its content does not fit in were kept
- A dock keeps the `.height` it is given inside a scrolling column, where it took none
- The text and arrow of a select line up with those of the other fields
- Right-to-left text without a strong direction of its own ignored `.direction`
- At fractional display scales, content ended a pixel short of the border around it: border widths are now whole device pixels in layout as well
- At fractional display scales, edges halfway between two pixels could round apart
- A click was lost when the press itself moved the button away, such as Save below a field that shows an error as it is left
- Text fields showed their caret in windows that are not in front
- The cursor could flicker as a window came back into sight
- The buttons of `kit.numberField` did nothing when a screen reader clicked them
- Screen readers were told only the bounds of the text of a field, not of the field
- In `ReleaseSmall` and `ReleaseFast`, boxes nested over a hundred deep could overflow the stack
- `kit.spinner` turned around the wrong point when a column stretched it
- The calendar of `kit.dateField` was cut off where the window has no room for it below the field
- The icon and text of toasts and banners were not level with their buttons
- `zui.Derived` could not be used by apps, because the type its function takes was not public. It is `zui.Graph`
- `kit.dateField`, `kit.timeField` and `kit.numberField` kept the old format when `app.locale` changed
- On X11, a very short click, as a touchpad can make, counted twice with window managers that raise windows by clicks

## 0.1.3 - 2026-12-25

### Added

- Windows: `.drag_out` drags files and text to other apps

### Fixed

- Windows: apps crashed when the GPU was lost
- Windows: notifications showed a generic icon instead of the app's icon
- Windows: text fields did not show the text being composed with an IME
- Windows and Wayland: the first click in a window that was not in front was ignored

## 0.1.2 - 2026-12-25

### Added

- Screen reader support on Windows through UI Automation
- `value_text` on `.a11y`, `kit.slider` and `kit.progress`: the value as screen readers say it
- `.columns` on `.a11y` for tables whose cells have no row elements
- Screen readers move through tables by row and column on Linux
- `restarts` on `Gpu`, which changes when the GPU was lost and its objects must be created again

### Fixed

- Apps closed when the GPU was lost, such as during a driver update. They now restart it and continue
- Screen readers read tables in `kit.markdown` as a list of cells
- Results of `cx.chooseFiles` and `cx.spawn` were dropped when called from an `App.after` callback
- Windows: file dialogs opened the parent of the `default` folder
- Windows: `cx.clipboardText` returned lines ending in CRLF
- Windows: windows kept their size in pixels when the display scale changed, and displayed less content

## 0.1.1 - 2026-12-25

### Fixed

- Windows: opening a tray icon crashed the app
- Windows: `OnlyInstance` did not pass arguments to the first instance or bring it to the front in apps built with `-Dtarget`

## 0.1.0 - 2026-12-25

Requires Zig 0.17.1.

### Added

- Views, elements and signals
- CSS flexbox, grid and block layout
- Styles with state variants, media queries, transitions, keyframes, and enter and exit animations
- GPU rendering with Vulkan, Direct3D 12 and Metal
- Text rendering with system font fallback, color emoji, bidirectional text and selection
- Inputs and text areas with IME support
- `zui.kit`: more than forty components with light and dark themes
- `zui.charts`: line, area, bar and pie charts
- Canvases, images, SVG, pixel buffers and shaders
- Drag and drop, touch and touchpad gestures
- Multiple windows, menus, tray icons, notifications and file dialogs
- Background jobs with progress and cancellation
- Screen reader support on Linux through AT-SPI
- `zui.app.Headless` for testing without a window
