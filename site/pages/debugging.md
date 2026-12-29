# Debugging and performance

## Inspector

Press F12 in a running app to open the inspector. It shows the bounds and styles of the element under the pointer. `RunOptions.inspector_hotkey` changes or disables the key.

## Errors

Event handlers, `mounted` and completion handlers of jobs can return errors. The app continues to run, and the error is logged. Set `app.on_error` to handle errors in one place, for example to display them:

```example
snippets.zig errors
```

```zig
app.on_error = showError;
```

Debug builds panic if a class points into the stack of `render`, and report memory that was not released when the app exits.

## Common problems

| Problem | Cause |
| --- | --- |
| The interface does not change | The handler does not call `cx.notify()` after changing a field |
| A row loses its focus or its animations when other rows are added or removed | The rows have no `.key` |
| A list does not scroll | The list or one of its ancestors has no limited height. See [Rows and columns](layout.html#rows-and-columns) |
| The interface stops responding during an action | The handler does work that belongs in a [job](jobs.html) |
| An exit animation does not play | The element has no `.key` |

## Performance

Views render only when they change. Measure performance with an optimized build, such as `-Doptimize=ReleaseFast`. Debug builds are considerably slower.

- Use `kit.list`, `kit.table` or `kit.tree` for long content. They create only the visible rows.
- Move parts that change often, such as a clock or a progress display, to a [child view](views.html#child-views). The rest of the window is not rendered again.
- Share state with [signals](views.html#signals) instead of rendering a common parent.
- Declare constant styles as classes instead of passing them in `.style`.

### Tracy

ZUI contains zones for the [Tracy](https://github.com/wolfpld/tracy) profiler. Enable them in `build.zig`:

```zig
const zui = b.dependency("zui", .{ .target = target, .optimize = optimize, .tracy = true });
```

Add zones to your own code with `zui.trace`:

```zig
const zone = zui.trace.zone(@src(), "parse");
defer zone.end();
```

Without the option, the zones have no cost.
