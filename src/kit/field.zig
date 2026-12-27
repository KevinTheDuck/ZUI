//! A text input with a label, an optional icon, a clear button and custom content, and a
//! description or an error message. The text is stored in a `TextField`.
//!
//!   kit.textField(cx, .{ .label = "Email", .placeholder = "you@example.com", .error_text = self.email_error }, &self.email)
//!   kit.textField(cx, .{ .icon = &icons.search, .placeholder = "Search", .clearable = true }, &self.query)

const std = @import("std");
const style = @import("style");
const scene = @import("scene");
const text = @import("text");
const element = @import("element");
const App = @import("app").App;
const Look = @import("Look.zig");
const kit = @import("root.zig");
const form_mod = @import("form.zig");

const ui = element.ui;
const Element = element.Element;
const Handler = element.Handler;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;

pub const Options = struct {
    /// The label above the field. Used as the accessible name. Copied.
    label: ?[]const u8 = null,
    placeholder: []const u8 = "",
    /// The text below the field. Used as the accessible description. Copied.
    description: ?[]const u8 = null,
    /// An error message. Displayed immediately, instead of the description. Copied.
    error_text: ?[]const u8 = null,
    /// Validation rules: `&.{ .required, .email, .atLeast(8) }`. The error is displayed after the
    /// user changes the field and leaves it, or attempts to submit the form.
    rules: []const form_mod.Rule = &.{},
    /// An error message computed by the app, or null if the value is valid. Displayed under the
    /// same conditions as `rules`, which take precedence.
    check: ?[]const u8 = null,
    /// The form that contains the field. It cannot be submitted while the field is invalid. Enter
    /// submits it.
    form: ?*form_mod.Form = null,
    /// An icon at the start of the field, in 16 units.
    icon: ?*const scene.Icon = null,
    /// Displays a button that clears the field.
    clearable: bool = false,
    /// An element at the end of the field, such as a unit or a button.
    end: ?*Element = null,
    /// Allows multiple lines, as in `ui.textArea`. Ctrl+Enter (Command+Enter on macOS) submits.
    multiline: bool = false,
    /// Displays bullets instead of the text and disables copying.
    secret: bool = false,
    /// The on-screen keyboard shown where there is one, as on a phone.
    keyboard: element.TextInput.Keyboard = .text,
    size: Look.Size = .md,
    disabled: bool = false,
    on_change: ?Handler(element.ChangeEvent) = null,
    on_submit: ?Handler(element.SubmitEvent) = null,
    /// Focus and key events of the input.
    on_focus: ?Handler(element.FocusEvent) = null,
    on_blur: ?Handler(element.FocusEvent) = null,
    on_key_down: ?Handler(element.KeyEvent) = null,
    /// The focus key of the input. Generated if not set.
    focus: Element.Key = .none,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// What its handlers need, in the frame's arena.
const Field = struct {
    field: *text.Field,
    input: Element.Key,
    on_change: ?Handler(element.ChangeEvent),
    on_blur: ?Handler(element.FocusEvent),
    on_press: ?Handler(element.MouseEvent),
    watch: *form_mod.Watch,
    form: ?*form_mod.Form,

    fn focusInput(self: *const Field, cx: *EventCx, e: *element.MouseEvent) void {
        // A press in the box but off the input puts the caret in it, as a label does.
        e.stop();
        cx.focus(self.input);
    }

    fn press(self: *const Field, cx: *EventCx, e: *element.MouseEvent) void {
        // A button of the app's in the box keeps the focus the press gave it.
        if (cx.window) |w| if (w.input.focusBeside(&w.frame, self.input)) return e.stop();
        self.focusInput(cx, e);
        if (self.on_press) |h| h.call(e);
    }

    fn blurred(self: *const Field, cx: *EventCx, e: *element.FocusEvent) void {
        if (self.watch.changed) cx.notify();
        self.watch.leave(self.form);
        if (self.on_blur) |h| h.call(e);
    }

    fn submitted(self: *const Field, cx: *EventCx) void {
        if (self.form) |f| f.send(cx);
    }

    fn clear(self: *const Field, cx: *EventCx, e: *element.MouseEvent) void {
        e.stop();
        self.field.set(cx.app.gpa, "") catch return;
        cx.focus(self.input);
        cx.notify();
        self.watch.changed = true;
        if (self.on_change) |h| {
            var c: element.ChangeEvent = .{ .text = "" };
            h.call(&c);
        }
    }

    fn changed(self: *const Field, cx: *EventCx, e: *element.ChangeEvent) void {
        self.watch.changed = true;
        // The clear button comes and goes with the text.
        cx.notify();
        if (self.on_change) |h| h.call(e);
    }
};

/// When to say what is wrong.
const Kept = struct { watch: form_mod.Watch = .{} };

/// A focus key for an input that was given none, by the state kept for it.
pub fn inputKey(kept: *const anyopaque) Element.Key {
    return @fromBackingInt(std.hash.Wyhash.hash(0x6b69742d666c64, std.mem.asBytes(&@intFromPtr(kept))) & ~@as(u64, 1) | 2);
}

pub fn textField(cx: *RenderCx, opts: Options, field: *text.Field) *Element {
    return build(cx, opts, field, .{});
}

/// What a control made of a text field adds to it.
pub const Extra = struct {
    /// Its role and state, in place of a text field's; the label and description are the field's.
    a11y: element.A11y = .{ .role = .text_input },
    /// In the box before the input, which goes in it when it is a row of chips.
    around: ?*Element = null,
    /// In the top layer, beside the box.
    popup: ?*Element = null,
    box: ?*const style.Style = null,
    /// A press in the box, once focus is on the input.
    on_press: ?Handler(element.MouseEvent) = null,
};

pub fn build(cx: *RenderCx, opts: Options, field: *text.Field, extra: Extra) *Element {
    const l = kit.look(cx);
    const kept = cx.state(Kept, opts.key);
    const input_key = if (opts.focus != .none) opts.focus else inputKey(kept);
    const f = cx.build.arena.create(Field) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
    f.* = .{ .field = field, .input = input_key, .on_change = opts.on_change, .on_blur = opts.on_blur, .on_press = extra.on_press, .watch = &kept.watch, .form = opts.form };
    const problem = opts.error_text orelse form_mod.textProblem(cx, &kept.watch, opts.form, field.text(), opts.rules, opts.check);
    const required = for (opts.rules) |r| {
        if (r.is == .required) break true;
    } else false;

    const size = switch (opts.size) {
        inline else => |z| &@field(l.field_size, @tagName(z)),
    };
    const invalid = problem != null;
    var box_parts: [5]*const style.Style = .{ &l.field_box, size, undefined, undefined, undefined };
    var parts: usize = 2;
    for ([_]?*const style.Style{ if (opts.multiline) &l.field_box_area else null, extra.box, if (invalid) &l.field_invalid else null }) |c| if (c) |x| {
        box_parts[parts] = x;
        parts += 1;
    };
    var a11y = extra.a11y;
    if (opts.multiline) a11y.role = .multiline_text_input;
    a11y.label = opts.label orelse if (opts.placeholder.len > 0) opts.placeholder else null;
    a11y.description = problem orelse opts.description;
    a11y.required = required;
    a11y.invalid = invalid;
    const input_opts: ui.Options = .{
        .focus = input_key,
        .class = &.{&l.field_input},
        .placeholder = opts.placeholder,
        .disabled = opts.disabled,
        .a11y = a11y,
        .on_change = .on(cx, f, Field.changed, .{}),
        .on_submit = opts.on_submit orelse if (opts.form != null) .on(cx, f, Field.submitted, .{}) else null,
        .on_focus = opts.on_focus,
        .on_blur = .on(cx, f, Field.blurred, .{}),
        .on_key_down = opts.on_key_down,
        .secret = opts.secret,
        .keyboard = opts.keyboard,
    };
    const input = if (opts.multiline) ui.textArea(cx, input_opts, field) else ui.input(cx, input_opts, field);
    form_mod.addText(cx, opts.form, input, field, opts.rules, opts.check);
    const box = ui.div(cx, .{
        .class = box_parts[0..parts],
        .disabled = opts.disabled,
        .a11y = .{ .input_box = true },
        .on_mouse_down = .on(cx, f, Field.press, .{}),
    }).children(.{
        if (opts.icon) |icon| ui.icon(cx, .{}, icon, 16) else null,
        if (extra.around) |a| a.child(input) else input,
        if (opts.clearable and field.text().len > 0 and !opts.disabled) kit.button(cx, .{
            .icon = l.close_icon,
            .label = "Clear",
            .variant = .ghost,
            .size = .sm,
            .class = &.{&l.field_clear},
            .on_click = .on(cx, f, Field.clear, .{}),
        }) else null,
        opts.end,
        extra.popup,
    });

    const under = problem orelse opts.description;
    return ui.div(cx, .{
        .key = opts.key,
        .class = kit.state.classes(cx, &.{&l.field}, opts.class),
        .style = opts.style,
    }).children(.{
        if (opts.label) |label| ui.div(cx, .{ .class = &.{&l.field_label}, .on_click = if (opts.disabled) null else .on(cx, f, Field.focusInput, .{}) }).children(.{
            ui.text(cx, .{}, label),
            if (required) ui.text(cx, .{ .class = &.{&l.forms.required} }, "*") else null,
        }) else null,
        box,
        if (under) |s| form_mod.message(cx, s, invalid) else null,
    });
}
