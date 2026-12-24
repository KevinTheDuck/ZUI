# Testing

`zui.app.Headless` runs an app without a window or a GPU. It uses the same input, layout and rendering code as a real window, and its own clock, so tests are quick and never wait.

```example
app/src/main.zig test
```

## Driving the app

| | |
| --- | --- |
| `h.settle()` | Renders until nothing more changes |
| `h.clickOn(.button, "Save")` | Clicks a control by its role and name |
| `h.fill(.text_input, "Email", "a@b.c")` | Replaces the text of an input |
| `h.press("primary-s")` | Presses keys, or several: `"down down enter"` |
| `h.click(x, y)`, `h.hold`, `h.move`, `h.release` | Works the pointer |
| `h.tap`, `h.swipe`, `h.pinch` | Works a touch screen |
| `h.advance(300)` | Lets time pass, for timers and motion |
| `h.finishTasks()` | Waits for the app's jobs |
| `h.pickMenu("Save")`, `h.clickNotification(…)` | Answers what the system would show |

`view.get(app).?` gives the view, to look at its state. The [reference](api-headless.html) lists the rest.

## Looking at the result

`h.dumpAlloc(gpa)` writes the laid-out tree as text, to compare with what you expect. `h.accessText(gpa)` writes it as a screen reader would have it.

`h.savePicture(io, "app.png", .{ .scale = 2 })` draws it on the GPU and saves a PNG. The pictures on this site are made that way.

## In a running app

Press F12 for the inspector: it outlines the box under the pointer, with its styles and size. `RunOptions.inspector_hotkey` changes the key or turns it off.
