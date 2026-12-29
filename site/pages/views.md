# Views and state

A view is a struct with a `render` function:

```zig
pub fn render(self: *View, cx: *zui.RenderCx) *zui.Element
```

Two further functions are optional:

| Function | Called |
| --- | --- |
| `mounted(self, cx: *zui.EventCx)` | Once, before the first render. Use it to start timers or load data. |
| `deinit(self, app: *zui.App)` | When the view is released. Use it to free resources. |

`mounted` and event handlers can return errors.

## Local state

State used by a single view can be stored in plain fields. After changing a field, call `cx.notify()` to render the view again.

## Signals

A `zui.Signal(T)` is an observable value. It can be shared between views.

| Method | Description |
| --- | --- |
| `get(cx)` | Returns the value and subscribes the view being rendered |
| `set(cx, value)` | Changes the value and renders every subscribed view again |
| `peek()` | Returns the value without subscribing |

In this example, several product views and their parent share a cart:

```example
views.zig shared
```

`free_shipping` is a `zui.Derived(T)`, a value computed from signals. The views that read it render again only when the computed value changes, not on every change of `items`. See [Signals](api-signals.html).

## Child views

`cx.mount` places a view in the element tree. The child is created on first use and released when the parent stops rendering it under the same key:

```example
views.zig parent
```

```live
views A clock, three products with Buy buttons, and a count of the cart
```

Child views render independently of their parent. This clock updates every second without rendering the shop that contains it:

```example
views.zig clock
```

A field named `props` receives its value from the parent on every render of the parent. The child renders again if the value changed. All other fields belong to the child.

## Global state

`cx.global(T)` returns a single instance of `T` shared by the whole app. It is created with `T.init(app)` on first use:

```example
snippets.zig settings
```

## Stateless components

A component without state is a function that returns an element:

```example
snippets.zig card
```
