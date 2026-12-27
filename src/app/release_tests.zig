//! Views and boxes that leave, and what is released with them.

const std = @import("std");
const element = @import("element");
const input = @import("input");
const reactive = @import("reactive");
const style = @import("style");
const App = @import("App.zig");
const Headless = @import("Headless.zig");

const testing = std.testing;
const ui = element.ui;
const Element = element.Element;
const RenderCx = App.RenderCx;
const View = App.View;
const TimerId = App.TimerId;

pub const Toasts = struct {
    /// Which of three toasts show, one bit each.
    shown: reactive.Signal(u8) = .init(0b111),
    /// A page shown in a parent that swaps pages out, then in.
    page: reactive.Signal(u8) = .init(0),

    pub const fade = [_]style.Style.Keyframe{
        .{ .at = 0, .style = .{ .opacity = 1 } },
        .{ .at = 1, .style = .{ .opacity = 0 } },
    };
    pub const leave: style.Style = .{ .animation = &.{.{ .keyframes = &fade, .ms = 100, .ease = .{ .easing = .linear }, .fill = .both }} };
    pub const toast: style.Style = .{ .width = .px(50), .height = .px(20) };

    pub fn render(self: *Toasts, cx: *RenderCx) *Element {
        const list = ui.col(cx, .{ .key = .of("list") });
        const bits = self.shown.get(cx);
        for (0..3) |i| if (bits & (@as(u8, 1) << @intCast(i)) != 0) {
            list.add(ui.div(cx, .{ .key = .of(i), .class = &.{&toast}, .leave = &leave, .focus = .of(i) }));
        };
        const pages = ui.div(cx, .{ .key = .of("pages"), .presence = .out_in });
        pages.add(ui.div(cx, .{ .key = .of(self.page.get(cx)), .class = &.{&toast}, .leave = &leave }));
        return ui.div(cx, .{}).child(list).child(pages);
    }
};

fn boxesUnder(h: *Headless, key: []const u8) []const *Element {
    const root = h.window.frame.hits.items[0].el;
    var it = root.iterator();
    while (it.next()) |c| if (c.key == Element.Key.of(key)) {
        return if (c.shown) |s| s.* else &.{};
    };
    return &.{};
}

fn childCount(h: *Headless, key: []const u8) usize {
    const root = h.window.frame.hits.items[0].el;
    var it = root.iterator();
    while (it.next()) |c| if (c.key == Element.Key.of(key)) {
        var n: usize = 0;
        var ci = c.iterator();
        while (ci.next()) |_| n += 1;
        return n;
    };
    return 0;
}

test "a dropped box with a leave style stays until its animation ends, and takes no input" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Toasts, .{});
    const t = v.get(app).?;
    var h: Headless = .init(app, v, .{ 100, 200 });
    defer h.deinit();
    try h.settle();
    try testing.expectEqual(@as(usize, 3), childCount(&h, "list"));

    t.shown.set(app, 0b101);
    try h.settle();
    const kept = boxesUnder(&h, "list");
    try testing.expectEqual(@as(usize, 3), kept.len);
    try testing.expectEqual(@as(f32, 20), kept[1].bounds.y);
    try testing.expect(!kept[1].computed.pointer_events);
    try testing.expectEqual(Element.Key.none, kept[1].focusKey());
    try testing.expect(kept[0].computed.pointer_events);
    try testing.expect(h.window.needsFrame());

    // While it leaves and nothing else changes, only what moves is styled.
    const motion = h.window.frame.passes.get(.motion);
    try h.advance(50);
    try testing.expectEqual(@as(f32, 0.5), boxesUnder(&h, "list")[1].computed.opacity);
    try testing.expect(h.window.frame.passes.get(.motion) > motion);
    try h.advance(60);
    try testing.expectEqual(@as(usize, 2), childCount(&h, "list"));
    try testing.expectEqual(@as(usize, 0), boxesUnder(&h, "list").len);
    try testing.expect(!h.window.needsFrame());

    // Back while leaving: the leave stops, and the box is shown once.
    t.shown.set(app, 0b100);
    try h.settle();
    try testing.expectEqual(@as(usize, 2), childCount(&h, "list"));
    t.shown.set(app, 0b101);
    try h.settle();
    try testing.expectEqual(@as(usize, 2), childCount(&h, "list"));
    try testing.expectEqual(@as(usize, 0), boxesUnder(&h, "list").len);
    try h.advance(200);
    try testing.expectEqual(@as(usize, 2), childCount(&h, "list"));
}

/// A view that notes its `deinit`, in `Gone.count`.
const Gone = struct {
    app: *App,
    ms: ?i64 = null,
    ticks: u32 = 0,
    scroll: element.Scroll = .{},
    leave: ?*const style.Style = null,
    var count: u32 = 0;

    pub fn deinit(_: *Gone, _: *App) void {
        count += 1;
    }

    pub fn render(self: *Gone, cx: *RenderCx) *Element {
        return ui.div(cx, .{ .key = .of("gone"), .leave = self.leave, .scroll = &self.scroll, .style = .{ .width = .px(30), .height = .px(10), .overflow_y = .auto } })
            .child(ui.div(cx, .{ .style = .{ .height = .px(50) } }));
    }

    fn again(self: *Gone) void {
        self.ticks += 1;
        _ = self.app.after(self.ms.?, self, again) catch {};
    }
};

test "a mounted view leaves with the box it is in, or by itself, and is released once gone" {
    const Holder = struct {
        app: *App,
        open: reactive.Signal(bool) = .init(true),
        /// Whether the view itself has the leave style, or the box around it.
        own: bool,

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            const list = ui.div(cx, .{ .key = .of("list") });
            const root = ui.div(cx, .{}).child(list);
            if (!self.open.get(cx)) return root;
            const child = cx.mount(.of("child"), Gone, .{ .app = self.app, .leave = if (self.own) &Toasts.leave else null });
            list.add(if (self.own) child else ui.div(cx, .{ .class = &.{&Toasts.toast}, .leave = &Toasts.leave }).child(child));
            return root;
        }
    };
    for ([_]bool{ false, true }) |own| {
        Gone.count = 0;
        const app = try App.create(testing.allocator, .{});
        defer app.destroy();
        const v = try app.view(Holder, .{ .app = app, .own = own });
        var h: Headless = .init(app, v, .{ 100, 200 });
        defer h.deinit();
        try h.settle();
        v.get(app).?.open.set(app, false);
        try h.settle();
        try h.advance(50);
        const kept = boxesUnder(&h, "list");
        try testing.expectEqual(@as(usize, 1), kept.len);
        // It still shows, at half, with what it was made of.
        try testing.expectEqual(@as(f32, 0.5), kept[0].computed.opacity);
        const shown = if (own) kept[0] else kept[0].first.?.data.view.resolved.?;
        try testing.expectEqual(@as(f32, 30), shown.bounds.w);
        try testing.expectEqual(@as(u32, 0), Gone.count);
        try h.advance(60);
        try testing.expectEqual(@as(usize, 0), childCount(&h, "list"));
        try testing.expectEqual(@as(u32, 1), Gone.count);
    }
}

test "a view released between frames is kept until the window that showed it draws again" {
    Gone.count = 0;
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const a = try app.view(Gone, .{ .app = app });
    const b = try app.view(Gone, .{ .app = app });
    var ha: Headless = .init(app, a, .{ 100, 100 });
    defer ha.deinit();
    var hb: Headless = .init(app, b, .{ 100, 100 });
    defer hb.deinit();
    try ha.settle();
    try hb.settle();
    app.release(a);
    try testing.expectEqual(null, a.get(app));
    // Another window's frame does not free what this one still shows.
    app.requestFrame();
    try hb.settle();
    try testing.expectEqual(@as(u32, 0), Gone.count);
    try ha.move(5, 5);
    try testing.expectEqual(@as(u32, 1), Gone.count);
    // Its frame forgot the tree: keys find nothing in it.
    try ha.press("escape tab");

    // One no window showed goes at once.
    app.release(try app.view(Gone, .{ .app = app }));
    try testing.expectEqual(@as(u32, 2), Gone.count);
}

test "a timer that schedules itself at once runs once a round" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Gone, .{ .app = app, .ms = 0 });
    const g = v.get(app).?;
    g.again();
    app.runTimers(0);
    try testing.expectEqual(@as(u32, 2), g.ticks);
    app.runTimers(0);
    try testing.expectEqual(@as(u32, 3), g.ticks);
}

test "a store's deinit may cancel timers, stop watchers and release views" {
    const Store = struct {
        n: reactive.Signal(u32) = .init(0),
        timer: TimerId = undefined,
        watched: App.Watch = undefined,
        held: View(Gone) = undefined,

        fn tick(_: *@This()) void {}
        fn seen(_: *@This(), _: u32, _: u32) void {}
        pub fn deinit(self: *@This(), a: *App) void {
            a.cancel(self.timer);
            a.unwatch(self.watched);
            a.release(self.held);
        }
    };
    Gone.count = 0;
    {
        const app = try App.create(testing.allocator, .{});
        defer app.destroy();
        const s = try app.global(Store);
        s.timer = try app.after(100, s, Store.tick);
        s.watched = try app.watch(&s.n, s, Store.seen);
        s.held = try app.view(Gone, .{ .app = app });
    }
    try testing.expectEqual(@as(u32, 1), Gone.count);
}

test "persistent child view survives leave animation and regains focus when re-shown" {
    const PersistentModal = struct {
        const box: style.Style = .{ .width = .px(80), .height = .px(40), .opacity = 1 };
        const btn: style.Style = .{ .width = .px(20), .height = .px(20) };
        pub fn render(_: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{
                .key = .of("modal"),
                .focus = .of("modal_focus"),
                .class = &.{&box},
                .leave = &Toasts.leave,
            }).child(ui.div(cx, .{ .focus = .of("modal_btn"), .class = &.{&btn} }));
        }
    };
    const Host = struct {
        show: reactive.Signal(bool) = .init(true),
        modal: View(PersistentModal),
        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{ .style = .{ .width = .px(100), .height = .px(100) } })
                .child(if (self.show.get(cx)) self.modal.element(cx) else null);
        }
    };

    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const modal = try app.view(PersistentModal, .{});
    const host = try app.view(Host, .{ .modal = modal });
    var h: Headless = .init(app, host, .{ 100, 100 });
    defer h.deinit();
    try h.settle();

    // Initially focusable.
    try h.press("tab");
    try testing.expectEqual(Element.Key.of("modal_focus"), h.window.input.focused);

    // Hide the persistent modal: plays leave animation inertly while preserving declared fields.
    host.get(app).?.show.set(app, false);
    try h.settle();
    try h.advance(50);
    try testing.expectEqual(@as(usize, 3), h.window.frame.hits.items.len);
    const leaving_el = h.window.frame.hits.items[1].el;
    try testing.expect(leaving_el.leaving);
    try testing.expectEqual(@as(f32, 0.5), leaving_el.computed.opacity);
    try testing.expect(!leaving_el.computed.pointer_events);
    try testing.expectEqual(@as(?u32, @as(u32, 0)), h.window.frame.hitTest(10, 10));
    h.window.input.blur();
    try h.press("tab");
    try testing.expectEqual(Element.Key.none, h.window.input.focused);

    // Finish leave animation, then re-show: original classes & focus keys work cleanly with no UAF.
    try h.advance(100);
    try testing.expectEqual(@as(usize, 1), h.window.frame.hits.items.len);
    host.get(app).?.show.set(app, true);
    try h.settle();
    try testing.expectEqual(@as(usize, 3), h.window.frame.hits.items.len);
    const shown_el = h.window.frame.hits.items[1].el;
    try testing.expect(!shown_el.leaving);
    try testing.expectEqual(@as(f32, 1), shown_el.computed.opacity);
    try testing.expectEqual(&PersistentModal.box, shown_el.class[0]);
    try testing.expectEqual(@as(usize, 1), shown_el.class.len);
    try h.press("tab");
    try testing.expectEqual(Element.Key.of("modal_focus"), h.window.input.focused);
    try h.press("tab");
    try testing.expectEqual(Element.Key.of("modal_btn"), h.window.input.focused);

    // Interrupt mid-leave by re-showing before completion: restores normal styling and focus.
    host.get(app).?.show.set(app, false);
    try h.settle();
    try h.advance(50);
    host.get(app).?.show.set(app, true);
    try h.settle();
    try testing.expectEqual(@as(usize, 3), h.window.frame.hits.items.len);
    try testing.expect(!h.window.frame.hits.items[1].el.leaving);
    try testing.expectEqual(@as(f32, 1), h.window.frame.hits.items[1].el.computed.opacity);
    h.window.input.blur();
    try h.press("tab");
    try testing.expectEqual(Element.Key.of("modal_focus"), h.window.input.focused);
}

test "an out_in parent shows its new child once the old one has left" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Toasts, .{});
    const t = v.get(app).?;
    var h: Headless = .init(app, v, .{ 100, 200 });
    defer h.deinit();
    try h.settle();
    t.page.set(app, 1);
    try h.settle();
    const during = boxesUnder(&h, "pages");
    try testing.expectEqual(@as(usize, 1), during.len);
    try testing.expectEqual(Element.Key.of(@as(u8, 0)), during[0].key);
    try h.advance(110);
    try testing.expectEqual(@as(usize, 1), childCount(&h, "pages"));
    try testing.expectEqual(@as(usize, 0), boxesUnder(&h, "pages").len);
    const pages = blk: {
        var it = h.window.frame.hits.items[0].el.iterator();
        _ = it.next();
        break :blk it.next().?;
    };
    try testing.expectEqual(Element.Key.of(@as(u8, 1)), pages.first.?.key);
}

test "a mounted view whose box would leave goes at once when what holds the box goes" {
    const Rowed = struct {
        app: *App,
        row: bool = true,
        inner: bool = true,
        /// Whether the view has a box that would leave too.
        own: bool,

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            const root = ui.div(cx, .{ .key = .of("list") });
            if (!self.row) return root;
            const row = ui.div(cx, .{ .key = .of("row") });
            _ = root.child(row);
            if (self.inner) _ = row.child(ui.div(cx, .{ .key = .of("box"), .class = &.{&Toasts.toast}, .leave = &Toasts.leave }).child(cx.mount(.of("child"), Gone, .{ .app = self.app, .leave = if (self.own) &Toasts.leave else null })));
            return root;
        }
    };
    // As a view of its own in another, which alone renders again.
    const Outer = struct {
        page: View(Rowed),

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{}).child(ui.viewElement(cx, .of("page"), @backingInt(self.page.id)));
        }
    };
    for ([_][2]bool{ .{ false, false }, .{ true, false }, .{ false, true }, .{ true, true } }) |c| {
        const left_before, const own = c;
        Gone.count = 0;
        const app = try App.create(testing.allocator, .{});
        defer app.destroy();
        const v = try app.view(Rowed, .{ .app = app, .own = own });
        const p = v.get(app).?;
        const outer = try app.view(Outer, .{ .page = v });
        var h: Headless = .init(app, outer, .{ 100, 200 });
        defer h.deinit();
        try h.settle();
        if (left_before) {
            // One left by itself before, in its own time.
            p.inner = false;
            v.notify(app);
            try h.settle();
            try h.advance(500);
            try testing.expectEqual(@as(u32, 1), Gone.count);
            p.inner = true;
            v.notify(app);
            try h.settle();
            Gone.count = 0;
        }
        p.row = false;
        v.notify(app);
        try h.settle();
        try h.advance(500);
        try testing.expectEqual(@as(u32, 1), Gone.count);
    }
}
