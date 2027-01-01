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

## Individual components

`.class` and `.style` override the look for a single component.

## Reduced motion

`app.setReducedMotion(true)` makes transitions and animations complete immediately. In web browsers, the reduced-motion setting of the system applies unless the app calls this function. On the desktop, it is not applied automatically.
