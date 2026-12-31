//! Progress, badges, banners, disclosures, toolbars, breadcrumbs and sheets in windows.

const std = @import("std");
const app_mod = @import("app");
const element = @import("element");
const kit = @import("root.zig");

const App = app_mod.App;
const Headless = app_mod.Headless;
const ui = element.ui;
const testing = std.testing;

fn has(h: *Headless, needle: []const u8) !bool {
    const out = try h.dumpAlloc(testing.allocator);
    defer testing.allocator.free(out);
    return std.mem.indexOf(u8, out, needle) != null;
}

const Page = struct {
    done: ?f32 = 0.25,
    advanced: bool = false,
    shown: bool = true,
    sheet: ?kit.Look.Structure.Side = null,
    went: ?usize = null,
    pressed: u32 = 0,

    fn hide(self: *Page, cx: *App.EventCx) void {
        self.shown = false;
        cx.notify();
    }
    fn go(self: *Page, i: usize) void {
        self.went = i;
    }
    fn press(self: *Page) void {
        self.pressed += 1;
    }
    fn close(self: *Page, cx: *App.EventCx) void {
        self.sheet = null;
        cx.notify();
    }

    pub fn render(self: *Page, cx: *App.RenderCx) *element.Element {
        var crumbs: [7]kit.Crumb = undefined;
        for (&crumbs, [_][]const u8{ "Home", "One", "Two", "Three", "Four", "Five", "Six" }, 0..) |*c, name, i| c.* = .{ .text = name, .on_click = .on(cx, self, go, .{i}) };
        return ui.div(cx, .{ .style = .{ .display = .flex, .flex_direction = .column, .gap = .px(8) } }).children(.{
            kit.progress(cx, .{ .value = self.done, .label = "Copying" }),
            kit.spinner(cx, .{}),
            kit.skeleton(cx, .{ .width = .px(80) }),
            kit.badge(cx, .{ .text = "9", .kind = .danger }),
            kit.badge(cx, .{ .label = "Unread", .kind = .info }),
            if (self.shown) kit.banner(cx, .{ .kind = .danger, .text = "Not saved", .description = "The disk is full.", .on_close = .on0(cx, self, hide) }) else null,
            kit.disclosure(cx, .{ .title = "Advanced", .bind = &self.advanced }, .{ "Ports", "Proxy" }),
            kit.disclosure(cx, .{ .title = "About" }, "Version 3"),
            kit.accordion(cx, .{ .one = true }, &.{
                .{ .title = "Shipping", .content = ui.div(cx, .{}).child("Two days"), .open = true },
                .{ .title = "Returns", .content = ui.div(cx, .{}).child("Thirty days") },
            }),
            kit.toolbar(cx, .{ .label = "Text" }, .{
                kit.button(cx, .{ .text = "Bold", .on_click = .on0(cx, self, press) }),
                kit.toolbarSeparator(cx),
                kit.button(cx, .{ .text = "Link", .on_click = .on0(cx, self, press) }),
            }),
            kit.breadcrumbs(cx, .{ .items = &crumbs, .max = 4 }),
            if (self.sheet) |s| kit.sheet(cx, .{ .side = s, .title = "Filters", .on_close = .on0(cx, self, close) }, "All of them") else null,
        });
    }
};

const Bench = struct {
    app: *App,
    view: App.View(Page),
    h: Headless,

    fn init(what: Page) !Bench {
        const app: *App = try .create(testing.allocator, .{});
        const v = try app.view(Page, what);
        var b: Bench = .{ .app = app, .view = v, .h = .init(app, v, .{ 500, 700 }) };
        try b.h.settle();
        return b;
    }
    fn deinit(b: *Bench) void {
        b.h.deinit();
        b.app.destroy();
    }
    fn page(b: *Bench) *Page {
        return b.view.get(b.app).?;
    }
    fn update(b: *Bench) !void {
        b.view.notify(b.app);
        try b.h.settle();
    }
    /// The middle of the box named `name`.
    fn at(b: *Bench, name: []const u8) [2]f32 {
        for (b.h.window.frame.hits.items) |x| if (x.el.a11y) |a| if (a.label) |l| if (std.mem.eql(u8, l, name))
            return .{ x.bounds.x + x.bounds.w / 2, x.bounds.y + x.bounds.h / 2 };
        return .{ -1, -1 };
    }
    fn click(b: *Bench, name: []const u8) !void {
        const p = b.at(name);
        try b.h.click(p[0], p[1]);
    }
};

test "progress tells how far, badges and banners what kind, and a banner closes" {
    var b: Bench = try .init(.{});
    defer b.deinit();
    try testing.expect(try has(&b.h, "progress_indicator \"Copying\" 25"));
    try testing.expect(try has(&b.h, "label \"Unread\""));
    try testing.expect(try has(&b.h, "[alert"));
    try b.click("Close");
    try testing.expect(!try has(&b.h, "The disk is full."));
    b.page().done = null;
    try b.update();
    // It runs on: the window keeps drawing.
    try testing.expect(b.h.window.needsFrame());
    b.page().done = std.math.nan(f32);
    try b.update();
}

test "disclosures open by a click or a key, and an accordion keeps one open" {
    var b: Bench = try .init(.{});
    defer b.deinit();
    try testing.expect(!try has(&b.h, "Ports"));
    try b.click("Advanced");
    try testing.expect(b.page().advanced and try has(&b.h, "Ports") and try has(&b.h, "Proxy"));
    try b.h.press("enter");
    try testing.expect(!b.page().advanced);
    try b.h.press("tab space");
    try testing.expect(try has(&b.h, "Version 3"));
    try testing.expect(try has(&b.h, "Two days") and !try has(&b.h, "Thirty days"));
    try b.click("Returns");
    try testing.expect(!try has(&b.h, "Two days") and try has(&b.h, "Thirty days"));
    try b.click("Returns");
    try testing.expect(!try has(&b.h, "Thirty days"));
}

test "a toolbar is one Tab stop, and breadcrumbs put the middle in a menu" {
    var b: Bench = try .init(.{});
    defer b.deinit();
    try b.click("Returns");
    try b.h.press("tab enter right enter");
    try testing.expectEqual(@as(u32, 2), b.page().pressed);
    try testing.expect(try has(&b.h, "Home") and try has(&b.h, "Six") and !try has(&b.h, "Three"));
    try b.click("Five");
    try testing.expectEqual(@as(?usize, 5), b.page().went);
    try b.click("More");
    try testing.expect(try has(&b.h, "Three"));
    try b.h.press("down enter");
    try testing.expectEqual(@as(?usize, 2), b.page().went);
}

test "a sheet lies along its edge, and Escape or a press beside it closes it" {
    var b: Bench = try .init(.{ .sheet = .right });
    defer b.deinit();
    try b.h.advance(300);
    var w = b.at("Filters");
    try testing.expectEqual([2]f32{ 500 - 180, 350 }, w);
    try b.h.press("escape");
    try testing.expectEqual(null, b.page().sheet);
    b.page().sheet = .top;
    try b.update();
    try b.h.advance(300);
    w = b.at("Filters");
    try testing.expect(w[0] == 250 and w[1] < 100);
    try b.h.click(250, 600);
    try testing.expectEqual(null, b.page().sheet);
}

test "the kit is light or dark as the app is, or as `use` has it" {
    const Themed = struct {
        look: ?*const kit.Look = null,

        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            self.look = kit.look(cx);
            return ui.div(cx, .{});
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Themed, .{});
    var h: Headless = .init(app, v, .{ 100, 100 });
    defer h.deinit();
    try h.settle();
    app.setSystemTheme(.light);
    try h.settle();
    try testing.expectEqual(&kit.Look.light, v.get(app).?.look.?);
    app.setScheme(.dark);
    try h.settle();
    try testing.expectEqual(&kit.Look.dark, v.get(app).?.look.?);
    // One look, whatever the system asks for; the window's background is its own too.
    kit.use(app, &kit.Look.light);
    try h.settle();
    try testing.expectEqual(&kit.Look.light, v.get(app).?.look.?);
    try testing.expect(app.shown.named.get(.background).eql8(.hex("#f7f7f8")));
}

test "a spinner in a column is no wider than its icon, and what a toast says is level with its button" {
    const Told = struct {
        look: *const kit.Look = undefined,

        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            self.look = kit.look(cx);
            return ui.col(cx, .{ .style = .{ .height = .pct(100) } }).children(.{ kit.spinner(cx, .{ .size = .px(20) }), kit.toaster(cx, .{}) });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Told, .{});
    var h: Headless = .init(app, v, .{ 400, 300 });
    defer h.deinit();
    kit.toast(app, .{ .text = "Saved", .kind = .success });
    try h.advance(1000);

    const look = v.get(app).?.look;
    const middle = struct {
        fn of(b: @import("scene").Bounds) f32 {
            return b.y + b.h / 2;
        }
    }.of;
    var close: ?f32 = null;
    var icon: ?f32 = null;
    var words: ?f32 = null;
    for (h.window.frame.hits.items) |x| {
        if (x.el.a11y) |a| if (a.label) |l| {
            if (std.mem.eql(u8, l, "Loading")) try testing.expectEqual([2]f32{ 20, 20 }, .{ x.bounds.w, x.bounds.h });
            if (std.mem.eql(u8, l, "Close")) close = middle(x.bounds);
        };
        for (x.el.class) |c| {
            if (c == &look.toast_icon.success) icon = middle(x.bounds);
            if (c == &look.toast_text) words = middle(x.bounds);
        }
    }
    try testing.expectApproxEqAbs(close.?, icon.?, 0.5);
    try testing.expectApproxEqAbs(close.?, words.?, 0.5);
}

test "a button shows what is at its end after its text" {
    const Inbox = struct {
        pub fn render(_: *@This(), cx: *App.RenderCx) *element.Element {
            return kit.button(cx, .{ .text = "Inbox", .end = kit.badge(cx, .{ .text = "12" }) });
        }
    };
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    var h: Headless = .init(app, try app.view(Inbox, .{}), .{ 300, 100 });
    defer h.deinit();
    try h.settle();
    const dump = try h.dumpAlloc(testing.allocator);
    defer testing.allocator.free(dump);
    const text = std.mem.find(u8, dump, "Inbox").?;
    try testing.expect(std.mem.findPos(u8, dump, text, "12") != null);
    try testing.expect((try h.access()).find(.button, "Inbox 12") != null);
}
