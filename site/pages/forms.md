# Forms

A `kit.Form` holds back a submit until nothing is wrong with its fields.

```example
forms.zig state
```

```example
forms.zig render
```

```picture
forms A form with a name, an email address, a plan, a number of seats and a switch
```

- `.rules` say what a text must be: `.required`, `.email`, `.atLeast(8)`, `.atMost(80)`, or `.custom(f)` with a function of yours.
- `.check` takes a message for anything else, such as a name that is taken. It is null when all is well.
- `self.form.submit(cx, handler)` wraps the button's handler. When something is wrong it shows what, and moves focus to the first such field instead.

A message shows only once the user has left a field after changing it, or tried to submit.

`kit.formField` puts a label, a description and an error around any control, and `kit.fieldGroup` a title around several. Other fields that work in a form are [`numberField`](kit-number.html), [`comboBox` and `multiSelect`](kit-combo.html), and [`dateField` and `timeField`](kit-dates.html).
