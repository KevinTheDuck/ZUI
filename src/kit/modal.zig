//! A modal dialog with a backdrop. While it is open, focus stays inside it and content behind it
//! does not scroll. Escape, a press on the backdrop and the close button call `on_close`. When the
//! dialog closes, focus returns to the element that had it before.
//!
//!   if (self.confirming) kit.modal(cx, .{ .title = "Delete 3 files?", .on_close = .on0(cx, self, cancel) }, .{
//!       "This cannot be undone.",
//!       kit.actions(cx, .{ kit.button(cx, .{ .text = "Cancel", ... }), kit.button(cx, .{ .text = "Delete", .variant = .danger, ... }) }),
//!   }) else null,

const std = @import("std");
const style = @import("style");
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
    /// The title. Used as the accessible name. Copied.
    title: []const u8 = "",
    /// Called to close the dialog. The app must stop rendering it.
    on_close: ?Handler(element.DismissEvent) = null,
    /// Creates an alert dialog, which requires a response. It has no close button and is not closed
    /// by a press on the backdrop. Escape calls `on_close`.
    alert: bool = false,
    /// Whether to display a close button. When null, it is displayed unless `alert` is true.
    close_button: ?bool = null,
    size: Look.Size = .md,
    /// The element to focus when the dialog opens. Defaults to the dialog.
    initial_focus: Element.Key = .none,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
    /// Overrides the style of the backdrop.
    backdrop: ?style.Style = null,
};

/// Focus for what is modal, kept with `cx.state`: it goes in as it first renders, and back
/// to where it was once the state is gone.
pub const Dialog = struct {
    opened: bool = false,
    /// What had focus before it opened.
    restore: Element.Key = .none,
    /// The press under way began on the backdrop and closed nothing over the dialog, so its
    /// click closes it: not one that closed a menu, or that dragged out of the dialog.
    outside: bool = false,

    pub fn pressIn(self: *Dialog, e: *element.MouseEvent) void {
        self.outside = false;
        e.stop();
    }

    pub fn pressOut(self: *Dialog, e: *element.MouseEvent) void {
        self.outside = !e.dismissed;
    }

    pub fn deinit(self: *Dialog, app: *App) void {
        if (!self.opened) return;
        if (app.active_window) |w| w.input.refocus(self.restore);
    }

    /// On its first render: notes what has focus and moves it to `to`. Whether it was.
    pub fn enter(self: *Dialog, cx: *RenderCx, to: Element.Key) bool {
        if (self.opened) return false;
        const w = cx.app.active_window orelse return false;
        self.opened = true;
        self.restore = w.input.focused;
        w.input.focus(to);
        return true;
    }

    fn key(self: *const Dialog) Element.Key {
        return @fromBackingInt(std.hash.Wyhash.hash(0x6b69742d646c67, std.mem.asBytes(&@intFromPtr(self))) & ~@as(u64, 1) | 2);
    }
};

const Close = struct {
    on_close: ?Handler(element.DismissEvent),
    dialog: *const Dialog,

    fn backdrop(self: *const Close, e: *element.MouseEvent) void {
        e.stop();
        if (!self.dialog.outside) return;
        var d: element.DismissEvent = .{ .reason = .outside_press };
        if (self.on_close) |h| h.call(&d);
    }

    fn button(self: *const Close, e: *element.MouseEvent) void {
        e.stop();
        var d: element.DismissEvent = .{ .reason = .escape };
        if (self.on_close) |h| h.call(&d);
    }
};

pub fn modal(cx: *RenderCx, opts: Options, content: anytype) *Element {
    const l = kit.look(cx);
    const parts = [_]*const style.Style{
        &l.dialog,
        switch (opts.size) {
            inline else => |z| &@field(l.dialog_size, @tagName(z)),
        },
    };
    return over(cx, opts, &parts, &.{&l.backdrop}, content);
}

pub const SheetOptions = struct {
    /// The edge of the window to which the sheet is attached.
    side: Look.Structure.Side = .right,
    title: []const u8 = "",
    on_close: ?Handler(element.DismissEvent) = null,
    /// The element to focus when the sheet opens. Defaults to the sheet.
    initial_focus: Element.Key = .none,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    /// Overrides the style of the sheet, such as its width or height.
    style: ?style.Style = null,
};

/// A modal dialog attached to an edge of the window. Behaves as `modal`.
pub fn sheet(cx: *RenderCx, opts: SheetOptions, content: anytype) *Element {
    const l = kit.look(cx);
    const s = &l.structure;
    const side, const behind = switch (opts.side) {
        inline else => |x| .{ &@field(s.sheet_side, @tagName(x)), &@field(s.sheet_backdrop, @tagName(x)) },
    };
    return over(cx, .{
        .title = opts.title,
        .on_close = opts.on_close,
        .initial_focus = opts.initial_focus,
        .key = opts.key,
        .class = opts.class,
        .style = opts.style,
    }, &.{ &l.dialog, &s.sheet, side }, &.{ &l.backdrop, behind }, content);
}

fn over(cx: *RenderCx, opts: Options, parts: []const *const style.Style, backdrop: []const *const style.Style, content: anytype) *Element {
    const l = kit.look(cx);
    const d = cx.state(Dialog, opts.key);
    const dialog_key = d.key();
    _ = d.enter(cx, if (opts.initial_focus != .none) opts.initial_focus else dialog_key);
    const close = cx.build.arena.create(Close) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
    close.* = .{ .on_close = opts.on_close, .dialog = d };
    const dialog = ui.div(cx, .{
        .focus = dialog_key,
        .class = kit.state.classes(cx, parts, opts.class),
        .style = opts.style,
        .a11y = .{ .role = if (opts.alert) .alert_dialog else .dialog, .label = if (opts.title.len > 0) opts.title else null, .modal = true },
        .on_click = .on0(cx, close, stop),
        .on_mouse_down = .on0(cx, d, Dialog.pressIn),
    });
    if (opts.title.len > 0) dialog.add(ui.div(cx, .{ .class = &.{&l.dialog_title}, .a11y = .{ .role = .heading, .level = 2 } }).child(opts.title));
    if (opts.close_button orelse !opts.alert) dialog.add(kit.button(cx, .{
        .icon = l.close_icon,
        .label = "Close",
        .variant = .ghost,
        .size = .sm,
        .class = &.{&l.dialog_close},
        .on_click = .on(cx, close, Close.button, .{}),
    }));
    _ = dialog.children(content);
    return ui.div(cx, .{
        .key = opts.key,
        .overlay = .{ .anchor = .window },
        .class = backdrop,
        .style = opts.backdrop,
        .on_click = if (opts.alert) .on0(cx, close, stop) else .on(cx, close, Close.backdrop, .{}),
        .on_mouse_down = .on0(cx, d, Dialog.pressOut),
        .on_dismiss = opts.on_close,
    }).child(dialog);
}

fn stop(_: *const Close, e: *element.MouseEvent) void {
    e.stop();
}

/// A row of buttons at the end of a dialog: `kit.actions(cx, .{ cancel, confirm })`.
pub fn actions(cx: *RenderCx, buttons: anytype) *Element {
    return ui.div(cx, .{ .class = &.{&kit.look(cx).actions} }).children(buttons);
}
