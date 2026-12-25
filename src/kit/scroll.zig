//! A scroll container with overlay scrollbars that are hidden when idle. Use `scroll` to read or
//! change the position from code, and `stick_to_end` for logs and chats.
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
    /// Displayed above the content while scrolling or while the pointer moves over it.
    auto,
    /// Displayed above the content whenever it can be scrolled.
    always,
    /// Not displayed. The content can still be scrolled.
    none,
};

pub const Options = struct {
    axis: Axis = .vertical,
    bars: Bars = .auto,
    /// The scroll position, to read it or to change it with `to` or `animateTo`, followed by
    /// `cx.notify()`. Stored internally when null.
    scroll: ?*Scroll = null,
    /// Keeps the view scrolled to the end when content is added, unless the user scrolls away. The
    /// initial position is the end.
    stick_to_end: bool = false,
    on_scroll: ?element.Handler(element.ScrollEvent) = null,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// Creates a scroll view. `content` is an element or a tuple of elements, arranged in a column, or
/// in a row if `axis` is `.horizontal`.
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
    _ = view.children(content);
    return view;
}
