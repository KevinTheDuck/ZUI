# Your first app

In this guide you build a task list. It takes text, keeps a list, and animates tasks in and out. It assumes the project from [Getting started](getting-started.html).

```picture
tasks A task list with a field to add tasks and three tasks, one of them done
```

## The state

The view is a struct, and its fields are its state:

```example
tasks.zig state
```

- `zui.TextField` holds the text, caret, selection and undo history of an input. The view owns it, so you can read or set the text at any time.
- `deinit` runs when the view is released. `app.gpa` is the allocator you gave `App.create`.

Each task has an `id` that never changes. The list needs it later, to follow tasks as they come and go.

## Rendering

`render` returns a tree of elements made from that state:

```example
tasks.zig render
```

- `ui.col` and `ui.row` are boxes that lay their children out down or across. `ui.div` is a plain box.
- `.children` takes a tuple of elements, strings and nulls. An `if` that gives `null` shows nothing.
- `kit.textField`, `kit.button` and `kit.checkbox` are [components](components.html) with their keyboard and accessibility behavior built in.
- `.key` tells ZUI which row is which between renders, so a task keeps its focus and animations when others are removed.

Handlers are bound with `.on(cx, self, function, .{arguments})`. `.on0` is the same without arguments.

## Handling events

```example
tasks.zig handlers
```

A handler takes the view, an `*zui.EventCx`, the event if it wants it, and the arguments it was bound with. `cx.notify()` renders the view again. A handler may return an error, which goes to `app.on_error`, or to the log when there is none.

The view uses plain fields and `cx.notify()` here. The counter used a [signal](views.html#signals) instead, which does this by itself and can be shared between views.

## Styles and motion

```example
tasks.zig styles
```

Styles are constants of the type `zui.Style`, with the names and rules of CSS. `.surface`, `.border` and `.accent` are the look's colors, which differ in light and in dark.

The animation is all in the style:

- `transition` says that a change of opacity or border takes 150 ms.
- `starting` is what a new row fades in from.
- `.leave = &leaving` on the row is what it fades out to. ZUI keeps showing a removed row until that ends.

## Testing it

`Headless` drives the app as a user would, without a window:

```example
tasks.zig test
```

`clickOn` and `fill` find controls by their accessible role and name, so the test also proves that a screen reader can tell them apart. See [Testing](testing.html).

The whole program is [`tasks.zig`](https://github.com/KevinTheDuck/ZUI/blob/main/site/examples/tasks.zig) in the repository.
