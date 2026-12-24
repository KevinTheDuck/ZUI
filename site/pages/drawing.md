# Drawing and charts

```picture
drawing Three rings and a bar chart of steps by weekday
```

## Canvas

`ui.canvas` is a box you draw in. Coordinates are logical pixels from its top left corner:

```example
drawing.zig canvas
```

`c.region` names a shape for the pointer. Mouse events on the canvas carry it as `e.region`:

```example
drawing.zig render
```

Paths fill and stroke with colors and gradients, and there is `text`, `image`, `icon` and `svg`. `save` and `restore` go around `translate`, `rotate`, `clip` and `opacity`. For a drawing that moves, use `c.now_ms` and call `c.animate()`. The [Canvas reference](api-canvas.html) has it all.

## Charts

`zui.charts` draws lines, areas, bars and pies in the look's colors, with the values at the pointer or the arrow keys and a legend that hides series. `charts.table` shows the same numbers as a table. See [`zui.charts`](api-charts.html).

## Images and icons

```example
snippets.zig images
```

PNG, JPEG, WebP, GIF, BMP and TGA load on a worker thread, and GIF and WebP play. An icon is SVG path data drawn in the text's color. `kit.svgView` shows whole SVG documents, to zoom and pan.

## Pixels and shaders

`ui.surface` shows a texture:

- `.pixels` takes pixels the app writes, for a video or an emulator.
- `.shader` colors the box with a fragment shader of yours. ZUI's own [banner](https://github.com/KevinTheDuck/ZUI/blob/main/brand/banner.zig) is one.
- `.gpu` hands your draw function SDL's GPU commands and a texture, for a 3D scene.

[Surfaces](api-surface.html) shows how to compile a shader for Vulkan, Metal and Direct3D from one HLSL file.
