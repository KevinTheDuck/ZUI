# Forms

`kit.Form` validates fields and prevents submission while any of them is invalid.

```example
forms.zig state
```

```example
forms.zig render
```

```picture
forms A form with a name, an email address, a plan, a number of seats and a switch
```

## Validation

- `.rules` validates text: `.required`, `.email`, `.atLeast(8)`, `.atMost(80)`, or `.custom(f)` with a custom function.
- `.check` accepts an error message computed by the app, or `null` if the value is valid.
- `self.form.submit(cx, handler)` wraps the handler of the submit button. If a field is invalid, the handler is not called, errors are displayed and the first invalid field is focused.

An error is displayed after the user changes a field and leaves it, or attempts to submit the form.

## Other controls

`kit.formField` adds a label, a description and an error message to any control. `kit.fieldGroup` adds a title to a group of controls.

[`select`](kit-select.html), [`numberField`](kit-number.html), [`comboBox` and `multiSelect`](kit-combo.html), and [`dateField` and `timeField`](kit-dates.html) can also be used in forms.
