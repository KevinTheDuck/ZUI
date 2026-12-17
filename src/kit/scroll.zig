//! A scroll view: content that scrolls inside a box, with thin bars over it that show while it
//! scrolls or the pointer moves on it and fade when idle, as macOS and GTK draw theirs. It
//! can stay at the end while the content grows, as a log or a chat does, and the app can
//! read where it is or move it from code through its own `Scroll`.
//!
//!   kit.scrollView(cx, .{ .style = .{ .height = .px(300) } }, rows)
//!   kit.scrollView(cx, .{ .scroll = &self.log_scroll, .stick_to_end = true }, lines)

const std = @import("std");
const style = @import("style");
const element = @import("element");
const App = @import("app").App;
const kit = @import("root.zig");
const state = @import("state.zig");

const ui = element.ui;
const Element = element.Element;
const RenderCx = App.RenderCx;

pub const Scroll = element.Scroll;

pub const Axis = enum { vertical, horizontal, both };

pub const Bars = enum {
    /// Over the content, showing while it scrolls or the pointer moves on it.
    auto,
    /// Over the content, always showing where there is more to scroll to.
    always,
    /// None; it still scrolls by wheel, keys and code.
    none,
};

pub const Options = struct {
    axis: Axis = .vertical,
    bars: Bars = .auto,
    /// Where it is scrolled to, for the app to read or move (`to`, `animateTo`, then
    /// `cx.notify()`); the view keeps its own when null.
    scroll: ?*Scroll = null,
    /// Once scrolled to the end, it stays there as the content grows. It starts there.
    stick_to_end: bool = false,
    on_scroll: ?element.Handler(element.ScrollEvent) = null,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// Lays `content`, one element or a tuple of them, in a column (a row when it scrolls only
/// across) that scrolls inside the view.
pub fn scrollView(cx: *RenderCx, opts: Options, content: anytype) *Element {
    const l = kit.look(cx);
    const s = opts.scroll orelse cx.state(Scroll, opts.key);
    s.stick_end = opts.stick_to_end;
    const view = ui.div(cx, .{
        .key = opts.key,
        .scroll = s,
        .class = state.classes(cx, &.{
            &l.scroll_view,
            switch (opts.axis) {
                .vertical => &l.scroll_vertical,
                .horizontal => &l.scroll_horizontal,
                .both => &l.scroll_both,
            },
            switch (opts.bars) {
                .auto => &l.scroll_bars_auto,
                .always => &l.scroll_bars_always,
                .none => &l.scroll_bars_none,
            },
        }, opts.class),
        .style = opts.style,
        .on_scroll = opts.on_scroll,
    });
    if (@TypeOf(content) == *Element) _ = view.child(content) else _ = view.children(content);
    return view;
}
