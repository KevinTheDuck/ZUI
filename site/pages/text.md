# Text and inputs

## Text

```example
snippets.zig texts
```

`ui.rich` combines spans with different styles in one paragraph. The handler of a link span receives the number assigned to it:

```example
snippets.zig link
```

Text is shaped with HarfBuzz and rasterized with FreeType. Missing glyphs and color emoji are taken from system fonts. Bidirectional text is supported, including Arabic and Hebrew. See [Languages and regions](languages.html#writing-systems). `.font_features` enables OpenType features, such as `.on("tnum")` for tabular figures.

The default font is the system UI font. To bundle a font, pass it to `App.create`:

```zig
const app = try zui.App.create(gpa, .{
    .io = init.io,
    .default_font = .{ .bytes = .{ .name = "Outfit", .data = @embedFile("Outfit.ttf") } },
});
```

## Selection

Text can be selected and copied across elements. Set `.user_select = false` to disable selection in a box. Controls disable it by default.

## Inputs

An input edits a `zui.TextField` owned by the view. Release it with `deinit`:

```example
snippets.zig inputs
```

```example
snippets.zig typed
```

`text()` returns the content and `set(cx, value)` replaces it. Inputs support undo and redo, platform-specific word and line navigation, and IME composition. The options `.secret`, `.read_only` and `.max_length` configure password, read-only and limited inputs. `.keyboard` selects the on-screen keyboard on touch devices, such as `.digits` or `.email`.

`kit.textField` adds a label, an icon, a clear button and [validation](forms.html).

## Text areas

`ui.textArea` edits multiple lines. Lines are laid out as they scroll into view, which allows files of several megabytes to be edited:

```example
snippets.zig editor
```

Marks add colors, highlights and underlines to byte ranges. They are grouped in named layers and move with the text as it is edited:

```example
snippets.zig marks
```

## Markdown and code

```example
snippets.zig markdown
```

`kit.markdown` renders CommonMark with GitHub tables, task lists and callouts. `kit.codeBlock` renders highlighted source code.
