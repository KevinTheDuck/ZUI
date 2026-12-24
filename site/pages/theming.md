# Theming

## Light and dark

An app follows the system's light or dark setting, and changes with it. To let the user choose, call `cx.setScheme(.light)`, `.dark` or `.system` from a handler. In `render`, `cx.app.appearance(cx)` says which one shows.

Styles that use the [look's colors](styles.html#colors) need nothing more.

## Your own look

A `kit.Look` is the style of every component. `kit.Look.make` builds one from a palette when your app compiles:

```example
snippets.zig look
```

`kit.usePair` installs a light and a dark one, and `kit.use` one for both. The named colors in your styles, the window's background and the charts follow it.

To change more than the palette, take a look and set its fields. Every part of every component is a `zui.Style` in it:

```example
snippets.zig square
```

[Look](kit-look.html) lists them all.

## One component

For a single place, give a component a `.class` or a `.style`. They apply after the look's.

## Reduced motion

`app.setReducedMotion(true)` makes transitions and animations finish at once. ZUI does not read the system's setting for it yet, so offer the choice in your app's settings.
