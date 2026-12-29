# Languages and regions

## Dates, times and numbers

`app.locale` contains the format of dates, times and numbers. `App.run` initializes it from the system. The components `kit.calendar`, `kit.dateField`, `kit.timeField` and `kit.numberField` use it for display and input.

```live
regions A select for the region, fields for a day and a time, and greetings in four languages
```

To format a value in text, pass it through the locale:

```example
regions.zig format
```

An app can change the locale at any time:

```example
regions.zig locale
```

Month and weekday names, and the labels for the morning and the afternoon, are in English. Set `.months`, `.weekdays`, `.weekdays_short`, `.am` and `.pm` to translate them. Set `.system_locale = false` in [`RunOptions`](api-app.html#RunOptions) to ignore the settings of the system.

## Writing systems

Text is shaped with HarfBuzz, which supports complex scripts such as Arabic, Devanagari and Thai. Characters that the current font does not contain are taken from system fonts, including color emoji.

The direction of a paragraph is determined by its first letter, so Arabic and Hebrew text is aligned to the right. Set `.direction` to override it. The layout of boxes is not mirrored.

Input methods for Chinese, Japanese and Korean work in all inputs. The text being composed is displayed in the field, and the list of candidates is displayed next to it.

## Translating the interface

ZUI does not include a translation system. Text displayed by components is set in their options, such as the `.empty` of a combo box or the `.placeholder` of a command palette. The accessible names of built-in buttons, such as the arrows of a calendar, are in English.
