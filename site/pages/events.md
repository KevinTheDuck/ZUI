# Events and actions

## Event handlers

`.on(cx, self, function, .{arguments})` binds a function to an event. `.on0(cx, self, function)` binds a function without arguments. The event parameter is optional:

```zig
fn clicked(self: *View, cx: *zui.EventCx) void
fn clicked(self: *View, cx: *zui.EventCx, e: *zui.MouseEvent) void
fn clicked(self: *View, cx: *zui.EventCx, e: *zui.MouseEvent, id: u32) !void
```

Events propagate from the innermost element outward. Call `e.stop()` to stop propagation. `on_key_down_capture` and `on_mouse_down_capture` are called before, from the outermost element inward.

While a button is held, `on_mouse_move` and `on_mouse_up` are also called on the element it was pressed on, wherever the pointer is.

See [Element options](api-ui.html#Options) for all events and [Events](api-events.html) for their fields.

## Actions and keys

An **action** is a command that can be triggered by a key binding, a menu item or code. Any struct can be an action:

```example
actions.zig actions
```

A view declares the actions it handles, and a `key_context` that key bindings can refer to:

```example
actions.zig handlers
```

Bind keys and menu items to actions in `main`:

```example
actions.zig bind
```

```live
actions A window with a View menu above a sentence about actions
```

- `primary` is Ctrl on Linux and Windows, and Command on macOS.
- `"g g"` is a sequence of keys.
- The last argument is the context in which the binding is active. `""` is global, `"Reader"` matches that key context, and `"Studio > Editor"` matches an `Editor` inside a `Studio`. The innermost matching context takes precedence.

`cx.dispatch(.of(Zoom{ .by = 2 }))` dispatches an action from code. Actions are delivered to the focused element and propagate outward to the first handler.

Escape closes the topmost menu, popover or dialog before a binding of the content behind it is used.

## Focus

Tab moves focus between controls. Set `.focus = .of("name")` to make any element focusable, and call `cx.focus(.of("name"))` to focus it. `cx.refocus` does the same without bringing up the on-screen keyboard of a phone, for example when a popup closes. The `focus_visible` style applies when focus was moved with the keyboard, and always to inputs.

Pressing a control focuses it. In a toolbar of an app with single-key shortcuts, call `e.keepFocus()` in `on_mouse_down` of the bar, so that the keys still go to the content after a button is clicked.

## Gestures

Pan, pinch and long-press events are supported with a mouse, a touchpad and a touch screen:

```example
snippets.zig gestures
```

```example
snippets.zig pan
```

The final pan event contains the release `velocity`. `.touch_action` specifies which touch gestures an element leaves to scrolling.

## Dragging without limits

`cx.holdPointer()` hides the pointer and keeps it in place until the button is released. Movement continues past the edges of the screen, for example to turn a 3D view or change a number. The pointer reappears where it was:

```example
snippets.zig hold
```

`MouseEvent.delta` and `PanEvent.delta` contain the distance since the previous event.

## Clipboard

`cx.setClipboardText(text)` writes text to the clipboard and `cx.clipboardText(gpa)` reads it. Inputs and selected text support the system's copy and paste shortcuts.
