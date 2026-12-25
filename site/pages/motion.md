# Animation

Animations are declared in styles. Changing state starts them.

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

`.transition` lists the properties to animate and their durations. Every property with intermediate values can be animated, including layout properties such as `width`. A transition that is interrupted continues from the current value.

`.ease` sets the timing function: a CSS keyword, a cubic Bézier curve, steps or a spring. See [`Easing`](api-values.html#Easing).

## Enter and exit animations

- `.starting` sets the style an element transitions from when it is added.
- `.leave` sets the style an element transitions to when it is removed. The element must have a `.key`. It is removed after its transitions and animations end.
- `.presence = .out_in` on the parent delays entering children until leaving children are removed.

## Keyframes

`.animation` plays a list of `zui.Keyframe` values, once or repeatedly. Animations do not request frames while the element is out of view.

## Staggered animations

`.delay_per_index_ms` delays each element by its `.index` option multiplied by the given time.

## Theme transitions

Call `cx.reveal(.{ … })` before `cx.setScheme` to reveal the new theme in an expanding circle.
