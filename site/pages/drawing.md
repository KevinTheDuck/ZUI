# Drawing and charts

```live
drawing Three rings and a bar chart of steps by weekday
```

## Canvas

`ui.canvas` calls a function to draw its content. Coordinates are logical pixels relative to the top left corner:

```example
drawing.zig canvas
```

`c.region` associates a shape with an id. Mouse events inside the shape report the id in `e.region`:

```example
drawing.zig render
```

A canvas can fill and stroke paths with colors and gradients, and draw text, images, icons and SVG. `save` and `restore` preserve the state changed by `translate`, `rotate`, `clip` and `opacity`. For animation, draw based on `c.now_ms` and call `c.animate()` to request the next frame. See [Canvas](api-canvas.html).

## Charts

`zui.charts` provides line, area, bar and pie charts with tooltips, keyboard navigation and an interactive legend:

```example
plots.zig data
```

```example
plots.zig render
```

```live
plots A line chart of downloads by month next to a pie chart of the totals
```

`charts.table` displays the data of a chart as a table. See [`zui.charts`](api-charts.html).

## Images and icons

```example
snippets.zig images
```

Supported formats are PNG, JPEG, WebP, GIF, BMP and TGA, including animated GIF and WebP. Images are decoded on a worker thread. Icons are SVG paths drawn in the current text color. `kit.svgView` displays an SVG document with zooming and panning.

## Surfaces

`ui.surface` displays a texture from one of three sources:

| Source | Description |
| --- | --- |
| `.pixels` | A pixel buffer written by the app, such as a video frame |
| `.shader` | A fragment shader, with up to 16 parameters set by the app |
| `.gpu` | A function that records SDL GPU commands, such as a 3D scene. Not available in web browsers. |

This view writes each frame to a pixel buffer. Increasing `.version` uploads the buffer again:

```example
pixels.zig life
```

```live
pixels A grid of living and dead cells in Conway's Game of Life
```

A `.gpu` function that keeps its own GPU objects must create them again when `gpu.restarts` changes. The previous objects are released with the lost device. The texture keeps its content between draws, so the function can return early when nothing changed.

`zui.render.sdl` declares the SDL functions. A module that draws without importing all of ZUI can import only SDL, in `build.zig`:

```zig
scene.addImport("sdl3", zui.module("sdl3"));
```

See [Surfaces](api-surface.html) for how to compile shaders for Vulkan, Direct3D, Metal, WebGPU and WebGL 2.
