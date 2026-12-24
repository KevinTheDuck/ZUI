# Lists, tables and trees

For a few dozen rows, loop and add children. For more, use `kit.list`, `kit.table` or `kit.tree`, which build only the rows in view, so that a hundred thousand scroll as smoothly as ten.

## Tables

The view keeps the table's state, which holds its column widths and order, and which rows are picked:

```example
lists.zig state
```

```example
lists.zig render
```

```picture
lists A table of cities and how many people live in each
```

The user can sort by a title, drag columns wider or into another order, and pick rows with the mouse or the keyboard. The app sorts its own rows when told to.

## Lists

`kit.list` calls a function of yours for each row in view:

```example
snippets.zig list
```

```example
snippets.zig row
```

- Leave `.row_height` out for rows of different heights. They are measured as they come into view.
- `.columns` puts rows side by side, as a grid. `.groups` puts them under headers that stay in view.
- `.stick_to_end = true` follows a log or a chat as rows come in.
- `.on_select`, `.on_activate` and `.selection` make rows pickable, with the arrow keys as well.

## Trees

[`kit.tree`](kit-tree.html) asks what is in each branch by an id of yours, and keeps which branches are open.
