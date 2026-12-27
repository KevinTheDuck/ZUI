//! A toolbar, breadcrumb navigation, and the title bar of a window that draws its own.
//!
//!   kit.toolbar(cx, .{ .label = "Text" }, .{
//!       kit.button(cx, .{ .icon = &bold, .label = "Bold", .variant = .ghost, .pressed = self.bold, .on_click = ... }),
//!       kit.toolbarSeparator(cx),
//!       kit.button(cx, .{ .icon = &link, .label = "Link", .variant = .ghost, .on_click = ... }),
//!   })
//!   kit.breadcrumbs(cx, .{ .items = &.{ .{ .text = "Home", .on_click = ... }, .{ .text = "Music" } } })
//!   kit.titleBar(cx, .{}, .{ "My app", ui.spacer(cx), kit.button(cx, .{ .icon = &gear, .label = "Settings", .variant = .ghost, .on_click = ... }) })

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

pub const TitleBarOptions = struct {
    /// Whether to add the window buttons at the end.
    buttons: bool = true,
    key: Element.Key = .none,
    class: []const *const style.Style = &.{},
    style: ?style.Style = null,
};

/// The title bar of a window opened with `.decorated = false`. Dragging it moves the window, except
/// from the controls in it.
pub fn titleBar(cx: *RenderCx, opts: TitleBarOptions, content: anytype) *Element {
    return ui.div(cx, .{
        .key = opts.key,
        .window_region = .drag,
        .class = classes(cx, &.{&kit.look(cx).structure.title_bar}, opts.class),
        .style = opts.style,
    }).children(content).child(if (opts.buttons) windowButtons(cx) else null);
}

/// The minimize, maximize and close buttons of the window. Leaves out those that have no effect,
/// such as all three in a browser.
pub fn windowButtons(cx: *RenderCx) *Element {
    const l = &kit.look(cx).structure;
    const can = cx.windowActions();
    const Do = struct {
        fn minimize(_: *App, ev: *App.EventCx) void {
            ev.minimizeWindow();
        }
        fn maximize(_: *App, ev: *App.EventCx) void {
            ev.toggleMaximize();
        }
        fn close(_: *App, ev: *App.EventCx) void {
            ev.closeWindow();
        }
    };
    const most = cx.isMaximized();
    return ui.div(cx, .{ .class = &.{&l.window_buttons} }).children(.{
        if (can.minimize) windowButton(cx, "Minimize", &kit.icons.window_minimize, &.{&l.window_button}, Do.minimize) else null,
        if (can.maximize) windowButton(cx, if (most) "Restore" else "Maximize", if (most) &kit.icons.window_restore else &kit.icons.window_maximize, &.{&l.window_button}, Do.maximize) else null,
        if (can.close) windowButton(cx, "Close", &kit.icons.close, &.{ &l.window_button, &l.window_button_close }, Do.close) else null,
    });
}

/// Not a stop of Tab, as those of the system are not: it has keys of its own for them.
fn windowButton(cx: *RenderCx, label: []const u8, icon: *const scene.Icon, class: []const *const style.Style, comptime click: anytype) *Element {
    return ui.div(cx, .{
        .class = class,
        .a11y = .{ .role = .button, .label = label, .focusable = false },
        .on_click = .on0(cx, cx.app, click),
    }).child(ui.icon(cx, .{}, icon, .px(16)));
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
            if (c.icon) |icon| ui.icon(cx, .{}, icon, .px(16)) else null,
            c.text,
        }));
    }
    return row;
}

fn separator(cx: *RenderCx) *Element {
    const all = kit.look(cx);
    return ui.icon(cx, .{ .class = &.{&all.structure.crumb_separator} }, all.right_icon, .px(14));
}

fn more(cx: *RenderCx, items: []const Crumb) *Element {
    const menu = cx.build.arena.alloc(kit.MenuItem, items.len) catch {
        cx.build.failed = true;
        return @constCast(ui.none);
    };
    for (menu, items) |*m, c| m.* = .{ .text = c.text, .icon = c.icon, .on_click = c.on_click };
    return kit.menuButton(cx, .{ .button = .{ .key = .of("more"), .text = "…", .label = "More", .variant = .ghost, .size = .sm }, .items = menu });
}

test "a title bar moves its window, but not by the buttons, which act on the window" {
    const testing = std.testing;
    const Headless = @import("app").Headless;
    const Titled = struct {
        pub fn render(_: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{}).child(titleBar(cx, .{}, .{ "Notes", ui.spacer(cx), kit.button(cx, .{ .text = "Share", .on_click = .on0(cx, cx.app, share) }) }));
        }
        fn share(_: *App) void {}
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    var h: Headless = .init(app, try app.view(Titled, .{}), .{ 500, 200 });
    defer h.deinit();
    try h.settle();
    const f = &h.window.frame;
    try testing.expect(f.windowRegion(20, 20) == .drag);
    try testing.expect(f.windowRegion(250, 20) == .drag);
    if (@import("builtin").target.cpu.arch.isWasm()) {
        for ([_][]const u8{ "Minimize", "Maximize", "Close" }) |name| try testing.expectError(error.NotThere, h.clickOn(.button, name));
        return testing.expect(f.windowRegion(499, 20) == .drag);
    }
    // Up to the corner, as the system's.
    for ([_]f32{ 499, 450, 400 }) |x| try testing.expect(f.windowRegion(x, 1) == .none);
    try testing.expect(f.windowRegion(500 - 3 * 44 - 20, 20) == .none);
    inline for (.{ .{ "Minimize", .minimize }, .{ "Maximize", .toggle_maximize }, .{ "Close", .close } }) |b| {
        try h.clickOn(.button, b[0]);
        try testing.expect(h.window.pending.window_action.? == b[1]);
    }
    h.window.setMaximized(true);
    try h.settle();
    try h.clickOn(.button, "Restore");
}
