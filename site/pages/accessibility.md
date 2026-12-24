# Accessibility

## What components do for you

Every component of the kit has a role, a name and a state, works from the keyboard, and shows its focus. Dialogs keep focus inside them, menus follow the arrow keys, and an error is part of its field's description.

Your part is to name what has no text of its own:

```example
snippets.zig named
```

## Elements of your own

Say what an element is with `.a11y`. Its role also gives it that control's keys, so this box takes focus and answers to Space:

```example
snippets.zig accessible
```

## Checking it

A test sees the app as assistive technology does. `h.accessText(gpa)` writes the tree of roles, names and states:

```example
snippets.zig access
```

`h.clickOn(.button, "Delete")` fails when there is no such button, so tests written this way keep the names right.

## Screen readers

> [!IMPORTANT]
> The accessibility tree is complete and tested, but 0.1.0 does not hand it to screen readers yet. That connection is the next thing on ZUI's list.

## Other settings

ZUI follows the system's light or dark setting and its scale, and has a [setting to reduce motion](theming.html#reduced-motion). Text can be selected with the keyboard, and right-to-left languages run and edit as they should.
