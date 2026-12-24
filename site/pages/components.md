# Components

`zui.kit` has the controls most apps need. Each comes with its keyboard behavior, its accessible role and name, a light and a dark look, and right focus handling. They are ordinary functions over `zui.ui`, so what they do you can do too.

```example
snippets.zig buttons
```

All take `.class` and `.style` to adjust them, `.key` to tell them apart, and `.disabled`.

## Where values live

A control never owns your data. Say where its value is in one of three ways:

```example
snippets.zig values
```

The handler gets a `kit.Change` of the value's type:

```example
snippets.zig change
```

An enum's fields become the choices by themselves: `day` shows as "Day". Give `.options` to write them yourself.

## Menus and tooltips

```example
snippets.zig menus
```

Menus, selects and tooltips open past the window's edge where the system allows it.

## Dialogs and toasts

Show a dialog by rendering it while your state says so:

```example
snippets.zig dialog
```

```example
snippets.zig toast
```

Focus stays inside a modal while it is open, and returns to where it was.

## Command palette

```example
snippets.zig palette
```

A command with an `.action` shows the shortcut bound to it. See [Events and actions](events.html).

## Structure

```example
snippets.zig structure
```

`kit.dock` has tabbed panels that the user drags apart and rearranges. `kit.sheet`, `kit.disclosure`, `kit.accordion`, `kit.toolbar` and `kit.breadcrumbs` cover the rest.

## Popups of your own

An `.overlay` puts any element in the window's top layer, beside its parent:

```example
snippets.zig popup
```

## All components

| | |
| --- | --- |
| Actions | [Button](kit-button.html), [Menu](kit-menu.html), [Menu bar](kit-menu_bar.html), [Command palette](kit-palette.html), [Toolbar and breadcrumbs](kit-bars.html) |
| Choices | [Checkbox and switch](kit-check.html), [Radio group and segmented](kit-choice.html), [Select](kit-select.html), [Combo box and multi-select](kit-combo.html) |
| Input | [Text field](kit-field.html), [Number field](kit-number.html), [Slider](kit-slider.html), [Dates and times](kit-dates.html), [Color picker](kit-color.html), [Form](kit-form.html) |
| Data | [List](kit-list.html), [Table](kit-table.html), [Tree](kit-tree.html), [Pager](kit-pager.html), [Selection](kit-selection.html) |
| Layout | [Tabs](kit-tabs.html), [Split pane](kit-split.html), [Dock](kit-dock.html), [Scroll view](kit-scroll.html), [Disclosure and accordion](kit-disclosure.html) |
| Over the page | [Modal and sheet](kit-modal.html), [Tooltip](kit-tooltip.html), [Toast](kit-toast.html) |
| Content | [Image and avatar](kit-image.html), [Code block](kit-code.html), [Markdown](kit-markdown.html), [SVG view](kit-svg_view.html), [Progress, badge, banner](kit-feedback.html), [Icons](kit-icons.html) |
