//! A button: text, an icon, or both, in a variant and a size. With only an icon it is square
//! and needs `label`, its accessible name. With `pressed` it is a toggle button.

const std = @import("std");
const scene = @import("scene");
const style = @import("style");
const element = @import("element");
const App = @import("app").App;
const Look = @import("Look.zig");
const kit = @import("root.zig");
const state = @import("state.zig");

const ui = element.ui;
const Element = element.Element;
const RenderCx = App.RenderCx;

pub const Options = struct {
    text: []const u8 = "",
    icon: ?*const scene.Icon = null,
    /// The accessible name, when `text` does not give one (an icon-only button). Copied.
    label: ?[]const u8 = null,
    variant: Look.Variant = .secondary,
    size: Look.Size = .md,
    /// Makes it a toggle button, pressed or not.
    pressed: ?bool = null,
    /// Whether what it opens (a menu, a disclosure) is open.
    expanded: ?bool = null,
    on_key_down: ?element.Handler(element.KeyEvent) = null,
    disabled: bool = false,
    on_click: ?element.Handler(element.MouseEvent) = null,
    key: Element.Key = .none,
    focus: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

pub fn button(cx: *RenderCx, opts: Options) *Element {
    const l = kit.look(cx);
    const icon_only = opts.text.len == 0 and opts.icon != null;
    const parts = [_]*const style.Style{
        &l.button,
        switch (opts.variant) {
            inline else => |v| &@field(l.variant, @tagName(v)),
        },
        switch (opts.size) {
            inline else => |s| &@field(l.size, @tagName(s)),
        },
        if (icon_only) switch (opts.size) {
            inline else => |s| &@field(l.icon_size, @tagName(s)),
        } else &none,
    };
    const b = ui.button(cx, .{
        .key = opts.key,
        .focus = opts.focus,
        .class = state.classes(cx, &parts, opts.class),
        .style = opts.style,
        .disabled = opts.disabled,
        .selected = opts.pressed orelse false,
        .a11y = .{ .role = .button, .label = opts.label, .toggled = if (opts.pressed) |p| (if (p) .on else .off) else null, .expanded = opts.expanded },
        .on_click = opts.on_click,
        .on_key_down = opts.on_key_down,
    });
    if (opts.icon) |i| b.add(ui.icon(cx, .{}, i, switch (opts.size) {
        .sm => 14,
        .md => 16,
        .lg => 18,
    }));
    if (opts.text.len > 0) b.add(ui.text(cx, .{}, opts.text));
    return b;
}

const none: style.Style = .{};
