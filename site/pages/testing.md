# Testing

`zui.app.Headless` runs an app without a window or a GPU. It uses the same input, layout and paint code as a real window and a simulated clock.

```example
app/src/main.zig test
```

## Simulating input

| Method | Description |
| --- | --- |
| `h.settle()` | Renders frames until nothing changes |
| `h.clickOn(.button, "Save")` | Clicks the control with this role and name |
| `h.fill(.text_input, "Email", "a@b.c")` | Replaces the text of an input |
| `h.press("primary-s")` | Presses one or more keys, such as `"down down enter"` |
| `h.click(x, y)`, `h.hold`, `h.move`, `h.release` | Simulates the mouse |
| `h.tap`, `h.swipe`, `h.pinch` | Simulates a touch screen |
| `h.advance(300)` | Advances the clock, in milliseconds |
| `h.finishTasks()` | Waits for running jobs |
| `h.pickMenu("Save")`, `h.clickNotification(…)` | Simulates a native menu or notification |

See [Headless](api-headless.html) for all methods.

## Inspecting the result

- `view.get(app).?` returns the view, for checks on its state.
- `h.dumpAlloc(gpa)` returns the layout tree as text, for snapshot tests.
- `h.accessText(gpa)` returns the accessibility tree as text.
- `h.savePicture(io, "app.png", .{ .scale = 2 })` renders the app to a PNG file. It requires a GPU driver.

## Inspector

Press F12 in a running app to open the inspector. It shows the bounds and styles of the element under the pointer. `RunOptions.inspector_hotkey` changes or disables the key.
