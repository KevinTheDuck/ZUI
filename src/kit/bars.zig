//! A toolbar and breadcrumb navigation.
//!
//!   kit.toolbar(cx, .{ .label = "Text" }, .{
//!       kit.button(cx, .{ .icon = &bold, .label = "Bold", .variant = .ghost, .pressed = self.bold, .on_click = ... }),
//!       kit.toolbarSeparator(cx),
//!       kit.button(cx, .{ .icon = &link, .label = "Link", .variant = .ghost, .on_click = ... }),
//!   })
//!   kit.breadcrumbs(cx, .{ .items = &.{ .{ .text = "Home", .on_click = ... }, .{ .text = "Music" } } })

const std = @import("std");
const style = @import("style");
const scene = @import("scene");
const element = @import("element");
const App = @import("app").App;
const kit = @import("root.zig");
const classes = @import("state.zig").classes;

const ui = element.ui;
const Element = element.Element;
const Handler = element.Handler;
const RenderCx = App.RenderCx;

pub const ToolbarOptions = struct {
    /// The accessible name. Copied.
    label: ?[]const u8 = null,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// A row of buttons. It is a single tab stop, and arrow keys move between the buttons.
pub fn toolbar(cx: *RenderCx, opts: ToolbarOptions, content: anytype) *Element {
    return ui.div(cx, .{
        .key = opts.key,
        .class = classes(cx, &.{&kit.look(cx).structure.toolbar}, opts.class),
        .style = opts.style,
        .a11y = .{ .role = .toolbar, .label = opts.label },
    }).children(content);
}

pub fn toolbarSeparator(cx: *RenderCx) *Element {
    return ui.div(cx, .{ .class = &.{&kit.look(cx).structure.toolbar_separator}, .a11y = .{ .role = .separator } });
}

pub const Crumb = struct {
    text: []const u8,
    icon: ?*const scene.Icon = null,
    on_click: ?Handler(element.MouseEvent) = null,
    /// A drop handler, for example to move files to this folder.
    drop: ?element.dragging.DropHandler = null,
};

pub const BreadcrumbsOptions = struct {
    /// The path from the root to the current location, which is the last item.
    items: []const Crumb,
    /// The maximum number of items to display. Items in the middle are moved to a menu.
    max: usize = 5,
    /// The accessible name. Copied.
    label: []const u8 = "Path",
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

pub fn breadcrumbs(cx: *RenderCx, opts: BreadcrumbsOptions) *Element {
    const l = &kit.look(cx).structure;
    const row = ui.div(cx, .{
        .key = opts.key,
        .class = classes(cx, &.{&l.breadcrumbs}, opts.class),
        .style = opts.style,
        .a11y = .{ .role = .list, .label = opts.label },
    });
    const n = opts.items.len;
    // The first and as many of the last as fit, with the menu in the place of one.
    const hidden = if (n > opts.max) n - @max(opts.max, 3) + 1 else 0;
    for (opts.items, 0..) |c, i| {
        if (i >= 1 and i < 1 + hidden) {
            if (i == 1) _ = row.children(.{ separator(cx), more(cx, opts.items[1..][0..hidden]) });
            continue;
        }
        if (i > 0) row.add(separator(cx));
        const last = i + 1 == n;
        row.add(ui.div(cx, .{
            .key = .of(i),
            .class = if (last) &.{ &l.crumb, &l.crumb_current } else &.{&l.crumb},
            .a11y = .{ .role = if (last) .list_item else .link, .label = c.text },
            .on_click = c.on_click,
            .drops = if (c.drop) |d| &.{d} else &.{},
        }).children(.{
            if (c.icon) |icon| ui.icon(cx, .{}, icon, 16) else null,
            c.text,
        }));
    }
    return row;
}

fn separator(cx: *RenderCx) *Element {
    const all = kit.look(cx);
    return ui.icon(cx, .{ .class = &.{&all.structure.crumb_separator} }, all.right_icon, 14);
}

fn more(cx: *RenderCx, items: []const Crumb) *Element {
    const menu = cx.build.arena.alloc(kit.MenuItem, items.len) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
    for (menu, items) |*m, c| m.* = .{ .text = c.text, .icon = c.icon, .on_click = c.on_click };
    return kit.menuButton(cx, .{ .button = .{ .key = .of("more"), .text = "…", .label = "More", .variant = .ghost, .size = .sm }, .items = menu });
}
