# Accessibility

All components in `zui.kit` have accessible roles, names and states, and can be operated with the keyboard.

## Names

Provide a name for controls and images that have no text:

```example
snippets.zig named
```

## Custom elements

`.a11y` sets the role, name and state of an element. The role also determines its keyboard behavior. This checkbox can be focused and toggled with Space:

```example
snippets.zig accessible
```

Set `.live` to have changes to the text of an element announced.

## Screen readers

| Platform | Interface | Support |
| --- | --- | --- |
| Linux | AT-SPI | Supported |
| Windows | UI Automation | Not supported |
| macOS | NSAccessibility | Not supported |

On Linux, the app connects to AT-SPI when assistive technology is running. Screen readers such as Orca can read, focus, activate, select and edit elements. No configuration is required.

## Testing

`h.accessText(gpa)` returns the accessibility tree as text on every platform:

```example
snippets.zig access
```

`h.clickOn(.button, "Delete")` fails if no button has that name.

## System settings

Apps follow the system's light or dark setting and display scale. See [Theming](theming.html#reduced-motion) to reduce motion.
