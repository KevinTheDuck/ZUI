# Styles and layout

`zui.Style` is a struct whose fields correspond to CSS properties. Property names use underscores and keywords are enum literals.

Lengths are written as `.px(8)`, `.pct(50)`, `.em(1.2)` or `.rem(1)`. The options of elements and components use the same type, such as the `.row_height` of a list, the `.width` of a table column, the `.gap` of an overlay and the size of an icon. Integers of up to 24 bits, such as `u16`, can be passed without a cast. `cx.pixels(.rem(2))` returns a length in pixels.

Drawing, events, and the sizes and positions of windows use numbers in logical pixels.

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

```live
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

- Grid tracks sized by the content of items with percentage padding
- Boxes whose width depends on their height through several nested containers
- Inline blocks with negative margins
- `.direction = .rtl` applies to text but does not mirror box layout

## States

Each of these fields holds the properties to apply in that state:

| Field | Applies when |
| --- | --- |
| `hover` | The pointer is over the box. Fingers on a touch screen do not hover |
| `active` | The box is pressed. A tap shows it briefly |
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
