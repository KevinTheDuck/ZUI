# Tutorial

This tutorial builds a task list. It covers text input, keyed lists, styles, animation and testing. Start from the project created in [Getting started](getting-started.html).

```live
tasks A task list with a field to add tasks and three tasks, one of them done
```

The complete program is [`tasks.zig`](https://github.com/KevinTheDuck/ZUI/blob/main/site/examples/tasks.zig). It starts with three tasks, which its `sample` function adds.

## State

The fields of a view hold its state:

```example
tasks.zig state
```

- `zui.TextField` stores the text, caret, selection and undo history of an input. The view owns it and can read or set its text at any time.
- `deinit` is called when the view is released. `app.gpa` is the allocator passed to `App.create`.
- Each task has a unique `id`, used below to identify its row.

## Rendering

`render` builds the element tree from the state:

```example
tasks.zig render
```

- `ui.col` and `ui.row` create flex containers. `ui.div` creates a block container.
- `.children` accepts a tuple of elements, strings and optionals. A `null` child is skipped.
- `kit.textField`, `kit.button` and `kit.checkbox` are [components](components.html). They include keyboard and accessibility support.
- `.key` identifies an element across renders. Keyed rows keep their focus and animations when other rows are added or removed.

`.on(cx, self, function, .{arguments})` binds an event handler. `.on0` binds a handler that takes no arguments.

## Event handlers

```example
tasks.zig handlers
```

A handler receives the view, an `*zui.EventCx`, optionally the event, and the bound arguments. `cx.notify()` schedules the view to render again.

Handlers can return errors. They are passed to `app.on_error`, or logged if it is not set.

This view uses plain fields with `cx.notify()`. A [signal](views.html#signals) notifies its readers automatically and can be shared between views.

## Styles and animation

```example
tasks.zig styles
```

Styles are `zui.Style` constants whose fields correspond to CSS properties. `.surface`, `.border` and `.accent` are [theme colors](styles.html#colors) with a light and a dark value.

- `transition` animates changes of opacity and border over 150 ms.
- `starting` sets the values a new row transitions from.
- `.leave = &leaving` sets the style a removed row transitions to. The row stays on screen until the transition ends.

## Testing

`Headless` runs the app without a window and simulates user input:

```example
tasks.zig test
```

`clickOn` and `fill` locate controls by accessible role and name. See [Testing](testing.html).
