# Theming

## Light and dark

Apps follow the system's light or dark setting by default, or the [color scheme of the page](browser.html#appearance) in a web browser. Call `cx.setScheme` with `.light`, `.dark` or `.system` to change it. In `render`, `cx.app.appearance(cx)` returns the current appearance.

[Theme colors](styles.html#colors) adapt to the appearance automatically.

## Custom themes

A `kit.Look` contains the styles of all components. `kit.Look.make` creates one from a palette at compile time:

```example
snippets.zig look
```

`kit.usePair` installs a light and a dark look. `kit.use` installs one look for both. The theme colors, the window background and charts use the palette of the installed look.

Each part of each component is a `zui.Style` field of the look and can be changed individually:

```example
snippets.zig square
```

See [Look](kit-look.html) for all fields.

## Custom colors

To define additional named colors, declare an enum and two themes with their values in light and in dark mode, and install both with `app.setThemes`:

```example
snippets.zig tokens
```

The palette of a look can use them too, for example `.accent = .tok(.from(Paint.ink))`.

## Corners and spacing

The corners and the spacing of components can change while the app runs, for example from its settings:

```example
snippets.zig sizes
```

- The `.radius` of a palette can be a length token. The popups and dialogs of the look stay a few pixels rounder than its controls.
- `.density` scales the padding, gaps and heights of components, and the lengths of an app's own styles that are written as `.d(8)` instead of `.px(8)`. Text, icons and borders keep their size.

`app.setTheme` takes the same theme again after its values have changed.

## Individual components

`.class` and `.style` override the look for a single component.

## Reduced motion

`app.setReducedMotion(true)` makes transitions and animations complete immediately. In web browsers, the reduced-motion setting of the system applies unless the app calls this function. On the desktop, it is not applied automatically.
