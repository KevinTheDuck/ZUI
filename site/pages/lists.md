# Lists, tables and trees

`kit.list`, `kit.table` and `kit.tree` are virtualized: they build only the rows in view. Use them for more than a few dozen rows.

## Tables

`kit.Table` stores the column widths, column order and scroll position. `kit.Selection` stores the selected rows. Both are owned by the view:

```example
lists.zig state
```

```example
lists.zig render
```

```picture
lists A table of cities and how many people live in each
```

Columns can be sorted, resized and reordered by the user, and rows can be selected with the mouse or the keyboard. Sorting calls `.on_sort`, and the app sorts its data.

## Lists

`kit.list` calls a function to build each visible row:

```example
snippets.zig list
```

```example
snippets.zig row
```

| Option | Description |
| --- | --- |
| `.row_height` | The height of every row. If omitted, rows are measured as they come into view. |
| `.columns` | Arranges items in a grid |
| `.groups` | Adds sticky group headers |
| `.stick_to_end` | Keeps the list scrolled to the end as rows are added |
| `.on_select`, `.on_activate`, `.selection` | Enables selection with the mouse and the keyboard |

## Trees

`kit.tree` requests the children of each expanded node by its id. `kit.Tree` stores which nodes are expanded. See [Tree](kit-tree.html).
