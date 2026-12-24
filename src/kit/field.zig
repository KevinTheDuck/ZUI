//! A text field: a label, a box with the input and what goes beside it (an icon, a clear
//! button, the app's own), and a description or an error under it. The input's text lives in
//! the app's `TextField`, as `ui.input`'s does.
//!
//!   kit.textField(cx, .{ .label = "Email", .placeholder = "you@example.com", .@"error" = self.email_error }, &self.email)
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
    /// Shown above it, and the input's accessible name. Copied.
    label: ?[]const u8 = null,
    placeholder: []const u8 = "",
    /// Shown under it, and the input's accessible description. Copied.
    description: ?[]const u8 = null,
    /// What is wrong with the text: shown under it in place of the description, and the box
    /// marked. Copied.
    @"error": ?[]const u8 = null,
    /// What the text must be: `&.{ .required, .email, .atLeast(8) }`. What it breaks is shown
    /// once the user has left the field after a change, or tried to submit its form.
    rules: []const form_mod.Rule = &.{},
    /// What else is wrong with it, as the app finds: said as `rules` are, after them.
    check: ?[]const u8 = null,
    /// Does not submit while something is wrong; Enter in the field submits it.
    form: ?*form_mod.Form = null,
    /// A 16-unit icon at its start.
    icon: ?*const scene.Icon = null,
    /// A button that clears it, while it has text.
    clearable: bool = false,
    /// What goes at its end, inside the box: a unit, a button.
    end: ?*Element = null,
    /// Lines that wrap and grow, as `ui.textArea`; the primary modifier with Enter submits.
    multiline: bool = false,
    /// Shows dots for its characters, as a password field, and keeps them out of the
    /// clipboard.
    secret: bool = false,
    size: Look.Size = .md,
    disabled: bool = false,
    on_change: ?Handler(element.ChangeEvent) = null,
    on_submit: ?Handler(element.SubmitEvent) = null,
    /// The input's: as it takes and loses focus, and the keys pressed in it.
    on_focus: ?Handler(element.FocusEvent) = null,
    on_blur: ?Handler(element.FocusEvent) = null,
    on_key_down: ?Handler(element.KeyEvent) = null,
    /// The input's focus key; one is made when none is given.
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

/// When to say what is wrong, and a focus key for an input that was given none.
const Kept = struct {
    watch: form_mod.Watch = .{},

    fn input(self: *const Kept) Element.Key {
        return @fromBackingInt(std.hash.Wyhash.hash(0x6b69742d666c64, std.mem.asBytes(&@intFromPtr(self))) & ~@as(u64, 1) | 2);
    }
};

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
    const input_key = if (opts.focus != .none) opts.focus else kept.input();
    const f = cx.build.arena.create(Field) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
    f.* = .{ .field = field, .input = input_key, .on_change = opts.on_change, .on_blur = opts.on_blur, .on_press = extra.on_press, .watch = &kept.watch, .form = opts.form };
    const problem = opts.@"error" orelse form_mod.textProblem(cx, &kept.watch, opts.form, field.text(), opts.rules, opts.check);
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
    };
    const input = if (opts.multiline) ui.textArea(cx, input_opts, field) else ui.input(cx, input_opts, field);
    form_mod.addText(cx, opts.form, input, field, opts.rules, opts.check);
    const box = ui.div(cx, .{
        .class = box_parts[0..parts],
        .disabled = opts.disabled,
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
