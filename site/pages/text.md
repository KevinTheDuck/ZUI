# Text and inputs

## Text

```example
snippets.zig texts
```

A link span's number comes to the handler:

```example
snippets.zig link
```

Text is shaped with HarfBuzz and rasterized with FreeType. Characters the font lacks come from the system's fonts, emoji in color. Arabic, Hebrew and mixed text run in the right direction and can be edited. `.font_features` turns on OpenType features, such as `.on("tnum")` for figures that line up.

The default font is the system's. To ship your own, give its bytes when you make the app:

```zig
const app = try zui.App.create(gpa, .{
    .io = init.io,
    .default_font = .{ .bytes = .{ .name = "Outfit", .data = @embedFile("Outfit.ttf") } },
});
```

## Selecting

Text can be selected and copied across elements, as on a web page. Controls turn it off for themselves, and `.user_select = false` does for a box of yours.

## Inputs

An input edits a `zui.TextField` that you keep in the view and release with `deinit`:

```example
snippets.zig inputs
```

```example
snippets.zig typed
```

Read it with `text()` and change it with `set(gpa, value)`. `kit.textField` adds a label, an icon, a clear button and [validation](forms.html). Inputs support undo, word and line movement as each system does it, IME composition, `.secret` for passwords, `.read_only` and `.max_length`.

## Editors

`ui.textArea` takes many lines, and lays them out as they come into view, so files of many megabytes open at once:

```example
snippets.zig editor
```

Colors, highlights and underlines go on ranges of bytes, in named layers that move with the text as it is edited:

```example
snippets.zig marks
```

## Markdown and code

```example
snippets.zig markdown
```

`kit.markdown` shows CommonMark with GitHub's tables, task lists and callouts. It parses again only when the source changes.
