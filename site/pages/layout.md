# Layout

Elements are arranged with the layout modes of CSS: flexbox, grid, block and absolute positioning.

```live
layout A header with a button above a sidebar and a grid of cards
```

## Rows and columns

`ui.row` and `ui.col` create flex containers. `.gap` sets the space between children, `.align_items` aligns them across the direction, and `ui.spacer(cx)` fills the remaining space:

```example
layout.zig render
```

`.flex_grow` gives an element a share of the remaining space, and `.flex_shrink = 0` keeps its size when space is short. A child that scrolls needs `.min_height = .zero` or `.min_width = .zero`, because by default flex items are not made smaller than their content.

```example
layout.zig page
```

Set `.flex_wrap = .wrap` to continue on a new line when the children do not fit.

## Grid

Set `.display = .grid` and list the columns in `.grid_template_columns`:

```example
layout.zig grid
```

| Track | Size |
| --- | --- |
| `.px(200)` | A fixed size |
| `.fraction(1)` | A share of the remaining space, like `1fr` |
| `.auto` | The size of the content |
| `.{ .fit_content = .px(200) }` | The size of the content, up to a limit |
| `.{ .minmax = .{ .min = .{ .len = .px(100) }, .max = .{ .fr = 1 } } }` | Between two sizes |

`.grid_column` and `.grid_row` place an item on specific lines, or make it span several tracks.

## Positioning

- `.position = .relative` offsets an element by `.inset` and makes it the reference for elements inside it.
- `.position = .absolute` places an element at the edges of the nearest positioned ancestor, outside the flow.
- `.position = .sticky` keeps an element in view while its container scrolls.
- `.z` sets the order in which overlapping elements are drawn.

Menus, dialogs and tooltips do not need any of these. They are displayed above the rest of the window. To display your own element this way, see [Custom popups](components.html#custom-popups).

## Responsive layout

`.media` applies a style depending on the size of the window, like `@media` in CSS. In the example above, the sidebar moves above the cards and the grid has one column when the window is at most 480 pixels wide.

To choose different elements instead of different styles, read `cx.windowSize()` in `render`. The `on_resize` event reports changes to the size of an element.

## Scrolling

`kit.scrollView` displays content that is larger than its box. For more than a few dozen rows, use [`kit.list`](lists.html), which creates only the visible ones.

## Differences from CSS

Layout follows the CSS specifications for flexbox, grid, block layout, margin collapsing, positioning, `aspect_ratio`, `z` and overflow. All boxes use `box-sizing: border-box` by default. The following cases do not match browser layout:

- Grid tracks sized by the content of items with percentage padding
- Boxes whose width depends on their height through several nested containers
- Inline blocks with negative margins
- `.direction = .rtl` applies to text but does not mirror box layout
