# Drag and drop

A box with `.drag` can be picked up. It carries a value of any type that owns no memory:

```example
board.zig types
```

A box with `.drops` takes the types its handlers do:

```example
board.zig handlers
```

```picture
board A board with two columns of cards
```

- **Files** from other apps are a drop of `zui.Files`, and text of `zui.DroppedText`.
- **Out of the window**, other apps get what `.drag_out` says: `.{ .files = &.{path} }` or `.{ .text = text }`. This works on Linux. On Windows and macOS the drag stays in the window for now.
- **Styles**: `.dragging` for the box picked up, `.can_drop` for every box that would take it, and `.drag_over` for the one under the pointer.
- `on_drag_over` follows the pointer, to show where a drop would go. `e.refuse()` in it turns down what the type allows.
- Boxes that scroll do so while something is held near their edge. Escape cancels.

`kit.list`, `kit.table` and `kit.tree` take a `.box` function to make their rows draggable.
