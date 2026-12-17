//! A modal dialog over a backdrop. While it shows, Tab keeps focus inside it and nothing behind
//! it scrolls; Escape, a press on the backdrop or its close button call `on_close`. Focus goes
//! into it as it opens and back to where it was once it is gone, however it closed.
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
    /// Shown at its top, and its accessible name. Copied.
    title: []const u8 = "",
    /// Called to close it: the app stops rendering it.
    on_close: ?Handler(element.DismissEvent) = null,
    /// An alert dialog asks for an answer: a press on the backdrop does not close it.
    alert: bool = false,
    /// A close button at its top corner.
    close_button: bool = true,
    size: Look.Size = .md,
    /// What takes focus as it opens; the dialog itself when none.
    initial_focus: Element.Key = .none,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// Focus for what is modal, kept with `cx.state`: it goes in as it first renders, and back
/// to where it was once the state is gone.
pub const Dialog = struct {
    opened: bool = false,
    /// What had focus before it opened.
    restore: Element.Key = .none,

    pub fn deinit(self: *Dialog, app: *App) void {
        if (!self.opened) return;
        if (app.active_window) |w| w.input.focus(self.restore);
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

    fn backdrop(self: *const Close, e: *element.MouseEvent) void {
        e.stop();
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
    const d = cx.state(Dialog, opts.key);
    const dialog_key = d.key();
    _ = d.enter(cx, if (opts.initial_focus != .none) opts.initial_focus else dialog_key);
    const close = cx.build.arena.create(Close) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
    close.* = .{ .on_close = opts.on_close };
    const parts = [_]*const style.Style{
        &l.dialog,
        switch (opts.size) {
            inline else => |z| &@field(l.dialog_size, @tagName(z)),
        },
    };
    const dialog = ui.div(cx, .{
        .focus = dialog_key,
        .class = kit.state.classes(cx, &parts, opts.class),
        .style = opts.style,
        .a11y = .{ .role = if (opts.alert) .alert_dialog else .dialog, .label = if (opts.title.len > 0) opts.title else null, .modal = true },
        .on_click = .on0(cx, close, stop),
    });
    if (opts.title.len > 0) dialog.add(ui.div(cx, .{ .class = &.{&l.dialog_title}, .a11y = .{ .role = .heading, .level = 2 } }).child(opts.title));
    if (opts.close_button) dialog.add(kit.button(cx, .{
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
        .class = &.{&l.backdrop},
        .on_click = if (opts.alert) .on0(cx, close, stop) else .on(cx, close, Close.backdrop, .{}),
        .on_dismiss = opts.on_close,
    }).child(dialog);
}

fn stop(_: *const Close, e: *element.MouseEvent) void {
    e.stop();
}

/// A row of buttons at a dialog's end: `kit.actions(cx, .{ cancel, confirm })`.
pub fn actions(cx: *RenderCx, buttons: anytype) *Element {
    return ui.div(cx, .{ .class = &.{&kit.look(cx).actions} }).children(buttons);
}
