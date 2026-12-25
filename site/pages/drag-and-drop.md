# Drag and drop

An element with `.drag` can be dragged. It carries a value of any type that does not own memory:

```example
board.zig types
```

An element with `.drops` accepts the types of its drop handlers:

```example
board.zig handlers
```

```picture
board A board with two columns of cards
```

## Styles

| Field | Applies to |
| --- | --- |
| `.dragging` | The element being dragged |
| `.can_drop` | Every element that accepts the dragged value |
| `.drag_over` | The accepting element under the pointer |

## Drop position

`on_drag_over` is called as the pointer moves over a drop target. Use it to display the drop position, or call `e.refuse()` to reject the drop.

Scroll containers scroll automatically while the pointer is near an edge. Escape cancels the drag.

## Other apps

Files dropped from other apps are received as `zui.Files`, and text as `zui.DroppedText`.

`.drag_out` provides the data for other apps, as `.{ .files = &.{path} }` or `.{ .text = text }`. It is supported on Linux and Windows.

## Rows

`kit.list`, `kit.table` and `kit.tree` accept a `.box` function that wraps each row in an element with `.drag` or `.drops`.
