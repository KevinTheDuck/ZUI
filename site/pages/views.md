# Views and state

A view is a struct with `pub fn render(self, cx) *zui.Element`. It may also have:

- `mounted(self, cx: *zui.EventCx)`, called once before its first render, to start timers or load data
- `deinit(self, app: *zui.App)`, called when it is released

Handlers and `mounted` may return errors.

## Changing state

Change a field and call `cx.notify()`, and the view renders again. That is all there is to it for state only one view shows.

## Signals

A `zui.Signal(T)` is a value that knows who reads it. `get(cx)` in `render` subscribes the view. `set(cx, value)` renders every view that read it, wherever they are. `peek()` reads without subscribing, for handlers.

Here a cart is shared by several product views and the shop around them:

```example
views.zig shared
```

`zui.Derived(T)` is computed from other signals, and changes only when its result does. See the [reference](api-signals.html).

## Views in views

`cx.mount` puts a view in the tree. ZUI creates it the first time and keeps it as long as the parent renders it under the same key:

```example
views.zig parent
```

```picture
views A clock, three products with Buy buttons, and a count of the cart
```

A mounted view renders on its own. The clock below ticks each second, and the shop around it is not rendered for it:

```example
views.zig clock
```

A field named `props` is updated from the parent on every render, and the view renders again when it differs. Other fields keep the view's own state.

## State of the whole app

`cx.global(T)` gives the app's one value of a type, made by `T.init(app)` when first asked for:

```example
snippets.zig settings
```

## Components without state

When a piece of the interface has no state of its own, write a function that returns an element. It can take the same `cx`, options and handlers as ZUI's own:

```example
snippets.zig card
```
