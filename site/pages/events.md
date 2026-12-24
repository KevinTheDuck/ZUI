# Events and actions

## Handlers

Bind a function to an event with `.on(cx, self, function, .{arguments})`, or `.on0` without arguments. The function may take the event, or leave it out:

```zig
fn clicked(self: *View, cx: *zui.EventCx) void
fn clicked(self: *View, cx: *zui.EventCx, e: *zui.MouseEvent) void
fn clicked(self: *View, cx: *zui.EventCx, e: *zui.MouseEvent, id: u32) !void
```

Events go from the innermost element outward. `e.stop()` ends that. `on_key_down_capture` and `on_mouse_down_capture` go the other way, first to the outermost.

[Element options](api-ui.html#Options) lists every handler, and [Events](api-events.html) what each event carries.

## Actions and keys

An **action** is a thing the user can do, apart from how they ask for it. It is any struct:

```example
actions.zig actions
```

A view handles actions, and names its part of the app with a `key_context`:

```example
actions.zig handlers
```

Keys and menus then send them:

```example
actions.zig bind
```

- `primary` is Ctrl, and Command on macOS.
- `"g g"` is a sequence of two keys.
- The last argument is where the keys apply: `""` for everywhere, `"Reader"`, or `"Studio > Editor"` for an editor inside a studio. The innermost context wins.
- `cx.dispatch(.of(Zoom{ .by = 2 }))` sends one from code.

An action goes to the innermost element around the focus that handles it.

## Focus

Tab moves through controls in order. Give any element `.focus = .of("name")` to make it take focus, and move it there with `cx.focus(.of("name"))`. `focus_visible` styles show only for focus that came from the keyboard, and in inputs.

## Gestures

A pan, a pinch and a long press work alike with a mouse, a touchpad and a touch screen:

```example
snippets.zig gestures
```

```example
snippets.zig pan
```

A pan's `velocity` at its end says how hard it was thrown. `.touch_action` says which gestures a box leaves to scrolling.

## The clipboard

`cx.setClipboardText(text)` and `cx.clipboardText(gpa)` write and read it. Inputs and selected text copy by themselves.
