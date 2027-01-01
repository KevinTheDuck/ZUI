//! Views: rendered when what they read changes, mounted, kept while they leave, and released.

const std = @import("std");
const element = @import("element");
const reactive = @import("reactive");
const style = @import("style");
const text = @import("text");
const builtin = @import("builtin");
const App = @import("App.zig");
const Headless = @import("Headless.zig");

const Asked = @import("views.zig").Asked;
const testing = std.testing;
const ui = element.ui;
const Element = element.Element;
const RenderCx = App.RenderCx;
const View = App.View;

const Reset = struct {};

const Counter = struct {
    app: *App,
    count: reactive.Signal(u32) = .init(0),
    other: reactive.Signal(u32) = .init(0),
    label: View(Label) = undefined,
    renders: u32 = 0,

    pub fn render(self: *Counter, cx: *RenderCx) *Element {
        self.renders += 1;
        const n: f32 = @floatFromInt(self.count.get(cx));
        return ui.div(cx, .{
            .style = .{ .display = .flex, .gap = .px(10), .padding = .px(10), .align_items = .start },
            .key_context = "Counter",
            .actions = &.{.of(Reset, self, Counter.reset)},
        })
            .child(ui.div(cx, .{ .style = .{ .width = .px(40 + 10 * n), .height = .px(20) }, .focus = .of("button"), .on_click = .of(self, Counter.click) }))
            .child(self.label.element(cx));
    }

    fn click(self: *Counter, _: *element.MouseEvent) void {
        self.count.set(self.app, self.count.peek() + 1);
    }

    fn reset(self: *Counter, _: *const Reset) void {
        self.count.set(self.app, 0);
    }
};

const Label = struct {
    source: *reactive.Signal(u32),
    renders: u32 = 0,

    pub fn render(self: *Label, cx: *RenderCx) *Element {
        self.renders += 1;
        const n: f32 = @floatFromInt(self.source.get(cx));
        return ui.div(cx, .{}).child(ui.text(cx, .{ .style = .{ .width = .px(20 + n), .font_size = .px(10) } }, ui.fmt(cx, "{d}", .{n})));
    }
};

fn expectDump(h: *Headless, want: []const u8) !void {
    const got = try h.dumpAlloc(testing.allocator);
    defer testing.allocator.free(got);
    try testing.expectEqualStrings(want, got);
}

test "views render again only when what they read changed" {
    const app = try App.create(testing.allocator, .{ .default_font = .{ .bytes = .{ .name = "Outfit", .data = @import("bundled_fonts").outfit } } });
    defer app.destroy();
    try app.keymap.bind("ctrl-r", .of(Reset{}), "Counter");
    const counter = try app.view(Counter, .{ .app = app });
    const c = counter.get(app).?;
    const label = try app.view(Label, .{ .source = &c.other });
    c.label = label;
    var h: Headless = .init(app, counter, .{ 300, 100 });
    defer h.deinit();
    try h.settle();
    try expectDump(&h,
        \\div 0 0 300x100
        \\  div 10 10 40x20
        \\  div 60 10 20x13
        \\    text "0" 60 10 20x13
        \\
    );
    try testing.expectEqual(1, c.renders);
    try testing.expectEqual(1, label.get(app).?.renders);

    // A click writes the counter's signal: only the counter renders.
    try h.click(20, 20);
    try testing.expectEqual(2, c.renders);
    try testing.expectEqual(1, label.get(app).?.renders);
    try testing.expectEqual(Element.Key.of("button"), h.window.input.focused);

    // A signal only the label reads: only the label renders, inside the counter's cached tree.
    c.other.set(app, 5);
    try h.settle();
    try testing.expectEqual(2, c.renders);
    try testing.expectEqual(2, label.get(app).?.renders);
    try expectDump(&h,
        \\div 0 0 300x100
        \\  div 10 10 50x20
        \\  div 70 10 25x13
        \\    text "5" 70 10 25x13
        \\
    );

    // Keys reach the action through the focused button's context.
    try h.press("ctrl-r");
    try testing.expectEqual(0, c.count.peek());
    try testing.expectEqual(3, c.renders);

    // A released view leaves its place empty.
    app.release(label);
    app.requestFrame();
    try h.settle();
    try expectDump(&h,
        \\div 0 0 300x100
        \\  div 10 10 40x20
        \\
    );
}

const Rows = struct {
    props: Props,
    pub const Props = struct { n: *reactive.Signal(u32) };

    pub fn render(self: *Rows, cx: *RenderCx) *Element {
        const n = self.props.n.get(cx);
        const list = ui.div(cx, .{ .style = .{ .height = .px(40), .overflow = .auto } });
        for (0..n) |i| list.add(ui.div(cx, .{ .key = .of(i), .style = .{ .height = .px(30) }, .focus = .of(i + 10) }));
        return list;
    }
};

const Paged = struct {
    n: reactive.Signal(u32) = .init(1),
    renders: u32 = 0,

    pub fn render(self: *Paged, cx: *RenderCx) *Element {
        self.renders += 1;
        return ui.div(cx, .{ .style = .{ .display = .flex, .flex_direction = .column } })
            .child(ui.div(cx, .{ .style = .{ .height = .px(10) }, .focus = .of("before") }))
            .child(ui.div(cx, .{ .style = .{ .width = .px(50 + 10 * @as(f32, @floatFromInt(self.n.value))) } }).child(cx.mount(.of("rows"), Rows, .{ .props = .{ .n = &self.n } })))
            .child(ui.div(cx, .{ .style = .{ .height = .px(10) }, .focus = .of("after") }));
    }
};

test "a child view that renders again is styled in place, and the rest keeps its styles" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Paged, .{});
    var h: Headless = .init(app, v, .{ 200, 200 });
    defer h.deinit();
    try h.settle();
    const paged = v.get(app).?;
    const frame = &h.window.frame;
    const full = frame.full_nodes;
    try testing.expectEqual(@as(usize, 1), frame.scrollers.items.len);

    paged.n.set(app, 3);
    try h.settle();
    // Only the rows rendered again; no full pass ran.
    try testing.expectEqual(@as(u32, 1), paged.renders);
    try testing.expectEqual(full, frame.full_nodes);
    try testing.expect(frame.tree.nodeCount() > full);
    // One scroll container, the new one, with the new rows' height to scroll.
    try testing.expectEqual(@as(usize, 1), frame.scrollers.items.len);
    try testing.expectEqual(@as(f32, 90), frame.tree.rect(frame.scrollers.items[0].el.first.?.node).h * 3);
    // Tab goes through the boxes in tree order, the new rows between the others.
    try h.press("tab");
    try testing.expectEqual(Element.Key.of("before"), h.window.input.focused);
    for (0..3) |i| {
        try h.press("tab");
        try testing.expectEqual(Element.Key.of(i + 10), h.window.input.focused);
    }
    try h.press("tab");
    try testing.expectEqual(Element.Key.of("after"), h.window.input.focused);

    // Again: the rows' arena hands back the same memory, and they are still styled in place.
    paged.n.set(app, 2);
    try h.settle();
    try testing.expectEqual(full, frame.full_nodes);
    try testing.expectEqual(@as(f32, 60), frame.tree.rect(frame.scrollers.items[0].el.first.?.node).h * 2);

    // Many renders later, old nodes are let go by a full pass.
    for (0..40) |k| {
        paged.n.set(app, @intCast(1 + k % 5));
        try h.settle();
    }
    try testing.expect(frame.tree.nodeCount() <= 2 * frame.full_nodes + 256 + 32);
}

const Rerender = struct {
    n: reactive.Signal(u32) = .init(0),
    const cell: style.Style = .{ .width = .px(10), .height = .px(10) };

    pub fn render(self: *Rerender, cx: *RenderCx) *Element {
        const root = ui.div(cx, .{ .key = .of(self.n.get(cx)) });
        for (0..10) |_| _ = root.child(ui.div(cx, .{ .class = &.{&cell} }));
        return root;
    }
};

test "rendering again forgets the old boxes but keeps the styles they shared" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Rerender, .{});
    var h: Headless = .init(app, v, .{ 200, 200 });
    defer h.deinit();
    try h.settle();
    const f = &h.window.frame;
    const resets = f.style_resets;
    for (1..100) |i| {
        v.get(app).?.n.set(app, @intCast(i));
        try h.settle();
    }
    try testing.expectEqual(@as(usize, 11), f.cached_styles.count());
    try testing.expectEqual(resets, f.style_resets);
}

const Badge = struct {
    props: struct { n: u32 = 0 } = .{},
    renders: u32 = 0,

    pub fn render(self: *Badge, cx: *RenderCx) *Element {
        self.renders += 1;
        return ui.div(cx, .{ .style = .{ .width = .px(@floatFromInt(10 * self.props.n)), .height = .px(10) } });
    }
};

const Parent = struct {
    n: reactive.Signal(u32) = .init(1),
    other: reactive.Signal(u32) = .init(0),
    badge: View(Badge) = undefined,

    pub fn render(self: *Parent, cx: *RenderCx) *Element {
        _ = self.other.get(cx);
        return ui.div(cx, .{}).child(self.badge.withProps(cx, .{ .n = self.n.get(cx) }));
    }
};

test "a child view renders again only when its props change" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const parent = try app.view(Parent, .{});
    const badge = try app.view(Badge, .{});
    parent.get(app).?.badge = badge;
    var h: Headless = .init(app, parent, .{ 100, 50 });
    defer h.deinit();
    try h.settle();
    const b = badge.get(app).?;
    try testing.expectEqual(1, b.renders);
    try expectDump(&h,
        \\div 0 0 100x50
        \\  div 0 0 10x10
        \\
    );
    // The parent renders with the same props: the badge keeps its tree.
    parent.get(app).?.other.set(app, 1);
    try h.settle();
    try testing.expectEqual(1, b.renders);
    parent.get(app).?.n.set(app, 3);
    try h.settle();
    try testing.expectEqual(2, b.renders);
    try expectDump(&h,
        \\div 0 0 100x50
        \\  div 0 0 30x10
        \\
    );
}

test "cx.mount reuses keyed child views, updates props, and releases removed views" {
    const RowProps = struct { label: []const u8 };
    const ChildRow = struct {
        props: RowProps,
        renders: u32 = 0,
        deinits: *u32,

        pub fn deinit(self: *@This(), _: *App) void {
            self.deinits.* += 1;
        }

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            self.renders += 1;
            return ui.div(cx, .{ .style = .{ .height = .px(20) } }).child(ui.text(cx, .{}, self.props.label));
        }
    };
    const Host = struct {
        show_b: reactive.Signal(bool) = .init(true),
        a_text: reactive.Signal([]const u8) = .init("A1"),
        deinits: *u32,

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            const box = ui.col(cx, .{});
            box.add(cx.mount(.of("a"), ChildRow, .{ .props = .{ .label = self.a_text.get(cx) }, .deinits = self.deinits }));
            if (self.show_b.get(cx)) {
                box.add(cx.mount(.of("b"), ChildRow, .{ .props = .{ .label = "B1" }, .deinits = self.deinits }));
            }
            return box;
        }
    };

    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    var deinits: u32 = 0;
    const host = try app.view(Host, .{ .deinits = &deinits });
    var h: Headless = .init(app, host, .{ 200, 100 });
    defer h.deinit();
    try h.settle();
    try testing.expectEqual(@as(u32, 3), app.views.len);
    try testing.expectEqual(@as(u32, 0), deinits);

    // Same props slice content avoids re-rendering child "a" even with new allocation.
    const a_copy = try testing.allocator.dupe(u8, "A1");
    defer testing.allocator.free(a_copy);
    host.get(app).?.a_text.set(app, a_copy);
    try h.settle();
    try testing.expectEqual(@as(u32, 3), app.views.len);

    // Updating prop content updates child "a"; hiding "b" releases child "b" cleanly.
    host.get(app).?.a_text.set(app, "A2");
    host.get(app).?.show_b.set(app, false);
    try h.settle();
    try testing.expectEqual(@as(u32, 2), app.views.len);
    try testing.expectEqual(@as(u32, 1), deinits);
}

test "views enforce single-window ownership and release cleanly when their window closes" {
    const Child = struct {
        pub fn render(_: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{ .style = .{ .width = .pct(100), .height = .px(24), .opacity = 0.75 } });
        }
    };
    const HostView = struct {
        child_view: View(Child),
        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{ .style = .{ .width = .pct(100), .height = .pct(100) } })
                .child(self.child_view.element(cx));
        }
    };

    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const child = try app.view(Child, .{});
    const parent = try app.view(HostView, .{ .child_view = child });

    {
        var h1: Headless = .init(app, parent, .{ 300, 100 });
        defer h1.deinit();
        try h1.settle();

        try testing.expect(app.tryClaimView(parent.id, h1.window.id));
        try testing.expect(app.tryClaimView(child.id, h1.window.id));
        try testing.expect(!app.tryClaimView(parent.id, h1.window.id + 1));
        try testing.expect(!app.tryClaimView(child.id, h1.window.id + 1));

        const queued = try app.openWindow(Child, .{}, .{ .title = "queued", .size = .{ 120, 80 } });
        try testing.expectEqual(queued.id, app.opening.items[0].root);
        try testing.expectEqualStrings(@typeName(Child), app.views.get(queued.id).?.*.name);
    }

    // Closing h1 released both root and child views and marked them dirty so a later window
    // rebuilds fresh computed styles instead of dereferencing h1's freed style_arena.
    try testing.expectEqual(@as(u64, 0), app.views.get(parent.id).?.*.owner_window);
    try testing.expectEqual(@as(u64, 0), app.views.get(child.id).?.*.owner_window);

    var h2: Headless = .init(app, parent, .{ 140, 50 });
    defer h2.deinit();
    try h2.settle();
    const child_el = h2.window.frame.hits.items[1].el;
    try testing.expectEqual(@as(f32, 140), child_el.bounds.w);
    try testing.expectEqual(@as(f32, 0.75), child_el.computed.opacity);
}

test "cx.state keeps a component's state across renders and releases it once not asked for" {
    const Count = struct {
        n: u32 = 0,
        var released: u32 = 0;
        pub fn deinit(_: *@This(), _: *App) void {
            released += 1;
        }
    };
    const Panel = struct {
        show: bool = true,
        seen: [3]u32 = .{ 0, 0, 0 },

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            const a = cx.state(Count, .none);
            const b = cx.state(Count, .of("b"));
            a.n += 1;
            b.n += 10;
            self.seen[0] = a.n;
            self.seen[1] = b.n;
            if (self.show) {
                const c = cx.state(Count, .none);
                c.n += 100;
                self.seen[2] = c.n;
            }
            return ui.div(cx, .{});
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Panel, .{});
    const p = v.get(app).?;
    _ = try app.rootOf(v.id);
    app.views.get(v.id).?.*.dirty = true;
    _ = try app.rootOf(v.id);
    try testing.expectEqual([3]u32{ 2, 20, 200 }, p.seen);
    p.show = false;
    app.views.get(v.id).?.*.dirty = true;
    _ = try app.rootOf(v.id);
    try testing.expectEqual(@as(u32, 1), Count.released);
    try testing.expectEqual([3]u32{ 3, 30, 200 }, p.seen);
    app.release(v);
    try testing.expectEqual(@as(u32, 3), Count.released);
}

test "one component mounted twice under one key is two views" {
    const Leaf = struct {
        props: struct { n: u32 },

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{ .style = .{ .height = .px(@floatFromInt(self.props.n)) } });
        }
    };
    const Host = struct {
        count: u32 = 3,

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            const box = ui.div(cx, .{ .style = .{ .position = .absolute } });
            for (0..self.count) |i| box.add(cx.mount(.of("leaf"), Leaf, .{ .props = .{ .n = @intCast(10 * (i + 1)) } }));
            return ui.div(cx, .{}).child(box);
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const host = try app.view(Host, .{});
    var h: Headless = .init(app, host, .{ 200, 200 });
    defer h.deinit();
    try h.settle();
    try testing.expectEqual(@as(u32, 4), app.views.len);
    try testing.expectEqual(@as(f32, 60), h.window.frame.hits.items[1].el.bounds.h);
    host.get(app).?.count = 2;
    host.notify(app);
    try h.settle();
    try testing.expectEqual(@as(u32, 3), app.views.len);
    try testing.expectEqual(@as(f32, 30), h.window.frame.hits.items[1].el.bounds.h);
}

const KeyedRows = struct {
    first: u32 = 0,
    seen: [4]u32 = @splat(0),

    const Kept = struct { row: ?u32 = null };

    pub fn render(self: *KeyedRows, cx: *RenderCx) *Element {
        for (self.first..self.first + 2) |i| {
            cx.scope = 100 + i;
            defer cx.scope = 0;
            const k = cx.state(Kept, .of("open"));
            if (k.row == null) k.row = @intCast(i);
            self.seen[i] = k.row.?;
        }
        return ui.div(cx, .{});
    }
};

test "a list's rows keep state under the same key apart" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(KeyedRows, .{});
    var h: Headless = .init(app, v, .{ 100, 100 });
    defer h.deinit();
    try h.settle();
    v.get(app).?.first = 1;
    v.notify(app);
    try h.settle();
    try testing.expectEqualSlices(u32, &.{ 0, 1, 2 }, v.get(app).?.seen[0..3]);
}

test "a state without a key goes by those of its type before it, and one that takes another's place is told of" {
    const Open = struct { times: u32 = 0 };
    const Hint = struct { shown: bool = false };
    const Bar = struct {
        extra: bool = false,
        times: u32 = 0,

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            if (self.extra) _ = cx.state(Hint, .none);
            const open = cx.state(Open, .none);
            open.times += 1;
            self.times = open.times;
            return ui.div(cx, .{});
        }
    };
    const app: *App = try .create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Bar, .{});
    _ = try app.rootOf(v.id);
    v.get(app).?.extra = true;
    v.notify(app);
    _ = try app.rootOf(v.id);
    try testing.expectEqual(@as(u32, 2), v.get(app).?.times);

    var asked: Asked = .{};
    defer asked.deinit(testing.allocator);
    asked.begin();
    try testing.expectEqual(@as(u32, 0), (try asked.next(testing.allocator, 0, 1, 10)).n);
    try testing.expectEqual(@as(u32, 1), (try asked.next(testing.allocator, 0, 1, 20)).n);
    asked.begin();
    const second = try asked.next(testing.allocator, 0, 1, 20);
    try testing.expectEqual(@as(u32, 0), second.n);
    try testing.expectEqual(builtin.mode == .debug, second.moved);
}

test "a state there is no memory for is released with what it came to hold" {
    const Keeps = struct {
        text: ?[]u8 = null,

        pub fn deinit(self: *@This(), app: *App) void {
            if (self.text) |t| app.gpa.free(t);
        }
    };
    const Shows = struct {
        short: ?*std.testing.FailingAllocator = null,

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            if (self.short) |f| f.fail_index = f.alloc_index;
            const keeps = cx.state(Keeps, .of("keeps"));
            if (self.short) |f| f.fail_index = std.math.maxInt(usize);
            if (keeps.text == null) keeps.text = cx.app.gpa.dupe(u8, "kept") catch null;
            return ui.div(cx, .{});
        }
    };
    var failing: std.testing.FailingAllocator = .init(testing.allocator, .{});
    const app: *App = try .create(failing.allocator(), .{});
    defer app.destroy();
    const v = try app.view(Shows, .{ .short = &failing });
    try testing.expectError(error.OutOfMemory, app.rootOf(v.id));
    v.get(app).?.short = null;
    v.notify(app);
    _ = try app.rootOf(v.id);
}

test "lengths in rem follow the root's font size, in styles, options and code" {
    const Card = struct {
        rendered: u32 = 0,
        gap: f32 = 0,

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            self.rendered += 1;
            self.gap = cx.pixels(.rem(1));
            return ui.div(cx, .{ .key = .of("card"), .style = .{ .width = .px(50), .height = .px(20), .border = .all(.rem(0.25), .black) } }).children(.{
                ui.icon(cx, .{ .key = .of("icon") }, &.{ .parts = &.{.{ .d = "M5 12l5 5L20 7" }} }, .rem(1)),
                ui.div(cx, .{ .key = .of("menu"), .overlay = .{ .gap = .rem(0.5) }, .style = .{ .width = .px(10), .height = .px(10) } }),
            });
        }
    };
    const Root = struct {
        size: f32 = 16,
        card: View(Card),

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{ .style = .{ .font_size = .px(self.size) } }).child(self.card.element(cx));
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const card = try app.view(Card, .{});
    defer app.release(card);
    const v = try app.view(Root, .{ .card = card });
    var h: Headless = .init(app, v, .{ 300, 200 });
    defer h.deinit();
    for ([_]f32{ 16, 32, 24 }) |size| {
        v.get(app).?.size = size;
        v.notify(app);
        try h.settle();
        try testing.expectEqual(size, card.get(app).?.gap);
        const root = (try app.rootOf(card.id)).?;
        try testing.expectEqual(size / 4, root.computed.border.top);
        try testing.expectEqual(size, root.first.?.bounds.w);
        try testing.expectEqual(20 + size / 2, root.first.?.next.?.bounds.y);
    }
    // Only what depends on it renders again.
    const was = card.get(app).?.rendered;
    v.notify(app);
    try h.settle();
    try testing.expectEqual(was, card.get(app).?.rendered);
}

test "a view inside another one may have a view as its whole tree" {
    const Inner = struct {
        n: reactive.Signal(u32) = .init(0),

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{ .style = .{ .width = .px(40 + @as(f32, @floatFromInt(self.n.get(cx)))), .height = .px(20) } });
        }
    };
    const Middle = struct {
        on: reactive.Signal(bool) = .init(true),

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return if (self.on.get(cx)) cx.mount(.of("inner"), Inner, .{}) else ui.div(cx, .{ .style = .{ .width = .px(8), .height = .px(8) } });
        }
    };
    const Outer = struct {
        middle: View(Middle),

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return ui.row(cx, .{}).children(.{ self.middle.element(cx), ui.div(cx, .{ .style = .{ .width = .px(10), .height = .px(10) } }) });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const middle = try app.view(Middle, .{});
    defer app.release(middle);
    const outer = try app.view(Outer, .{ .middle = middle });
    var h: Headless = .init(app, outer, .{ 300, 200 });
    defer h.deinit();
    try h.settle();
    const last = struct {
        fn x(a: *App, v: View(Outer)) !f32 {
            return (try a.rootOf(v.id)).?.first.?.next.?.bounds.x;
        }
    }.x;
    try testing.expectEqual(40, try last(app, outer));
    // The innermost renders again on its own.
    const inner = app.views.get(middle.id).?.*.root.?.data.view.id;
    const ptr: *Inner = @ptrCast(@alignCast(app.views.get(@fromBackingInt(inner)).?.*.ptr));
    ptr.n.set(app, 5);
    try h.settle();
    try testing.expectEqual(45, try last(app, outer));
    for ([_]bool{ false, true }) |on| {
        middle.get(app).?.on.set(app, on);
        try h.settle();
        try testing.expectEqual(@as(f32, if (on) 40 else 8), try last(app, outer));
    }
}
