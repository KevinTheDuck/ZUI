# Motion

Motion belongs to the style. State changes at once, and the style says how the change shows.

```example
motion.zig styles
```

```example
motion.zig render
```

```picture
motion A wide panel, a green dot and a note
```

## Transitions

`.transition` lists properties and how long a change of them takes. Any property that has values in between can move, layout ones too: when a width moves, what is beside it moves along. A change halfway starts from where the box is.

`.ease` takes the CSS curves, a cubic Bézier of your own, steps, and springs. See [`Easing`](api-values.html#Easing).

## Entering and leaving

- `.starting` is the style a box transitions from when it first shows.
- `.leave`, on an element with a `.key`, is the style laid over it once `render` no longer returns it. It stays until its transitions and animations end.
- `.presence = .out_in` on the parent makes new children wait for the old ones to leave.

## Keyframes

`.animation` runs a list of `zui.Keyframe`s, once or without end. An animation that is out of sight asks for no frames.

## Staggering

`.delay_per_index_ms` starts each of a group a little after the one before it. Give the elements their `.index`.

## A theme's reveal

`cx.reveal(.{ … })` before `cx.setScheme` opens the new theme in a growing circle over the old one.
