# Accessibility

All components in `zui.kit` have accessible roles, names and states, and can be operated with the keyboard.

## Names

Provide a name for controls and images that have no text:

```example
snippets.zig named
```

## Values

Screen readers read a slider or progress bar as a number or a percentage of its range. Set `.value_text` when the value is displayed differently:

```example
snippets.zig value_text
```

## Custom elements

`.a11y` sets the role, name and state of an element. The role also determines its keyboard behavior. This checkbox can be focused and toggled with Space:

```example
snippets.zig accessible
```

Set `.live` to have changes to the text of an element announced.

## Tables

Screen readers read `kit.table` and the tables in `kit.markdown` by row and column. For a custom table, set the `.table` role on the container and `.columns` to the number of columns. Its children are the cells, in reading order:

```example
snippets.zig table
```

## Screen readers

| Platform | Interface | Support |
| --- | --- | --- |
| Linux | AT-SPI | Supported |
| Windows | UI Automation | Supported |
| macOS | NSAccessibility | Not supported |
| Web browsers | HTML elements with ARIA roles | Supported |

Screen readers can read, focus, activate, select and edit elements. No configuration is required. The accessibility tree is built only while assistive technology is running.

Setting the value of a slider or spin button moves it one step toward that value.

## Testing

`h.accessText(gpa)` returns the accessibility tree as text on every platform:

```example
snippets.zig access
```

`h.clickOn(.button, "Delete")` fails if no button has that name.

## System settings

Apps follow the system's light or dark setting and display scale. See [Theming](theming.html#reduced-motion) to reduce motion.
