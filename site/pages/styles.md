# Styles and layout

`zui.Style` has the properties of CSS as Zig fields. If you know CSS, you know most of it: names use underscores, lengths are `.px(8)`, `.pct(50)`, `.em(1.2)`, and keywords are enum literals.

```example
styles.zig classes
```

```picture
styles Three cards with gradients, the middle one chosen
```

## Classes and inline styles

`.class` takes pointers to constant styles, applied in order. `.style` takes a value, applied last. `ui.classes` picks classes by condition:

```example
styles.zig use
```

Use `.style` for what is computed in `render`, and classes for the rest.

## Layout

`ui.row` and `ui.col` are flex containers, and `ui.spacer(cx)` takes the room left over. Set `.display` to `.grid`, `.block` or `.flex` for the others. Boxes measure to their border (`box-sizing: border-box`).

ZUI follows the CSS specifications for flexbox, grid, block layout, margins, `position` (with `sticky`), `aspect_ratio`, `z` and overflow. The layout engine is compared with a browser's on random trees as part of its development. The known differences are:

- A grid with an aspect-ratio item inside a flex container of a set height
- `wrap_reverse` columns with aspect-ratio children or percentage padding
- Inline blocks with negative margins
- Boxes are not mirrored by `.direction = .rtl`; text is

## States

`hover`, `active`, `focus_visible`, `focus_within`, `selected` and `disabled` each hold the properties that change in that state. `group_hover` applies while the nearest box marked `.group = true` is hovered. `drag_over`, `can_drop` and `dragging` serve [drag and drop](drag-and-drop.html).

## Colors

Name a color of the look and it is right in light and in dark:

`.background` `.text` `.muted` `.surface` `.border` `.accent` `.on_accent` `.danger` `.success` `.warning`

Give one of your own with `.hex("#4f7fe0")`, or by a CSS name such as `.white`. `.linear` and `.radial` make gradients.

## Fitting the window

`.media` applies properties by the window's size, as `@media` does. For a box's own size, `on_resize` tells a handler whenever it changes.

## From CSS

If you already have a stylesheet, `zig build csszig` in ZUI builds a compiler that turns CSS classes into Zig styles, and reports what it could not map.

Every property is in the reference: [Style](api-style.html) and [Style values](api-values.html).
