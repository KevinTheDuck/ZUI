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

    fn focusInput(self: *const Field, cx: *EventCx, e: *element.MouseEvent) void {
        // A press in the box but off the input puts the caret in it, as a label does.
        e.stop();
        cx.focus(self.input);
    }

    fn press(self: *const Field, cx: *EventCx, e: *element.MouseEvent) void {
        // A button of the app's in the box keeps the focus the press gave it.
        if (cx.window) |w| if (w.input.focusBeside(&w.frame, self.input)) return e.stop();
        self.focusInput(cx, e);
    }

    fn clear(self: *const Field, cx: *EventCx, e: *element.MouseEvent) void {
        e.stop();
        self.field.set(cx.app.gpa, "") catch return;
        cx.focus(self.input);
        cx.notify();
        if (self.on_change) |h| {
            var c: element.ChangeEvent = .{ .text = "" };
            h.call(&c);
        }
    }

    fn changed(self: *const Field, cx: *EventCx, e: *element.ChangeEvent) void {
        // The clear button comes and goes with the text.
        cx.notify();
        if (self.on_change) |h| h.call(e);
    }
};

/// A focus key for an input that was given none, kept with `cx.state`.
const Keys = struct {
    _: u8 = 0,

    fn input(self: *const Keys) Element.Key {
        return @fromBackingInt(std.hash.Wyhash.hash(0x6b69742d666c64, std.mem.asBytes(&@intFromPtr(self))) & ~@as(u64, 1) | 2);
    }
};

pub fn textField(cx: *RenderCx, opts: Options, field: *text.Field) *Element {
    const l = kit.look(cx);
    const input_key = if (opts.focus != .none) opts.focus else cx.state(Keys, opts.key).input();
    const f = cx.build.arena.create(Field) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
    f.* = .{ .field = field, .input = input_key, .on_change = opts.on_change };

    const size = switch (opts.size) {
        inline else => |z| &@field(l.field_size, @tagName(z)),
    };
    const invalid = opts.@"error" != null;
    const box_parts = [_]*const style.Style{ &l.field_box, size, &l.field_box_area, &l.field_invalid };
    const box_classes: []const *const style.Style = switch (@as(u2, @intFromBool(opts.multiline)) << 1 | @intFromBool(invalid)) {
        0 => box_parts[0..2],
        1 => &.{ box_parts[0], box_parts[1], box_parts[3] },
        2 => box_parts[0..3],
        3 => &box_parts,
    };
    const input_opts: ui.Options = .{
        .focus = input_key,
        .class = &.{&l.field_input},
        .placeholder = opts.placeholder,
        .disabled = opts.disabled,
        .a11y = .{
            .role = if (opts.multiline) .multiline_text_input else .text_input,
            .label = opts.label orelse if (opts.placeholder.len > 0) opts.placeholder else null,
            .description = opts.@"error" orelse opts.description,
        },
        .on_change = .on(cx, f, Field.changed, .{}),
        .on_submit = opts.on_submit,
        .on_focus = opts.on_focus,
        .on_blur = opts.on_blur,
        .on_key_down = opts.on_key_down,
        .secret = opts.secret,
    };
    const box = ui.div(cx, .{
        .class = box_classes,
        .disabled = opts.disabled,
        .on_mouse_down = .on(cx, f, Field.press, .{}),
    }).children(.{
        if (opts.icon) |icon| ui.icon(cx, .{}, icon, 16) else null,
        if (opts.multiline) ui.textArea(cx, input_opts, field) else ui.input(cx, input_opts, field),
        if (opts.clearable and field.text().len > 0 and !opts.disabled) kit.button(cx, .{
            .icon = l.close_icon,
            .label = "Clear",
            .variant = .ghost,
            .size = .sm,
            .class = &.{&l.field_clear},
            .on_click = .on(cx, f, Field.clear, .{}),
        }) else null,
        opts.end,
    });

    const under = opts.@"error" orelse opts.description;
    return ui.div(cx, .{
        .key = opts.key,
        .class = kit.state.classes(cx, &.{&l.field}, opts.class),
        .style = opts.style,
    }).children(.{
        if (opts.label) |label| ui.div(cx, .{ .class = &.{&l.field_label}, .on_click = if (opts.disabled) null else .on(cx, f, Field.focusInput, .{}) }).child(label) else null,
        box,
        if (under) |s| ui.div(cx, .{
            .class = &.{if (invalid) &l.field_error else &l.field_description},
            .a11y = if (invalid) .{ .role = .status, .live = .polite } else null,
        }).child(s) else null,
    });
}
