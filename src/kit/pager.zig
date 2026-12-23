//! A pager: previous, the page numbers with gaps where there are many, and next. The page is
//! the kit's convention (`bind`, `signal`, or `value` with `on_change`), and counts from 1.
//!
//!   kit.pager(cx, .{ .pages = 12, .bind = &self.page })

const std = @import("std");
const reactive = @import("reactive");
const style = @import("style");
const element = @import("element");
const App = @import("app").App;
const Look = @import("Look.zig");
const kit = @import("root.zig");
const state = @import("state.zig");
const icons = @import("icons.zig");

const ui = element.ui;
const Element = element.Element;
const RenderCx = App.RenderCx;

pub const Options = struct {
    pages: usize,
    value: ?usize = null,
    bind: ?*usize = null,
    signal: ?*reactive.Signal(usize) = null,
    on_change: ?element.Handler(state.Change(usize)) = null,
    /// Its accessible name. Copied.
    label: []const u8 = "Pages",
    size: Look.Size = .sm,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// The page numbers to show, 0 for a gap: all of them up to 7 pages, else the first, the last
/// and the current one with its neighbors.
pub fn pageNumbers(buf: *[7]usize, page: usize, pages: usize) []const usize {
    if (pages <= buf.len) {
        for (0..pages) |i| buf[i] = i + 1;
        return buf[0..pages];
    }
    var n: usize = 0;
    var last: usize = 0;
    for ([_]usize{ 1, page -| 1, page, page +| 1, pages }) |x| {
        if (x <= last or x > pages) continue;
        if (last != 0 and x - last > 1) {
            buf[n] = 0;
            n += 1;
        }
        buf[n] = x;
        n += 1;
        last = x;
    }
    return buf[0..n];
}

/// Null when there is one page or none.
pub fn pager(cx: *RenderCx, opts: Options) ?*Element {
    if (opts.pages <= 1) return null;
    const s = state.State(usize).of(opts);
    const page = std.math.clamp(s.get(cx) orelse 1, 1, opts.pages);
    const row = ui.div(cx, .{
        .key = opts.key,
        .class = state.classes(cx, &.{&pager_row}, opts.class),
        .style = opts.style,
        .a11y = .{ .role = .group, .label = opts.label },
    });
    row.add(kit.button(cx, .{
        .key = .of("previous"),
        .icon = &icons.chevron_left,
        .label = "Previous page",
        .variant = .ghost,
        .size = opts.size,
        .disabled = page <= 1,
        .on_click = s.setTo(cx, page -| 1),
    }));
    var buf: [7]usize = undefined;
    for (pageNumbers(&buf, page, opts.pages), 0..) |n, i| {
        if (n == 0) {
            row.add(ui.text(cx, .{ .key = .of(i) }, "\u{2026}"));
            continue;
        }
        row.add(kit.button(cx, .{
            .key = .of(i),
            .text = ui.fmt(cx, "{d}", .{n}),
            .label = ui.fmt(cx, "Page {d}", .{n}),
            .variant = if (n == page) .primary else .ghost,
            .pressed = n == page,
            .size = opts.size,
            .on_click = s.setTo(cx, n),
        }));
    }
    row.add(kit.button(cx, .{
        .key = .of("next"),
        .icon = &icons.chevron_right,
        .label = "Next page",
        .variant = .ghost,
        .size = opts.size,
        .disabled = page >= opts.pages,
        .on_click = s.setTo(cx, page + 1),
    }));
    return row;
}

const pager_row: style.Style = .{ .display = .flex, .align_items = .center, .column_gap = .px(4) };

test "page numbers gap past seven pages" {
    var buf: [7]usize = undefined;
    const expect = std.testing.expectEqualSlices;
    try expect(usize, &.{ 1, 2, 3 }, pageNumbers(&buf, 2, 3));
    try expect(usize, &.{ 1, 0, 4, 5, 6, 0, 10 }, pageNumbers(&buf, 5, 10));
    try expect(usize, &.{ 1, 2, 0, 10 }, pageNumbers(&buf, 1, 10));
    try expect(usize, &.{ 1, 0, 9, 10 }, pageNumbers(&buf, 10, 10));
}
