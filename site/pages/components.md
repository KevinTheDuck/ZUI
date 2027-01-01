# Components

`zui.kit` provides controls with keyboard navigation, focus management, accessibility roles, and light and dark themes.

```example
snippets.zig buttons
```

```live
controls Buttons, a menu, choices, fields for a plan and a date, and a slider
```

The [page of each component](#all-components) has an example that runs in the browser.

The `.icon` of a button is displayed before its text, and the `.end` after it. `.end` is an element, such as a badge with a count.

Most components accept `.key`, `.class` and `.style`. Interactive components also accept `.disabled`.

A component that wraps other elements, such as `kit.modal`, `kit.tooltip` or `kit.toolbar`, takes them as its last argument: an element, a string, or a tuple of them.

## Binding values

The value of a control is stored in the app. There are three ways to connect it:

| Option | Behavior |
| --- | --- |
| `.bind` | A pointer to a field. The control writes the field and renders the view again. |
| `.signal` | A pointer to a signal. The control reads and sets it. |
| `.value` with `.on_change` | The control calls the handler, which updates the state. |

```example
snippets.zig values
```

The handler receives a `kit.Change` of the value's type:

```example
snippets.zig change
```

Controls that offer a choice between enum values derive the options from the enum's fields. The field `day` is displayed as "Day", and an optional enum adds "None". Set `.options` to provide them explicitly. The `.description` of an option is a second line, displayed in radio groups and in the lists of selects and combo boxes.

## Menus and tooltips

```example
snippets.zig menus
```

A popover contains any elements, and content behind it remains usable. It closes with Escape, a press outside it or a second press on its button:

```example
snippets.zig popover
```

Menus, popovers, selects and tooltips can extend beyond the window on platforms that support popup windows.

## Dialogs and toasts

A dialog is open while it is rendered:

```example
snippets.zig dialog
```

```example
snippets.zig toast
```

A modal dialog traps focus. When it closes, focus returns to the element that had it before.

## Command palette

```example
snippets.zig palette
```

Commands with an `.action` display the key bound to that action. See [Events and actions](events.html).

## Tabs and panes

```example
snippets.zig structure
```

`kit.dock` provides tabbed panels that can be rearranged by dragging.

## Custom popups

Set `.overlay` to display an element in the top layer of the window, positioned relative to its parent:

```example
snippets.zig popup
```

## All components

| Category | Components |
| --- | --- |
| Actions | [Button](kit-button.html), [Menu](kit-menu.html), [Menu bar](kit-menu_bar.html), [Command palette](kit-palette.html), [Toolbar and breadcrumbs](kit-bars.html) |
| Choices | [Checkbox and switch](kit-check.html), [Radio group and segmented](kit-choice.html), [Select](kit-select.html), [Combo box and multi-select](kit-combo.html) |
| Input | [Text field](kit-field.html), [Number field](kit-number.html), [Slider](kit-slider.html), [Dates and times](kit-dates.html), [Color picker](kit-color.html), [Form](kit-form.html) |
| Data | [List](kit-list.html), [Table](kit-table.html), [Tree](kit-tree.html), [Pager](kit-pager.html), [Selection](kit-selection.html) |
| Layout | [Tabs](kit-tabs.html), [Split pane](kit-split.html), [Dock](kit-dock.html), [Scroll view](kit-scroll.html), [Disclosure and accordion](kit-disclosure.html) |
| Overlays | [Modal and sheet](kit-modal.html), [Popover](kit-popover.html), [Tooltip](kit-tooltip.html), [Toast](kit-toast.html) |
| Content | [Image and avatar](kit-image.html), [Code block](kit-code.html), [Markdown](kit-markdown.html), [SVG view](kit-svg_view.html), [Progress, badge, banner](kit-feedback.html), [Icons](kit-icons.html) |
