# Styles and layout

`zui.Style` is a struct whose fields correspond to CSS properties. Property names use underscores, keywords are enum literals, and lengths are written as `.px(8)`, `.pct(50)` or `.em(1.2)`.

Integers of up to 24 bits, such as `u16`, can be passed as lengths without a cast.

A few names are shorter than in CSS:

| CSS | `zui.Style` |
| --- | --- |
| `border-radius` | `radius` |
| `box-shadow` | `shadow` |
| `z-index` | `z` |
| `font-family` | `font` |
| `backdrop-filter: blur()` | `backdrop_blur` |
| `top`, `right`, `bottom`, `left` | `inset` |

```example
styles.zig classes
```

```picture
styles Three cards with gradients, the middle one chosen
```

## Applying styles

Elements accept styles in two options:

- `.class` takes a list of pointers to constant styles. Later classes override earlier ones.
- `.style` takes a style value and overrides all classes. Use it for values computed in `render`.

`ui.classes` selects classes by condition:

```example
styles.zig use
```

## Layout

`ui.row` and `ui.col` create flex containers. `ui.spacer(cx)` fills the remaining space. Set `.display` to `.flex`, `.grid` or `.block` to choose a layout mode for any box. All boxes use `box-sizing: border-box`.

Layout follows the CSS specifications for flexbox, grid, block layout, margin collapsing, positioning (including `sticky`), `aspect_ratio`, `z` and overflow.

### Differences from CSS

The following cases do not match browser layout:

- A grid with an aspect-ratio item, inside a flex container with a definite height
- `wrap_reverse` columns whose children have an aspect ratio or percentage padding
- Inline blocks with negative margins
- `.direction = .rtl` applies to text but does not mirror box layout

## States

Each of these fields holds the properties to apply in that state:

| Field | Applies when |
| --- | --- |
| `hover`, `active` | The pointer is over the box, or pressed on it |
| `focus_visible`, `focus_within` | The box, or an element inside it, has focus |
| `selected`, `disabled` | The element has the option set |
| `group_hover` | The nearest ancestor with `.group = true` is hovered |
| `drag_over`, `can_drop`, `dragging` | During [drag and drop](drag-and-drop.html) |

## Colors

Theme colors have a light and a dark value and can be used by name:

`.background` `.text` `.muted` `.surface` `.border` `.accent` `.on_accent` `.danger` `.success` `.warning`

Other colors are written as `.hex("#4f7fe0")` or by CSS name, such as `.white`. `.linear` and `.radial` create gradients. See [Theming](theming.html) to change the theme colors.

## Responsive layout

`.media` applies properties based on the window size, like `@media` in CSS. The `on_resize` event reports changes to the size of an element.

## Converting CSS

`zig build csszig` in the ZUI repository builds a tool that converts CSS classes to Zig styles and reports unsupported properties.

## Reference

See [Style](api-style.html) for all properties and [Style values](api-values.html) for their types.
