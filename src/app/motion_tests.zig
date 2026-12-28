//! Transitions, animations and smooth scrolling over frames.

const std = @import("std");
const element = @import("element");
const reactive = @import("reactive");
const style = @import("style");
const text = @import("text");
const App = @import("App.zig");
const Headless = @import("Headless.zig");

const Toasts = @import("release_tests.zig").Toasts;
const testing = std.testing;
const ui = element.ui;
const Element = element.Element;
const RenderCx = App.RenderCx;

const List = struct {
    scroll: element.Scroll = .{},

    pub fn render(self: *List, cx: *RenderCx) *Element {
        const b = cx.build;
        const box = ui.div(b, .{ .style = .{ .height = .px(100), .overflow_y = .auto }, .scroll = &self.scroll });
        for (0..10) |_| _ = box.child(ui.div(b, .{ .style = .{ .height = .px(40) } }));
        return box;
    }
};

test "a smooth scroll draws frames until it ends" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const list = try app.view(List, .{});
    const l = list.get(app).?;
    var h: Headless = .init(app, list, .{ 200, 100 });
    defer h.deinit();
    try h.settle();
    try testing.expectEqual([2]f32{ 0, 300 }, l.scroll.max);

    try h.wheel(50, 50, 1);
    try h.advance(100);
    try testing.expectApproxEqAbs(@as(f32, 60), l.scroll.offset[1], 0.01);
    try testing.expect(h.window.needsFrame());
    try h.advance(100);
    try testing.expectEqual(@as(f32, 120), l.scroll.offset[1]);
    try testing.expect(!h.window.needsFrame());
}

test "smooth scroll frames skip full layout passes" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const list = try app.view(List, .{});
    const l = list.get(app).?;
    var h: Headless = .init(app, list, .{ 200, 100 });
    defer h.deinit();
    try h.settle();
    const initial_layouts = h.window.frame.layouts;
    try testing.expect(initial_layouts > 0);

    try h.wheel(50, 50, 1);
    try h.advance(100);
    try testing.expectApproxEqAbs(@as(f32, 60), l.scroll.offset[1], 0.01);
    try h.advance(100);
    try testing.expectEqual(@as(f32, 120), l.scroll.offset[1]);
    try testing.expectEqual(initial_layouts, h.window.frame.layouts);
}

const Grow = struct {
    const box: style.Style = .{
        .width = .px(100),
        .height = .px(20),
        .background = .hex("#000000"),
        .transition = &.{.{ .props = .{ .width = true, .background = true }, .ms = 100, .ease = .{ .easing = .linear } }},
        .hover = &.{ .width = .px(200), .background = .hex("#ffffff") },
    };

    pub fn render(_: *Grow, cx: *RenderCx) *Element {
        return ui.div(cx, .{ .style = .{ .display = .flex } })
            .child(ui.div(cx, .{ .class = &.{&box} }))
            .child(ui.div(cx, .{ .style = .{ .width = .px(10), .height = .px(10) } }));
    }
};

test "hovering runs transitions of paint and layout values over time" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Grow, .{});
    var h: Headless = .init(app, v, .{ 300, 100 });
    defer h.deinit();
    try h.settle();
    const hits = &h.window.frame.hits;

    try h.move(50, 10);
    try testing.expectEqual(@as(f32, 100), hits.items[1].bounds.w);
    try testing.expect(h.window.needsFrame());

    try h.advance(50);
    try testing.expectEqual(@as(f32, 150), hits.items[1].bounds.w);
    try testing.expectEqual(@as(f32, 150), hits.items[2].bounds.x);
    try testing.expectApproxEqAbs(@as(f32, 0.5), hits.items[1].el.computed.background[0].solid.r, 1e-6);

    try h.advance(60);
    try testing.expectEqual(@as(f32, 200), hits.items[1].bounds.w);
    try testing.expectEqual(@as(f32, 1), hits.items[1].el.computed.background[0].solid.r);
    try testing.expect(!h.window.needsFrame());

    // Leaving a quarter of the way back takes a quarter of the time.
    try h.move(250, 90);
    try h.advance(25);
    try testing.expectEqual(@as(f32, 175), hits.items[1].bounds.w);
    try h.move(50, 10);
    try h.advance(25);
    try testing.expectEqual(@as(f32, 200), hits.items[1].bounds.w);
}

const Strips = struct {
    const strip: style.Style = .{
        .flex_grow = 1,
        .flex_shrink = 1,
        .flex_basis = .px(0),
        .height = .px(20),
        .transition = &.{.{ .props = .{ .flex_grow = true }, .ms = 100, .ease = .{ .easing = .linear } }},
        .hover = &.{ .flex_grow = 4 },
    };

    pub fn render(_: *Strips, cx: *RenderCx) *Element {
        return ui.div(cx, .{ .style = .{ .display = .flex, .width = .px(300) } })
            .child(ui.div(cx, .{ .class = &.{&strip} }))
            .child(ui.div(cx, .{ .class = &.{&strip} }));
    }
};

test "flex-grow moves, and its siblings make room as it does" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Strips, .{});
    var h: Headless = .init(app, v, .{ 300, 100 });
    defer h.deinit();
    try h.settle();
    const hits = &h.window.frame.hits;
    try testing.expectEqual(@as(f32, 150), hits.items[1].bounds.w);

    try h.move(50, 10);
    try h.advance(50);
    // Halfway, grow 2.5 of 3.5: the first takes 300 * 2.5 / 3.5, snapped to pixels.
    try testing.expectApproxEqAbs(@as(f32, 300 * 2.5 / 3.5), hits.items[1].bounds.w, 0.5);
    try testing.expectApproxEqAbs(@as(f32, 300 * 2.5 / 3.5), hits.items[2].bounds.x, 0.5);
    try h.advance(60);
    try testing.expectEqual(@as(f32, 240), hits.items[1].bounds.w);
    try testing.expect(!h.window.needsFrame());
}

const Toast = struct {
    const rise = [_]style.Style.Keyframe{
        .{ .at = 0, .style = .{ .opacity = 0, .transform = .translate(.zero, .px(8)) } },
        .{ .at = 1, .style = .{ .opacity = 1, .transform = .identity } },
    };
    const toast: style.Style = .{
        .width = .px(50),
        .height = .px(20),
        .animation = &.{.{ .keyframes = &rise, .ms = 200, .ease = .{ .easing = .linear }, .fill = .both }},
    };

    pub fn render(_: *Toast, cx: *RenderCx) *Element {
        return ui.div(cx, .{}).child(ui.div(cx, .{ .class = &.{&toast} }));
    }
};

test "keyframe animations play from a box's first frame, and reduced motion skips them" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Toast, .{});
    var h: Headless = .init(app, v, .{ 100, 100 });
    defer h.deinit();
    try h.settle();
    const hits = &h.window.frame.hits;
    try testing.expectEqual(@as(f32, 0), hits.items[1].el.computed.opacity);
    try testing.expect(h.window.needsFrame());
    try h.advance(100);
    try testing.expectEqual(@as(f32, 0.5), hits.items[1].el.computed.opacity);
    try testing.expectEqual(@as(f32, 4), hits.items[1].el.computed.transform.y.px);
    try h.advance(100);
    try testing.expectEqual(@as(f32, 1), hits.items[1].el.computed.opacity);
    try testing.expect(!h.window.needsFrame());

    const app2 = try App.create(testing.allocator, .{});
    defer app2.destroy();
    app2.setReducedMotion(true);
    // The app's own choice stands.
    app2.setSystemReducedMotion(false);
    const v2 = try app2.view(Toast, .{});
    var h2: Headless = .init(app2, v2, .{ 100, 100 });
    defer h2.deinit();
    try h2.settle();
    try testing.expectEqual(@as(f32, 1), h2.window.frame.hits.items[1].el.computed.opacity);
    try testing.expect(!h2.window.needsFrame());
}

const Modal = struct {
    open: reactive.Signal(bool) = .init(true),

    const slow: style.Style = .{ .animation = &.{.{ .keyframes = &Toasts.fade, .ms = 200, .ease = .{ .easing = .linear }, .fill = .both }} };

    pub fn render(self: *Modal, cx: *RenderCx) *Element {
        const root = ui.div(cx, .{});
        if (self.open.get(cx)) root.add(ui.div(cx, .{ .key = .of("scrim"), .class = &.{&Toasts.toast}, .leave = &Toasts.leave })
            .child(ui.div(cx, .{ .class = &.{&Toasts.toast}, .leave = &slow })));
        return root;
    }
};

test "a leaving box's descendants play their own leave styles, and it waits for them" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Modal, .{});
    var h: Headless = .init(app, v, .{ 100, 200 });
    defer h.deinit();
    try h.settle();
    v.get(app).?.open.set(app, false);
    try h.settle();
    try h.advance(150);
    const root = h.window.frame.hits.items[0].el;
    const scrim = root.shown.?.*[0];
    try testing.expectEqual(@as(f32, 0), scrim.computed.opacity);
    try testing.expectEqual(@as(f32, 0.25), scrim.first.?.computed.opacity);
    try h.advance(60);
    try testing.expectEqual(@as(?*const []const *Element, null), h.window.frame.hits.items[0].el.shown);
    try testing.expectEqual(@as(usize, 1), h.window.frame.hits.items.len);
}

const Spinner = struct {
    top: f32,

    const turn = [_]style.Style.Keyframe{.{ .at = 1, .style = .{ .transform = .rotate(360) } }};
    const spin: style.Style = .{
        .width = .px(20),
        .height = .px(20),
        .animation = &.{.{ .keyframes = &turn, .ms = 700, .ease = .{ .easing = .linear }, .iterations = style.Style.Animation.infinite }},
    };

    pub fn render(self: *Spinner, cx: *RenderCx) *Element {
        return ui.div(cx, .{ .style = .{ .height = .px(100), .overflow_y = .hidden } })
            .child(ui.div(cx, .{ .style = .{ .height = .px(self.top) } }))
            .child(ui.div(cx, .{ .class = &.{&spin} }));
    }
};

test "motion out of sight asks for no frames, and moves on with time when it shows" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const shows = try app.view(Spinner, .{ .top = 10 });
    var h: Headless = .init(app, shows, .{ 100, 100 });
    defer h.deinit();
    try h.settle();
    try testing.expect(h.window.needsFrame());

    const app2 = try App.create(testing.allocator, .{});
    defer app2.destroy();
    const hidden = try app2.view(Spinner, .{ .top = 300 });
    var h2: Headless = .init(app2, hidden, .{ 100, 100 });
    defer h2.deinit();
    try h2.settle();
    try testing.expect(!h2.window.needsFrame());
    try h2.advance(175);
    app2.requestFrame();
    try h2.settle();
    try testing.expectEqual(@as(f32, 90), h2.window.frame.moving.items[0].computed.transform.deg);
}

const SlideIn = struct {
    const enter = [_]style.Style.Keyframe{.{ .at = 1, .style = .{ .transform = .translate(.px(450), .zero) } }};
    const drawer: style.Style = .{
        .position = .absolute,
        .inset = .{ .left = .px(-400), .top = .px(0) },
        .width = .px(100),
        .height = .px(40),
        .animation = &.{.{ .keyframes = &enter, .ms = 1000, .ease = .{ .easing = .linear }, .fill = .forwards }},
    };

    pub fn render(_: *SlideIn, cx: *RenderCx) *Element {
        return ui.div(cx, .{ .style = .{ .width = .px(100), .height = .px(100) } })
            .child(ui.div(cx, .{ .class = &.{&drawer} }));
    }
};

test "a box laid out out of sight keeps its frames while its transform brings it into view" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(SlideIn, .{});
    var h: Headless = .init(app, v, .{ 100, 100 });
    defer h.deinit();
    try h.settle();
    try testing.expect(h.window.needsFrame());
    try h.advance(900);
    try testing.expect(h.window.needsFrame());
}

const Ends = struct {
    open: reactive.Signal(bool) = .init(false),
    log: [128]u8 = undefined,
    len: usize = 0,
    scroll: element.Scroll = .{},

    fn note(self: *Ends, comptime f: []const u8, args: anytype) void {
        const out = std.fmt.bufPrint(self.log[self.len..], f ++ " ", args) catch return;
        self.len += out.len;
    }
    fn seen(self: *Ends) []const u8 {
        defer self.len = 0;
        return self.log[0..self.len];
    }
    fn transitioned(self: *Ends, _: *element.MotionEvent) void {
        self.note("transition", .{});
    }
    fn animated(self: *Ends, e: *element.MotionEvent) void {
        self.note("animation:{d}", .{e.index});
    }
    fn scrolled(self: *Ends, e: *element.ScrollEvent) void {
        self.note("scroll:{d}", .{@as(i32, @intFromFloat(e.offset[1]))});
    }

    const rise = [_]style.Style.Keyframe{.{ .at = 0, .style = .{ .opacity = 0 } }};
    const panel: style.Style = .{
        .width = .px(50),
        .height = .px(50),
        .opacity = 0,
        .transition = &.{.{ .props = .{ .opacity = true }, .ms = 100 }},
    };
    const badge: style.Style = .{
        .width = .px(20),
        .height = .px(20),
        .animation = &.{ .{ .keyframes = &rise, .ms = 50 }, .{ .keyframes = &rise, .ms = 300, .delay_ms = 1 } },
    };
    const list: style.Style = .{ .width = .px(100), .height = .px(50), .overflow_y = .auto };
    const tall: style.Style = .{ .height = .px(500) };

    pub fn render(self: *Ends, cx: *RenderCx) *Element {
        return ui.div(cx, .{}).children(.{
            ui.div(cx, .{ .class = &.{&panel}, .style = if (self.open.get(cx)) .{ .opacity = 1 } else null, .on_transition_end = .on(cx, self, transitioned, .{}) }),
            ui.div(cx, .{ .class = &.{&badge}, .on_animation_end = .on(cx, self, animated, .{}) }),
            ui.div(cx, .{ .class = &.{&list}, .scroll = &self.scroll, .on_scroll = .on(cx, self, scrolled, .{}) }).child(ui.div(cx, .{ .class = &.{&tall} })),
        });
    }
};

test "transitions and animations that end and boxes that scroll tell their elements once" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Ends, .{});
    var h: Headless = .init(app, v, .{ 200, 200 });
    defer h.deinit();
    try h.settle();
    const l = v.get(app).?;
    try testing.expectEqualStrings("", l.seen());

    // Each animation, as it ends.
    try h.advance(100);
    try testing.expectEqualStrings("animation:0 ", l.seen());
    try h.advance(300);
    try testing.expectEqualStrings("animation:1 ", l.seen());
    try h.advance(300);
    try testing.expectEqualStrings("", l.seen());

    l.open.set(app, true);
    try h.settle();
    try h.advance(50);
    try testing.expectEqualStrings("", l.seen());
    try h.advance(100);
    try testing.expectEqualStrings("transition ", l.seen());

    l.scroll.to(0, 40);
    app.requestFrame();
    try h.settle();
    try testing.expectEqualStrings("scroll:40 ", l.seen());
    app.requestFrame();
    try h.settle();
    try testing.expectEqualStrings("", l.seen());
}

const Busy = struct {
    hot: reactive.Signal(bool) = .init(false),
    inked: reactive.Signal(bool) = .init(false),

    const turn = [_]style.Style.Keyframe{.{ .at = 1, .style = .{ .transform = .rotate(360) } }};
    const spin: style.Style = .{
        .width = .px(20),
        .height = .px(20),
        .animation = &.{.{ .keyframes = &turn, .ms = 1000, .ease = .{ .easing = .linear }, .iterations = style.Style.Animation.infinite }},
    };
    const fade: style.Style = .{ .width = .px(50), .height = .px(20), .transition = &.{.{ .props = .{ .opacity = true }, .ms = 100, .ease = .{ .easing = .linear } }} };
    const ink: style.Style = .{ .color = .hex("#000000"), .transition = &.{.{ .props = .{ .color = true }, .ms = 100, .ease = .{ .easing = .linear } }} };
    const dim = [_]style.Style.Keyframe{.{ .at = 1, .style = .{ .opacity = 0.5 } }};
    const settled: style.Style = .{ .width = .px(10), .height = .px(10), .animation = &.{.{ .keyframes = &dim, .ms = 50, .fill = .forwards }} };

    fn boxOf(h: *const Headless, class: *const style.Style) *const Element {
        for (h.window.frame.hits.items) |hit| if (hit.el.class.len > 0 and hit.el.class[0] == class) return hit.el;
        unreachable;
    }

    pub fn render(self: *Busy, cx: *RenderCx) *Element {
        return ui.div(cx, .{}).children(.{
            ui.div(cx, .{ .class = &.{&spin} }),
            ui.div(cx, .{ .class = &.{&settled} }),
            ui.div(cx, .{ .class = &.{&fade}, .style = if (self.hot.get(cx)) .{ .opacity = 0 } else null }).child("x"),
            ui.div(cx, .{ .class = &.{&ink}, .style = if (self.inked.get(cx)) .{ .color = .hex("#ffffff") } else null }).child("label"),
        });
    }
};

test "frames where only motion changed style only the boxes in motion, and the children that inherit it" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Busy, .{});
    var h: Headless = .init(app, v, .{ 200, 200 });
    defer h.deinit();
    try h.settle();
    try h.advance(250);
    try testing.expectEqual(element.Frame.Pass.motion, h.window.frame.pass);
    try testing.expectApproxEqAbs(@as(f32, 90), Busy.boxOf(&h, &Busy.spin).computed.transform.deg, 0.01);
    // An ended animation holds its last frame in memory that outlives the frame: no frame
    // styles its box again.
    const settled = Busy.boxOf(&h, &Busy.settled);
    try testing.expectEqual(@as(f32, 0.5), settled.computed.opacity);
    try testing.expectEqual(h.window.frame.held.get(settled.gid).?.shown, settled.computed);

    // Opacity is not inherited: its box moves alone.
    v.get(app).?.hot.set(app, true);
    try h.settle();
    try h.advance(50);
    try testing.expectEqual(element.Frame.Pass.motion, h.window.frame.pass);
    try testing.expectApproxEqAbs(@as(f32, 0.5), Busy.boxOf(&h, &Busy.fade).computed.opacity, 0.01);

    // Color is: its text follows it, styled again with it in the same frame of motion.
    v.get(app).?.inked.set(app, true);
    try h.settle();
    const retained = h.window.frame.passes.get(.retained);
    const full = h.window.frame.passes.get(.full);
    try h.advance(50);
    try testing.expectEqual(element.Frame.Pass.motion, h.window.frame.pass);
    try testing.expectEqual(retained, h.window.frame.passes.get(.retained));
    try testing.expectEqual(full, h.window.frame.passes.get(.full));
    const label = Busy.boxOf(&h, &Busy.ink).first.?;
    try testing.expectEqualStrings("label", label.data.text);
    try testing.expectApproxEqAbs(@as(f32, 0.5), label.computed.color.r, 0.02);
}

const Peek = struct {
    const item: style.Style = .{ .height = .px(20), .flex_shrink = 0 };
    const list: style.Style = .{ .height = .px(30), .display = .flex, .flex_direction = .column, .hover = &.{ .overflow_y = .scroll } };

    pub fn render(_: *Peek, cx: *RenderCx) *Element {
        const l = ui.div(cx, .{ .class = &.{&list} });
        for (0..5) |_| _ = l.child(ui.div(cx, .{ .class = &.{&item} }).child("row"));
        return ui.div(cx, .{}).children(.{ "top", l, "bottom" });
    }
};

test "a box that starts scrolling on hover is styled again alone, as a full pass would" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Peek, .{});
    var h: Headless = .init(app, v, .{ 200, 200 });
    defer h.deinit();
    try h.settle();
    const f = &h.window.frame;
    const full = f.passes.get(.full);
    try h.move(10, 40);
    try testing.expectEqual(full, f.passes.get(.full));
    try testing.expectEqual(@as(u64, 0), f.gave_way);
    try testing.expectEqual(@as(usize, 1), f.scrollers.items.len);

    const retained = try h.dumpAlloc(testing.allocator);
    defer testing.allocator.free(retained);
    f.tree_valid = false;
    h.window.dirty = true;
    try h.settle();
    try testing.expectEqual(full + 1, f.passes.get(.full));
    const fresh = try h.dumpAlloc(testing.allocator);
    defer testing.allocator.free(fresh);
    try testing.expectEqualStrings(fresh, retained);
    try testing.expectEqual(@as(usize, 1), f.scrollers.items.len);
}

const Cell = struct {
    props: struct { n: *reactive.Signal(u32) },

    const base: style.Style = .{
        .display = .flex,
        .flex_wrap = .wrap,
        .width = .px(90),
        .height = .px(60),
        .padding = .px(2),
        .hover = &.{ .color = .hex("#ff0000"), .font_size = .px(14) },
        .transition = &.{.{ .props = .{ .color = true }, .ms = 120, .ease = .{ .easing = .linear } }},
    };
    const pane: style.Style = .{ .width = .px(30), .height = .px(20), .hover = &.{ .overflow_y = .scroll } };
    const wide: style.Style = .{ .width = .px(130) };
    const big: style.Style = .{ .font_size = .px(20) };
    const gone: style.Style = .{ .display = .none };
    const line: style.Style = .{
        .hover = &.{ .padding = .px(4), .font_size = .px(18) },
        .transition = &.{.{ .props = .{ .padding = true }, .ms = 80 }},
    };

    pub fn render(self: *Cell, cx: *RenderCx) *Element {
        const n = self.props.n.get(cx);
        const root = ui.div(cx, .{ .class = ui.classes(cx, .{ &base, .{ n & 1 == 1, &wide }, .{ n & 2 == 2, &big } }) });
        if (n & 4 == 4) _ = root.child(ui.div(cx, .{ .class = &.{&pane} }).child("pane text"));
        for (0..n % 5) |i| _ = root.child(ui.div(cx, .{ .class = ui.classes(cx, .{ &line, .{ n & 8 == 8 and i == 0, &gone } }) }).child("ab cd ef"));
        return root;
    }
};

const Board = struct {
    ns: [6]reactive.Signal(u32) = @splat(.init(0)),

    const grid: style.Style = .{ .display = .flex, .flex_wrap = .wrap, .color = .hex("#000000") };

    pub fn render(self: *Board, cx: *RenderCx) *Element {
        const root = ui.div(cx, .{ .class = &.{&grid} });
        for (&self.ns, 0..) |*n, i| _ = root.child(cx.mount(.of(@as(u32, @intCast(i))), Cell, .{ .props = .{ .n = n } }));
        return root;
    }

    /// Each box's kind, text, bounds and the computed values a pass could get wrong.
    fn fingerprint(h: *Headless, out: *std.Io.Writer) !void {
        const root = try h.window.app.rootOf(h.window.root) orelse return;
        try print(root, out);
    }

    fn print(el: *const Element, out: *std.Io.Writer) !void {
        const c = el.computed;
        const b = el.bounds;
        try out.print("{d} {t} {s} {d} {d} {d}x{d} {d} {d} {d} {t} {t}\n", .{ el.order, el.kind, if (el.kind == .text) el.data.text else "", b.x, b.y, b.w, b.h, c.color.r, c.font_size, c.opacity, c.display, c.overflow_y });
        if (c.display == .none) return;
        var it = el.iterator();
        while (it.next()) |child| try print(child, out);
    }
};

test "retained and motion passes style and lay out a tree as a full pass does, through random edits" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Board, .{});
    var h: Headless = .init(app, v, .{ 400, 300 });
    defer h.deinit();
    try h.settle();
    const f = &h.window.frame;
    var prng: std.Random.DefaultPrng = .init(0x5eed);
    const rand = prng.random();
    var retained: std.Io.Writer.Allocating = .init(testing.allocator);
    defer retained.deinit();
    var full: std.Io.Writer.Allocating = .init(testing.allocator);
    defer full.deinit();
    for (0..60) |_| {
        for (0..rand.intRangeAtMost(u8, 1, 3)) |_| {
            switch (rand.uintLessThan(u8, 3)) {
                0 => {
                    v.get(app).?.ns[rand.uintLessThan(usize, 6)].set(app, rand.uintLessThan(u32, 16));
                    try h.settle();
                },
                1 => try h.move(rand.float(f32) * 400, rand.float(f32) * 300),
                else => try h.advance(rand.intRangeAtMost(i64, 5, 60)),
            }
        }
        retained.clearRetainingCapacity();
        try Board.fingerprint(&h, &retained.writer);
        f.tree_valid = false;
        f.laid = null;
        h.window.dirty = true;
        try h.settle();
        full.clearRetainingCapacity();
        try Board.fingerprint(&h, &full.writer);
        try testing.expectEqualStrings(full.written(), retained.written());
    }
    try testing.expect(f.passes.get(.retained) > 20);
    try testing.expect(f.passes.get(.motion) > 10);
}

/// A view that makes all its boxes again whenever a part of it changes.
const Sheet = struct {
    n: reactive.Signal([5]u32) = .init(@splat(0)),
    words: text.Field = .{},

    const box: style.Style = .{ .padding = .px(3), .hover = &.{ .padding = .px(5) }, .transition = &.{.{ .props = .{ .padding = true }, .ms = 80 }} };
    const pane: style.Style = .{ .width = .px(70), .height = .px(30), .overflow_y = .auto };
    const pinned: style.Style = .{ .position = .absolute, .inset = .{ .right = .px(2), .bottom = .px(1) } };
    const around = [_]style.Style{ .{}, .{ .display = .flex, .align_items = .baseline }, .{ .display = .flex, .flex_direction = .column }, .{ .display = .grid, .grid_template_columns = &.{ .auto, .{ .fr = 1 } } }, .{ .position = .relative } };

    pub fn deinit(self: *Sheet, app: *App) void {
        self.words.deinit(app);
    }

    pub fn render(self: *Sheet, cx: *RenderCx) *Element {
        const root = ui.div(cx, .{ .style = .{ .width = .px(300) } });
        for (self.n.get(cx), 0..) |n, i| if (n % 11 > 0) {
            const el = ui.div(cx, .{ .key = .of(i), .class = &.{ &around[n % 5], &box } });
            _ = root.child(el.children(.{
                ui.fmt(cx, "{d} of it", .{n % 7}),
                // Its margin passes the box around it in a block, not in others.
                ui.div(cx, .{}).child(ui.div(cx, .{ .style = .{ .margin = .{ .top = .px(@floatFromInt(4 + n % 3)) } } }).child("a line that may break")),
                ui.rich(cx, .{}, &.{ .{ .text = "rich " }, .{ .text = "text", .font_weight = if (n % 2 == 0) 700 else null, .size = if (n % 4 == 1) 1.5 else null } }),
                if (n % 3 == 1) ui.div(cx, .{ .class = &.{&pane} }).children(.{ "one two", if (n % 2 == 0) "three four five six" else null, "seven" }) else null,
                if (n % 5 > 2) ui.div(cx, .{ .class = &.{&pinned} }).child("pinned") else null,
                if (n % 5 == 3) ui.input(cx, .{ .style = .{ .field_sizing = if (n % 2 == 0) .content else .fixed } }, &self.words) else null,
                if (n % 7 == 6) ui.div(cx, .{ .overlay = .{ .past_window = n % 2 == 0 } }).child("over it") else null,
            }));
        };
        return root;
    }
};

test "a view that renders again keeps the layouts of what stays, as if all were laid out" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Sheet, .{});
    var h: Headless = .init(app, v, .{ 400, 300 });
    defer h.deinit();
    try h.settle();
    const f = &h.window.frame;
    var prng: std.Random.DefaultPrng = .init(0x5eed);
    const rand = prng.random();
    for (0..150) |_| {
        switch (rand.uintLessThan(u8, 6)) {
            0 => try h.move(rand.float(f32) * 400, rand.float(f32) * 300),
            1 => try h.advance(rand.intRangeAtMost(i64, 5, 60)),
            2 => {
                try v.get(app).?.words.set(app, "wide words"[0..rand.uintLessThan(usize, 11)]);
                h.window.resize(.{ 200 + rand.float(f32) * 200, 300 }, 1);
                try h.settle();
            },
            else => {
                var n = v.get(app).?.n.peek();
                n[rand.uintLessThan(usize, n.len)] = rand.uintLessThan(u32, 200);
                if (rand.boolean()) std.mem.swap(u32, &n[0], &n[3]);
                v.get(app).?.n.set(app, n);
                try h.settle();
            },
        }
        const kept = try h.dumpAlloc(testing.allocator);
        defer testing.allocator.free(kept);
        f.tree_valid = false;
        f.laid = null;
        h.window.dirty = true;
        try h.settle();
        const fresh = try h.dumpAlloc(testing.allocator);
        defer testing.allocator.free(fresh);
        try testing.expectEqualStrings(fresh, kept);
    }

    // What stays is not laid out again: a height no layout gives it is still there.
    try h.move(-10, -10);
    try h.advance(1000);
    // Twice: the bars of a scroller come in after its first layout.
    for ([_]u32{ 2, 3 }) |n| {
        v.get(app).?.n.set(app, .{ 1, n, 1, 2, 1 });
        try h.settle();
    }
    const root = (try app.rootOf(h.window.root)).?;
    f.tree.nodes.items(.rect)[root.last.?.first.?.node].h = 77;
    v.get(app).?.n.set(app, .{ 1, 4, 1, 2, 1 });
    try h.settle();
    try testing.expectEqual(77, (try app.rootOf(h.window.root)).?.last.?.first.?.bounds.h);
}

const Drawer = struct {
    open: reactive.Signal(bool) = .init(true),

    const panel: style.Style = .{
        .display = .flex,
        .width = .px(100),
        .height = .px(40),
        .transition = &.{
            .{ .props = .{ .opacity = true }, .ms = 100, .ease = .{ .easing = .linear } },
            .{ .props = .{ .display = true }, .ms = 100 },
        },
    };
    const item: style.Style = .{ .width = .px(20), .height = .px(20) };

    pub fn render(self: *Drawer, cx: *RenderCx) *Element {
        const closed: ?style.Style = if (self.open.get(cx)) null else .{ .display = .none, .opacity = 0 };
        return ui.div(cx, .{}).children(.{
            ui.div(cx, .{ .class = &.{&panel}, .style = closed }).child(ui.div(cx, .{ .class = &.{&item} })),
        });
    }

    fn shown(h: *const Headless) ?*const Element {
        for (h.window.frame.hits.items) |hit| if (hit.el.class.len > 0 and hit.el.class[0] == &panel) return hit.el;
        return null;
    }

    fn itemShown(h: *const Headless) bool {
        for (h.window.frame.hits.items) |hit| if (hit.el.class.len > 0 and hit.el.class[0] == &item) return hit.el.bounds.w == 20;
        return false;
    }
};

test "a box with a display transition fades out before it goes, and shows at once when it comes back" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Drawer, .{});
    var h: Headless = .init(app, v, .{ 200, 200 });
    defer h.deinit();
    try h.settle();

    v.get(app).?.open.set(app, false);
    try h.settle();
    try h.advance(50);
    const leaving = Drawer.shown(&h) orelse return error.TestExpectedShown;
    try testing.expectEqual(style.Display.flex, leaving.computed.display);
    try testing.expectApproxEqAbs(@as(f32, 0.5), leaving.computed.opacity, 0.01);
    try testing.expect(Drawer.itemShown(&h));
    try h.advance(60);
    try testing.expectEqual(@as(?*const Element, null), Drawer.shown(&h));
    try testing.expect(!h.window.needsFrame());

    v.get(app).?.open.set(app, true);
    try h.settle();
    const entering = Drawer.shown(&h) orelse return error.TestExpectedShown;
    try testing.expect(entering.computed.opacity < 0.1);
    try testing.expect(Drawer.itemShown(&h));
    try h.advance(110);
    try testing.expectEqual(@as(f32, 1), Drawer.shown(&h).?.computed.opacity);
}

const Arrival = struct {
    shown: reactive.Signal(bool) = .init(false),
    hidden: reactive.Signal(bool) = .init(false),

    const note: style.Style = .{
        .width = .px(100),
        .height = .px(40),
        .opacity = 1,
        .transition = &.{.{ .props = .{ .opacity = true }, .ms = 100, .ease = .{ .easing = .linear } }},
        .starting = &.{ .opacity = 0 },
    };

    pub fn render(self: *Arrival, cx: *RenderCx) *Element {
        const root = ui.div(cx, .{});
        if (self.shown.get(cx)) root.add(ui.div(cx, .{ .class = &.{&note}, .style = if (self.hidden.get(cx)) .{ .display = .none } else null }));
        return root;
    }

    fn opacity(h: *const Headless) ?f32 {
        for (h.window.frame.hits.items) |hit| if (hit.el.class.len > 0 and hit.el.class[0] == &note) return hit.el.computed.opacity;
        return null;
    }
};

test "a starting style is where a box's transitions start when it first shows, and when it shows again" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Arrival, .{});
    var h: Headless = .init(app, v, .{ 200, 200 });
    defer h.deinit();
    try h.settle();

    v.get(app).?.shown.set(app, true);
    try h.settle();
    try testing.expect(Arrival.opacity(&h).? < 0.1);
    try h.advance(50);
    try testing.expectApproxEqAbs(@as(f32, 0.5), Arrival.opacity(&h).?, 0.05);
    try h.advance(60);
    try testing.expectEqual(@as(f32, 1), Arrival.opacity(&h).?);
    try testing.expect(!h.window.needsFrame());

    v.get(app).?.hidden.set(app, true);
    try h.settle();
    try testing.expectEqual(@as(?f32, null), Arrival.opacity(&h));
    v.get(app).?.hidden.set(app, false);
    try h.settle();
    try testing.expect(Arrival.opacity(&h).? < 0.1);
    try h.advance(110);
    try testing.expectEqual(@as(f32, 1), Arrival.opacity(&h).?);
}

const Ring = struct {
    done: reactive.Signal(f32) = .init(0),

    const check_icon: @import("scene").Icon = .{ .parts = &.{.{ .d = "M5 12l5 5L20 7", .stroke = 2 }} };
    const draw = [_]style.Style.Keyframe{
        .{ .at = 0, .style = .{ .stroke_dashoffset = 24 } },
        .{ .at = 1, .style = .{ .stroke_dashoffset = 0 } },
    };
    const check: style.Style = .{
        .stroke_dasharray = &.{24},
        .animation = &.{.{ .keyframes = &draw, .ms = 400, .ease = .{ .easing = .linear }, .fill = .both }},
    };
    const ring: style.Style = .{
        .stroke_dasharray = &.{100},
        .transition = &.{.{ .props = .{ .dash_offset = true }, .ms = 800, .ease = .{ .easing = .linear } }},
    };

    pub fn render(self: *Ring, cx: *RenderCx) *Element {
        return ui.div(cx, .{})
            .child(ui.icon(cx, .{ .class = &.{&check} }, &check_icon, .px(24)))
            .child(ui.icon(cx, .{ .class = &.{&ring}, .style = .{ .stroke_dashoffset = 100 * (1 - self.done.get(cx)) } }, &check_icon, .px(24)));
    }
};

test "dash offsets animate in keyframes and transitions, and draw dashed strokes" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Ring, .{});
    var h: Headless = .init(app, v, .{ 100, 100 });
    defer h.deinit();
    try h.settle();
    const hits = &h.window.frame.hits;
    try testing.expectEqual(@as(f32, 24), hits.items[1].el.computed.stroke_dashoffset);
    try h.advance(200);
    try testing.expectEqual(@as(f32, 12), hits.items[1].el.computed.stroke_dashoffset);
    try testing.expectEqual(@as(f32, 100), hits.items[2].el.computed.stroke_dashoffset);
    v.get(app).?.done.set(app, 0.5);
    try h.settle();
    try h.advance(400);
    try testing.expectEqual(@as(f32, 75), hits.items[2].el.computed.stroke_dashoffset);
    try h.advance(400);
    try testing.expectEqual(@as(f32, 50), hits.items[2].el.computed.stroke_dashoffset);
    try testing.expect(!h.window.needsFrame());
}
