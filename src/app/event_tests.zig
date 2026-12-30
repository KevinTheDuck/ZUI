//! Events, focus, overlays and roles, from the window to the handlers.

const std = @import("std");
const core = @import("core");
const element = @import("element");
const reactive = @import("reactive");
const style = @import("style");
const text = @import("text");
const App = @import("App.zig");
const Headless = @import("Headless.zig");

const testing = std.testing;
const ui = element.ui;
const Element = element.Element;
const EventCx = App.EventCx;
const RenderCx = App.RenderCx;

const Listener = struct {
    log: [256]u8 = undefined,
    len: usize = 0,
    block_wheel: bool = true,
    scroll: element.Scroll = .{},

    fn note(self: *Listener, comptime f: []const u8, args: anytype) void {
        const out = std.fmt.bufPrint(self.log[self.len..], f ++ " ", args) catch return;
        self.len += out.len;
    }

    fn enter(self: *Listener, _: *element.MouseEvent, name: []const u8) void {
        self.note("enter:{s}", .{name});
    }
    fn leave(self: *Listener, _: *element.MouseEvent, name: []const u8) void {
        self.note("leave:{s}", .{name});
    }
    fn click(self: *Listener, _: *EventCx) void {
        self.note("click", .{});
    }
    fn menu(self: *Listener, e: *element.MouseEvent) void {
        self.note("menu:{d}", .{@as(i32, @intFromFloat(e.local[0]))});
    }
    fn wheel(self: *Listener, cx: *EventCx, e: *element.WheelEvent) void {
        _ = cx;
        self.note("wheel:{d}", .{@as(i32, @intFromFloat(e.dy))});
        if (self.block_wheel) e.preventScroll();
    }
    fn focus(self: *Listener, e: *element.FocusEvent, name: []const u8) void {
        self.note("focus:{s}:{}", .{ name, e.visible });
    }
    fn blur(self: *Listener, _: *element.FocusEvent, name: []const u8) void {
        self.note("blur:{s}", .{name});
    }

    fn seen(self: *Listener) []const u8 {
        defer self.len = 0;
        return self.log[0..self.len];
    }

    const box: style.Style = .{ .width = .px(100), .height = .px(100) };
    const inner: style.Style = .{ .width = .px(40), .height = .px(40) };
    const list: style.Style = .{ .width = .px(100), .height = .px(50), .overflow_y = .auto };
    const tall: style.Style = .{ .height = .px(500) };

    pub fn render(self: *Listener, cx: *RenderCx) *Element {
        return ui.div(cx, .{}).children(.{
            ui.div(cx, .{
                .class = &.{&box},
                .focus = .of("outer"),
                .on_mouse_enter = .on(cx, self, enter, .{"outer"}),
                .on_mouse_leave = .on(cx, self, leave, .{"outer"}),
                .on_click = .on(cx, self, click, .{}),
                .on_context_menu = .on(cx, self, menu, .{}),
                .on_focus = .on(cx, self, focus, .{"outer"}),
                .on_blur = .on(cx, self, blur, .{"outer"}),
            }).child(ui.div(cx, .{
                .class = &.{&inner},
                .focus = .of("inner"),
                .on_mouse_enter = .on(cx, self, enter, .{"inner"}),
                .on_mouse_leave = .on(cx, self, leave, .{"inner"}),
                .on_focus = .on(cx, self, focus, .{"inner"}),
            })),
            ui.div(cx, .{ .class = &.{&list}, .scroll = &self.scroll, .on_wheel = .on(cx, self, wheel, .{}) }).child(ui.div(cx, .{ .class = &.{&tall} })),
        });
    }
};

test "hover, focus, wheel and context menu events reach their elements" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Listener, .{});
    var h: Headless = .init(app, v, .{ 200, 200 });
    defer h.deinit();
    try h.settle();
    const l = v.get(app).?;

    // Into the inner box: the outer one is entered first.
    try h.move(10, 10);
    try testing.expectEqualStrings("enter:outer enter:inner ", l.seen());
    try h.move(80, 80);
    try testing.expectEqualStrings("leave:inner ", l.seen());
    // Out of the window: the rest leave.
    _ = try h.window.handle(.{ .mouse_left = 0 }, h.now_ms);
    try testing.expectEqualStrings("leave:outer ", l.seen());

    // A click focuses the outer box; the secondary button opens a menu and clicks nothing.
    try h.click(80, 80);
    try testing.expectEqualStrings("enter:outer focus:outer:false click ", l.seen());
    const right: core.event.Button = .{ .window = 0, .x = 70, .y = 70, .button = .right, .clicks = 1, .mods = .{} };
    _ = try h.window.handle(.{ .mouse_down = right }, h.now_ms);
    _ = try h.window.handle(.{ .mouse_up = right }, h.now_ms);
    try testing.expectEqualStrings("menu:70 ", l.seen());

    // Tab moves focus on: blur, then focus, shown as from the keyboard.
    try h.press("tab");
    try testing.expectEqualStrings("blur:outer focus:inner:true ", l.seen());

    // The wheel handler keeps the list from scrolling until it lets it.
    try h.wheel(50, 120, 1);
    try h.advance(300);
    try testing.expectEqualStrings("leave:outer wheel:120 ", l.seen());
    try testing.expectEqual(@as(f32, 0), l.scroll.offset[1]);
    l.block_wheel = false;
    try h.wheel(50, 120, 1);
    try h.advance(300);
    try testing.expect(l.scroll.offset[1] > 0);
}

/// Fits as many 20-px cells as its width holds, as an activity heatmap does: it
/// learns its width from `on_resize` and renders again.
const Fit = struct {
    cells: u32 = 1,
    told: u32 = 0,
    padded: bool = false,

    fn resized(self: *Fit, cx: *EventCx, e: *element.ResizeEvent) void {
        self.told += 1;
        self.cells = @intFromFloat(@floor(e.size[0] / 20));
        cx.notify();
    }

    const cell: style.Style = .{ .width = .px(20), .height = .px(20), .flex_shrink = 0 };

    pub fn render(self: *Fit, cx: *RenderCx) *Element {
        const row = ui.div(cx, .{
            .style = .{ .display = .flex, .padding = .{ .left = .px(if (self.padded) 30 else 10), .right = .px(10) }, .border = .{ .width = .px(2) } },
            .on_resize = .on(cx, self, resized, .{}),
        });
        for (0..self.cells) |_| row.add(ui.div(cx, .{ .class = &.{&cell} }));
        return ui.div(cx, .{}).child(row);
    }
};

/// A page with keys of its own under a bar that leaves the focus on it.
const Tool = struct {
    clicks: u32 = 0,
    typed: u32 = 0,

    fn click(self: *Tool) void {
        self.clicks += 1;
    }
    fn key(self: *Tool, _: *element.KeyEvent) void {
        self.typed += 1;
    }
    fn keep(_: *Tool, e: *element.MouseEvent) void {
        e.keepFocus();
    }

    pub fn render(self: *Tool, cx: *RenderCx) *Element {
        const box: style.Style = .{ .width = .px(100), .height = .px(40) };
        return ui.col(cx, .{}).children(.{
            ui.div(cx, .{ .on_mouse_down = .on0(cx, self, keep) }).child(ui.button(cx, .{ .style = box, .focus = .of("tool"), .on_click = .on0(cx, self, click) })),
            ui.button(cx, .{ .style = box, .focus = .of("other"), .on_click = .on0(cx, self, click) }),
            ui.div(cx, .{ .style = box, .focus = .of("page"), .on_key_down = .on0(cx, self, key) }),
        });
    }
};

test "a button in a bar that keeps the focus is clicked without taking it" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Tool, .{});
    var h: Headless = .init(app, v, .{ 100, 120 });
    defer h.deinit();
    try h.settle();
    const tool = v.get(app).?;
    try h.click(10, 100);
    try h.click(10, 10);
    try h.press("space");
    try testing.expectEqual(1, tool.clicks);
    try testing.expectEqual(1, tool.typed);

    try h.click(10, 50);
    try h.press("space");
    try testing.expectEqual(3, tool.clicks);
    try testing.expectEqual(1, tool.typed);
    try h.press("shift-tab");
    try h.press("space");
    try testing.expectEqual(4, tool.clicks);
}

test "a box told its content width renders as many cells as fit, and is told again only when it changes" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Fit, .{});
    var h: Headless = .init(app, v, .{ 224, 100 });
    defer h.deinit();
    try h.settle();
    const f = v.get(app).?;
    // 224 less 2 × 2 border and 2 × 10 padding is 200: ten cells, told once.
    try testing.expectEqual(@as(u32, 10), f.cells);
    try testing.expectEqual(@as(u32, 1), f.told);
    try h.advance(16);
    try testing.expectEqual(@as(u32, 1), f.told);

    h.window.resize(.{ 284, 100 }, 1);
    try h.settle();
    try testing.expectEqual(@as(u32, 13), f.cells);
    try testing.expectEqual(@as(u32, 2), f.told);

    // Padding changes the content box though the border box stays.
    f.padded = true;
    v.notify(app);
    try h.settle();
    try testing.expectEqual(@as(u32, 12), f.cells);
    try testing.expectEqual(@as(u32, 3), f.told);
}

const Hidden = struct {
    clicks: u32 = 0,

    fn click(self: *Hidden, _: *element.MouseEvent) void {
        self.clicks += 1;
    }

    const box: style.Style = .{ .width = .px(100), .height = .px(100), .visibility = .hidden };
    const again: style.Style = .{ .width = .px(20), .height = .px(20), .visibility = .visible };
    // Half size, from the top-left corner: it covers 0..50 on each axis.
    const corner: style.Style = .{ .width = .px(100), .height = .px(100), .transform = .scale(0.5), .transform_origin = .{ .pct(0), .pct(0) } };

    pub fn render(self: *Hidden, cx: *RenderCx) *Element {
        return ui.div(cx, .{}).children(.{
            ui.div(cx, .{ .class = &.{&box}, .on_click = .on(cx, self, click, .{}) }).child(ui.div(cx, .{ .class = &.{&again}, .on_click = .on(cx, self, click, .{}) })),
            ui.div(cx, .{ .class = &.{&corner}, .on_click = .on(cx, self, click, .{}) }),
        });
    }
};

test "hidden boxes keep their place but take no clicks; children may show again; origins move transforms" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Hidden, .{});
    var h: Headless = .init(app, v, .{ 200, 300 });
    defer h.deinit();
    try h.settle();
    const state = v.get(app).?;
    // The root, the child shown again and the scaled box.
    try testing.expectEqual(@as(usize, 3), h.window.frame.hits.items.len);
    try h.click(50, 50);
    try testing.expectEqual(@as(u32, 0), state.clicks);
    // The child, which bubbles past its hidden parent.
    try h.click(10, 10);
    try testing.expectEqual(@as(u32, 1), state.clicks);
    // The scaled box is below the hidden one, and keeps its top-left corner.
    try h.click(10, 110);
    try testing.expectEqual(@as(u32, 2), state.clicks);
    try h.click(60, 160);
    try testing.expectEqual(@as(u32, 2), state.clicks);
}

test "EventCx and cx.on bind clicks, bound args, and actions with notify and focus" {
    const Ping = struct { delta: u32 };
    const Widget = struct {
        count: u32 = 0,
        last_key: u32 = 0,

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{
                .key_context = "Widget",
                .on_key_down = .on0(cx, self, onKey),
                .actions = &.{.on0(cx, self, onPing)},
            })
                .child(ui.div(cx, .{
                    .focus = .of("btn"),
                    .style = .{ .width = .px(50 + @as(f32, @floatFromInt(self.count))), .height = .px(20) },
                    .on_click = .on(cx, self, onClick, .{@as(u32, 3)}),
                }))
                .child(ui.div(cx, .{ .focus = .of("other"), .style = .{ .width = .px(20), .height = .px(20) } }));
        }

        fn onClick(self: *@This(), cx: *EventCx, add_n: u32) void {
            self.count += add_n;
            cx.focus(.of("other"));
            cx.notify();
        }

        fn onKey(self: *@This(), cx: *EventCx, e: *element.KeyEvent) void {
            self.last_key = @backingInt(e.code);
            cx.notify();
        }

        fn onPing(self: *@This(), cx: *EventCx, a: *const Ping) void {
            self.count += a.delta;
            cx.notify();
        }
    };

    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    try app.keymap.bind("p", .of(Ping{ .delta = 5 }), "Widget");
    const v = try app.view(Widget, .{});
    var h: Headless = .init(app, v, .{ 200, 100 });
    defer h.deinit();
    try h.settle();

    try h.click(10, 10);
    try testing.expectEqual(@as(u32, 3), v.get(app).?.count);
    try testing.expectEqual(Element.Key.of("other"), h.window.input.focused);

    try h.press("a");
    try testing.expectEqual(@backingInt(core.event.KeyCode.char('a')), v.get(app).?.last_key);

    try h.press("p");
    try testing.expectEqual(@as(u32, 8), v.get(app).?.count);
}

test "cx.on0 binds key_up, text_input, text_editing, dropped files and post-paint focus queues IME" {
    const Field = struct {
        focused: bool = false,
        key_ups: u32 = 0,
        last_key: ?core.event.KeyCode = null,
        text_calls: u32 = 0,
        last_text: [16]u8 = undefined,
        last_text_len: usize = 0,
        edit_calls: u32 = 0,
        edit_start: i32 = -1,
        edit_length: i32 = -1,
        drop_calls: u32 = 0,
        drop_path: [32]u8 = undefined,
        drop_path_len: usize = 0,

        fn onFocus(self: *@This(), cx: *EventCx, _: *element.FocusEvent) void {
            self.focused = true;
            cx.startTextInput();
            cx.setTextInputArea(.{ .x = 0, .y = 0, .w = 120, .h = 32, .cursor = 2 });
        }
        fn onBlur(self: *@This(), cx: *EventCx, _: *element.FocusEvent) void {
            self.focused = false;
            cx.stopTextInput();
        }
        fn onKeyUp(self: *@This(), e: *element.KeyEvent) void {
            self.key_ups += 1;
            self.last_key = e.code;
        }
        fn onTextInput(self: *@This(), e: *element.TextInputEvent) void {
            self.text_calls += 1;
            const n = @min(e.text.len, self.last_text.len);
            @memcpy(self.last_text[0..n], e.text[0..n]);
            self.last_text_len = n;
        }
        fn onTextEditing(self: *@This(), e: *element.TextEditingEvent) void {
            self.edit_calls += 1;
            self.edit_start = e.start;
            self.edit_length = e.length;
        }
        fn onDrop(self: *@This(), d: *const element.dragging.Drop(element.dragging.Files)) void {
            const path = d.item.paths[0];
            self.drop_calls += 1;
            const n = @min(path.len, self.drop_path.len);
            @memcpy(self.drop_path[0..n], path[0..n]);
            self.drop_path_len = n;
        }
        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{
                .focus = .of("field"),
                .style = .{ .width = .px(120), .height = .px(40) },
                .on_focus = .on0(cx, self, onFocus),
                .on_blur = .on0(cx, self, onBlur),
                .on_key_up = .on0(cx, self, onKeyUp),
                .on_text_input = .on0(cx, self, onTextInput),
                .on_text_editing = .on0(cx, self, onTextEditing),
                .drops = &.{.on0(cx, self, onDrop)},
            });
        }
    };

    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Field, .{});
    var h: Headless = .init(app, v, .{ 200, 100 });
    defer h.deinit();
    try h.settle();

    // Post-paint focus in `Window.draw()` runs `on_focus`, queueing IME startup & area.
    h.window.input.focus(.of("field"));
    h.window.dirty = true;
    try h.settle();
    const st = v.get(app).?;
    try testing.expect(st.focused);
    try testing.expectEqual(@as(?bool, true), h.window.pending.text_input);
    try testing.expectEqual(@as(i32, 120), h.window.pending.text_input_area.?.w);

    try h.textInput("hello");
    try testing.expectEqual(@as(u32, 1), st.text_calls);
    try testing.expectEqualStrings("hello", st.last_text[0..st.last_text_len]);

    try h.textEditing("ni", 0, 2);
    try testing.expectEqual(@as(u32, 1), st.edit_calls);
    try testing.expectEqual(@as(i32, 0), st.edit_start);
    try testing.expectEqual(@as(i32, 2), st.edit_length);

    try h.keyUp("a");
    try testing.expectEqual(@as(u32, 1), st.key_ups);
    try testing.expectEqual(@as(?core.event.KeyCode, core.event.KeyCode.char('a')), st.last_key);

    try h.dropFiles(20, 20, &.{"/tmp/demo.txt"});
    try testing.expectEqual(@as(u32, 1), st.drop_calls);
    try testing.expectEqualStrings("/tmp/demo.txt", st.drop_path[0..st.drop_path_len]);

    h.window.input.blur();
    h.window.dirty = true;
    try h.settle();
    try testing.expect(!st.focused);
    try testing.expectEqual(@as(?bool, false), h.window.pending.text_input);
}

test "an overlay sits beside its anchor above everything, outside its clip, and dismisses on a press outside or Escape" {
    const Pop = struct {
        open: bool = true,
        sub_open: bool = true,
        dismissed: u32 = 0,
        sub_dismissed: u32 = 0,
        reason: ?element.DismissEvent.Reason = null,
        inside: u32 = 0,

        const fill: style.Style = .{ .width = .pct(100), .height = .pct(100) };
        const clip: style.Style = .{ .position = .absolute, .inset = .{ .left = .px(20), .top = .px(250) }, .width = .px(100), .height = .px(40), .overflow = .hidden };
        const button: style.Style = .{ .width = .px(60), .height = .px(20) };
        const menu: style.Style = .{ .width = .px(120), .height = .px(80) };
        const sub: style.Style = .{ .width = .px(60), .height = .px(40) };
        const cover: style.Style = .{ .position = .absolute, .z = 10, .inset = .{ .left = .px(0), .top = .px(150) }, .width = .px(400), .height = .px(90) };

        fn toggle(self: *@This(), cx: *EventCx) void {
            self.open = !self.open;
            cx.notify();
        }
        fn dismiss(self: *@This(), cx: *EventCx, e: *element.DismissEvent) void {
            self.dismissed += 1;
            self.reason = e.reason;
            self.open = false;
            cx.notify();
        }
        fn dismissSub(self: *@This(), cx: *EventCx, e: *element.DismissEvent) void {
            self.sub_dismissed += 1;
            self.reason = e.reason;
            self.sub_open = false;
            cx.notify();
        }
        fn press(self: *@This(), _: *element.MouseEvent) void {
            self.inside += 1;
        }
        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{ .style = fill }).children(.{
                ui.div(cx, .{ .style = clip }).child(ui.div(cx, .{ .style = button, .on_click = .on0(cx, self, toggle) }).child(if (self.open)
                    ui.div(cx, .{ .key = .of("menu"), .overlay = .{ .gap = .px(4), .margin = .px(8) }, .style = menu, .on_dismiss = .on0(cx, self, dismiss), .on_mouse_down = .on0(cx, self, press) })
                        .child(if (self.sub_open) ui.div(cx, .{ .key = .of("sub"), .overlay = .{ .side = .right }, .style = sub, .on_dismiss = .on0(cx, self, dismissSub) }) else null)
                else
                    null)),
                ui.div(cx, .{ .style = cover }),
            });
        }
    };

    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Pop, .{});
    const s = v.get(app).?;
    var h: Headless = .init(app, v, .{ 400, 300 });
    defer h.deinit();
    try h.settle();

    // No room below the button at y 250: above it, outside the clip box and over the cover.
    const frame = &h.window.frame;
    try testing.expectEqual(@as(usize, 2), frame.overlay_hits.items.len);
    const menu_hit = frame.hits.items[frame.overlay_hits.items[0]];
    try testing.expectEqual(@import("scene").Bounds{ .x = 20, .y = 166, .w = 120, .h = 80 }, menu_hit.el.bounds);
    try testing.expectEqual(@as(?@import("scene").Bounds, null), menu_hit.clip);
    try testing.expectEqual(@import("scene").Bounds{ .x = 140, .y = 166, .w = 60, .h = 40 }, frame.hits.items[frame.overlay_hits.items[1]].el.bounds);
    try testing.expectEqual(menu_hit.el, frame.hits.items[frame.hitTest(50, 200).?].el);

    // A press in the submenu is inside both, and the menu is the submenu's anchor: neither
    // press closes anything. The submenu's press stays in it; the menu hears its own.
    try h.click(150, 180);
    try testing.expectEqual(@as(u32, 0), s.inside);
    try h.click(50, 200);
    try testing.expectEqual(@as(u32, 0), s.dismissed);
    try testing.expectEqual(@as(u32, 0), s.sub_dismissed);
    try testing.expectEqual(@as(u32, 1), s.inside);

    // Escape goes to the topmost; a press outside closes the rest.
    try h.press("escape");
    try testing.expectEqual(@as(u32, 1), s.sub_dismissed);
    try testing.expectEqual(@as(usize, 1), h.window.frame.overlay_hits.items.len);
    try testing.expectEqual(element.DismissEvent.Reason.escape, s.reason.?);
    try testing.expectEqual(@as(u32, 0), s.dismissed);
    try h.click(300, 50);
    try testing.expectEqual(@as(u32, 1), s.dismissed);
    try testing.expectEqual(element.DismissEvent.Reason.outside_press, s.reason.?);
    try testing.expectEqual(@as(usize, 0), h.window.frame.overlay_hits.items.len);

    // A click in the menu stays in it: the button under it in the tree does not hear it.
    try h.click(30, 255);
    try testing.expect(s.open);
    try h.click(50, 200);
    try testing.expect(s.open);
    try h.click(300, 50);
    try testing.expect(!s.open);

    // The anchor is not outside: its own click toggles the menu, once.
    try h.click(30, 255);
    try testing.expect(s.open);
    try h.click(30, 255);
    try testing.expect(!s.open);
    try testing.expectEqual(@as(u32, 2), s.dismissed);
}

test "an overlay at a point flips at the window's edges; one on the window goes where its insets say" {
    const Layers = struct {
        const fill: style.Style = .{ .width = .pct(100), .height = .pct(100), .overflow = .hidden };
        const menu: style.Style = .{ .width = .px(120), .height = .px(60) };
        const toast: style.Style = .{ .inset = .{ .right = .px(16), .bottom = .px(16) }, .width = .px(100), .height = .px(30) };

        pub fn render(_: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{ .style = fill }).children(.{
                ui.div(cx, .{ .overlay = .{ .anchor = .{ .point = .{ 390, 290 } } }, .style = menu }),
                ui.div(cx, .{ .overlay = .{ .anchor = .window }, .style = toast }),
            });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    var h: Headless = .init(app, try app.view(Layers, .{}), .{ 400, 300 });
    defer h.deinit();
    try h.settle();
    const f = &h.window.frame;
    try testing.expectEqual(@import("scene").Bounds{ .x = 270, .y = 230, .w = 120, .h = 60 }, f.hits.items[f.overlay_hits.items[0]].el.bounds);
    try testing.expectEqual(@import("scene").Bounds{ .x = 284, .y = 254, .w = 100, .h = 30 }, f.hits.items[f.overlay_hits.items[1]].el.bounds);
}

test "a handler with no event parameter binds to any event field" {
    const Box = struct {
        closed: u32 = 0,
        focused: u32 = 0,
        picked: u32 = 0,

        const fill: style.Style = .{ .width = .pct(100), .height = .pct(100) };
        const small: style.Style = .{ .width = .px(40), .height = .px(40) };
        const corner: style.Style = .{ .inset = .{ .right = .px(0), .bottom = .px(0) }, .width = .px(40), .height = .px(40) };

        fn close(self: *@This(), cx: *EventCx) void {
            self.closed += 1;
            cx.notify();
        }
        fn focus(self: *@This()) void {
            self.focused += 1;
        }
        fn pick(self: *@This(), _: *EventCx, n: u32) void {
            self.picked = n;
        }
        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{ .style = fill }).children(.{
                ui.div(cx, .{ .style = small, .focus = .of("f"), .on_focus = .on0(cx, self, focus), .on_click = .on(cx, self, pick, .{@as(u32, 7)}) }),
                ui.div(cx, .{ .overlay = .{ .anchor = .window }, .style = corner, .on_dismiss = .on0(cx, self, close) }),
            });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Box, .{});
    const b = v.get(app).?;
    var h: Headless = .init(app, v, .{ 200, 200 });
    defer h.deinit();
    try h.settle();
    try h.click(20, 20);
    try testing.expectEqual(@as(u32, 1), b.focused);
    try testing.expectEqual(@as(u32, 7), b.picked);
    try testing.expectEqual(@as(u32, 1), b.closed);
    try h.press("escape");
    try testing.expectEqual(@as(u32, 2), b.closed);
}

test "roles: controls take focus, Enter and Space click them, arrows move in a group, Tab stops once in it" {
    const Controls = struct {
        saved: u32 = 0,
        size: u32 = 1,
        wrap: bool = false,
        after: u32 = 0,

        const row: style.Style = .{ .display = .flex, .gap = .px(4) };
        const cell: style.Style = .{ .width = .px(40), .height = .px(20) };

        fn save(self: *@This()) void {
            self.saved += 1;
        }
        fn pick(self: *@This(), cx: *EventCx, i: u32) void {
            self.size = i;
            cx.notify();
        }
        fn toggleWrap(self: *@This(), cx: *EventCx) void {
            self.wrap = !self.wrap;
            cx.notify();
        }
        fn last(self: *@This()) void {
            self.after += 1;
        }
        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            const sizes = ui.div(cx, .{ .style = row, .a11y = .{ .role = .radio_group, .label = "Size" } });
            for (0..3) |i| sizes.add(ui.div(cx, .{ .style = cell, .selected = self.size == i, .a11y = .{ .role = .radio }, .on_click = .on(cx, self, pick, .{@as(u32, @intCast(i))}) }));
            return ui.div(cx, .{ .style = row }).children(.{
                ui.button(cx, .{ .style = cell, .on_click = .on0(cx, self, save) }),
                sizes,
                ui.div(cx, .{ .style = cell, .a11y = .{ .role = .checkbox, .label = "Wrap", .toggled = if (self.wrap) .on else .off }, .on_click = .on0(cx, self, toggleWrap) }),
                ui.button(cx, .{ .style = cell, .on_click = .on0(cx, self, last) }),
            });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Controls, .{});
    const p = v.get(app).?;
    var h: Headless = .init(app, v, .{ 400, 100 });
    defer h.deinit();
    try h.settle();

    try h.press("tab enter space");
    try testing.expectEqual(@as(u32, 2), p.saved);
    // Tab goes to the picked radio, not the first; arrows pick the next, wrapping.
    try h.press("tab space");
    try testing.expectEqual(@as(u32, 1), p.size);
    try h.press("right");
    try testing.expectEqual(@as(u32, 2), p.size);
    try h.press("right");
    try testing.expectEqual(@as(u32, 0), p.size);
    try h.press("end");
    try testing.expectEqual(@as(u32, 2), p.size);
    // Out of the group in one Tab; Space checks, Enter does not. Held, it checks once.
    try h.press("tab space");
    try testing.expect(p.wrap);
    _ = try h.window.handle(.{ .key_down = .{ .window = 0, .code = .char(' '), .mods = .{}, .repeat = true } }, h.now_ms);
    try testing.expect(p.wrap);
    try h.press("enter");
    try testing.expect(p.wrap);
    try h.press("tab enter");
    try testing.expectEqual(@as(u32, 1), p.after);
    try h.press("shift-tab shift-tab");
    try h.press("space");
    try testing.expectEqual(@as(u32, 2), p.size);

    const dump = try h.dumpAlloc(testing.allocator);
    defer testing.allocator.free(dump);
    try testing.expect(std.mem.indexOf(u8, dump, "[radio_group \"Size\"]") != null);
    try testing.expect(std.mem.indexOf(u8, dump, "[checkbox \"Wrap\" on]") != null);
}

/// What a pointer and a caret meet: inputs, links, fixed boxes and overlays, some of them in
/// boxes that are turned, scaled or scrolled.
const Places = struct {
    tabbed: text.Field = .{},
    notes: text.Field = .{},
    link: u32 = 0,
    scroll: element.Scroll = .{},

    pub fn deinit(self: *Places, app: *App) void {
        self.tabbed.deinit(app);
        self.notes.deinit(app);
    }

    fn linked(self: *Places, e: *element.LinkEvent) void {
        self.link = e.link;
    }

    const at = struct {
        fn f(x: f32, y: f32, w: f32, h: f32) style.Style {
            return .{ .position = .absolute, .inset = .{ .left = .px(x), .top = .px(y) }, .width = .px(w), .height = .px(h) };
        }
    }.f;

    pub fn render(self: *Places, cx: *RenderCx) *Element {
        var scaled = at(0, 100, 400, 40);
        scaled.transform = .scale(0.5);
        scaled.transform_origin = .{ .px(0), .px(0) };
        var scroller = at(0, 200, 300, 100);
        scroller.overflow_y = .auto;
        return ui.div(cx, .{ .style = .{ .height = .pct(100) } }).children(.{
            ui.input(cx, .{ .key = .of("tabbed"), .style = at(0, 0, 300, 30) }, &self.tabbed),
            ui.div(cx, .{ .style = at(0, 40, 400, 30) }).child(ui.rich(cx, .{ .style = .{ .text_align = .center }, .on_link = .on(cx, self, linked, .{}) }, &.{.{ .text = "ClickMe", .link = 7 }})),
            ui.div(cx, .{ .key = .of("scaled"), .style = scaled }).children(.{
                ui.rich(cx, .{ .on_link = .on(cx, self, linked, .{}) }, &.{.{ .text = "Small", .link = 9 }}),
                ui.div(cx, .{ .key = .of("menu"), .overlay = .{ .anchor = .parent, .side = .bottom, .alignment = .start, .gap = .px(0) }, .style = .{ .width = .px(50), .height = .px(20) } }),
                ui.div(cx, .{ .key = .of("sheet"), .overlay = .{ .anchor = .window }, .style = .{ .width = .px(80), .height = .px(60), .inset = .{ .right = .px(0), .bottom = .px(0) } } }),
            }),
            ui.div(cx, .{ .key = .of("scroller"), .scroll = &self.scroll, .style = scroller }).children(.{
                ui.div(cx, .{ .style = .{ .height = .px(1000) } }).child(ui.div(cx, .{ .key = .of("outer"), .style = fixed(500, 20) }).child(ui.div(cx, .{ .key = .of("nested"), .style = fixed(510, 30) }))),
            }),
            ui.div(cx, .{ .style = at(320, 200, 120, 200) }).child(ui.textArea(cx, .{ .key = .of("notes"), .style = .{ .field_sizing = .content } }, &self.notes)),
        });
    }

    fn fixed(x: f32, y: f32) style.Style {
        return .{ .position = .fixed, .inset = .{ .left = .px(x), .top = .px(y) }, .width = .px(10), .height = .px(10) };
    }

    fn boxOf(h: *const Headless, key: []const u8) ?@import("scene").Bounds {
        for (h.window.frame.hits.items) |hit| if (hit.el.key == Element.Key.of(key)) return hit.el.bounds;
        return null;
    }
};

test "pointer, carets, fixed boxes and overlays are where they show" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Places, .{});
    const p = v.get(app).?;
    try p.tabbed.set(app, "a\t\u{65e5}b");
    try p.notes.set(app, "several words that do not fit on one line of a narrow box");
    var h: Headless = .init(app, v, .{ 600, 400 });
    defer h.deinit();
    try h.settle();

    // Pressed inside the tab, then typed: beside it, never inside the character after it.
    for ([_]f32{ 10, 16, 24, 32, 40, 48 }) |x| {
        try h.click(x, 15);
        try h.textInput("x");
        try testing.expect(std.unicode.utf8ValidateSlice(p.tabbed.text()));
    }

    // A centered link is where its text is, and one in a scaled box where it is scaled to.
    try h.click(15, 50);
    try testing.expectEqual(@as(u32, 0), p.link);
    try h.click(200, 50);
    try testing.expectEqual(@as(u32, 7), p.link);
    try h.click(10, 105);
    try testing.expectEqual(@as(u32, 9), p.link);

    // Overlays: under the scaled box as it shows, and against the window.
    const menu = Places.boxOf(&h, "menu").?;
    try testing.expectEqual([2]f32{ 0, 120 }, .{ menu.x, menu.y });
    const sheet = Places.boxOf(&h, "sheet").?;
    try testing.expectEqual([2]f32{ 520, 340 }, .{ sheet.x, sheet.y });

    // Fixed boxes stay put, one in the other, as what they are in scrolls.
    p.scroll.to(0, 200);
    v.notify(app);
    try h.settle();
    try testing.expectEqual(@as(f32, 200), p.scroll.offset[1]);
    try testing.expectEqual(@as(f32, 20), Places.boxOf(&h, "outer").?.y);
    try testing.expectEqual(@as(f32, 30), Places.boxOf(&h, "nested").?.y);

    // A text area sized by its content wraps in the room it has.
    const notes = Places.boxOf(&h, "notes").?;
    try testing.expect(notes.w <= 120 and notes.h > 40);
}

test "a menu in a box scaled to nothing still shows, and motion that ends as its box goes is told" {
    const Screen = struct {
        gone: reactive.Signal(bool) = .init(false),
        ended: u32 = 0,

        fn end(self: *@This()) void {
            self.ended += 1;
        }
        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            const gone = self.gone.get(cx);
            return ui.div(cx, .{}).children(.{
                ui.div(cx, .{ .style = .{ .transform = .scale(0) } }).child(
                    ui.div(cx, .{}).child(ui.div(cx, .{ .key = .of("menu"), .overlay = .{ .anchor = .window }, .style = .{ .width = .px(50), .height = .px(20) } })),
                ),
                ui.div(cx, .{
                    .on_transition_end = .on0(cx, self, end),
                    .style = .{
                        .opacity = if (gone) 0 else 1,
                        .visibility = if (gone) .hidden else .visible,
                        .transition = &.{.{ .ms = 100, .props = .{ .opacity = true, .visibility = true } }},
                    },
                }),
            });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Screen, .{});
    var h: Headless = .init(app, v, .{ 200, 200 });
    defer h.deinit();
    try h.settle();
    try testing.expectEqual(@as(usize, 1), h.window.frame.overlay_hits.items.len);
    v.get(app).?.gone.set(app, true);
    try h.settle();
    try h.advance(150);
    try testing.expect(v.get(app).?.ended > 0);
}

test "scroll bars answer where they show, under no overlay; keys bound to nothing here scroll; AltGr types" {
    const Lost = struct {};
    const Screen = struct {
        scroll: element.Scroll = .{},
        field: text.Field = .{},
        menu: bool = false,
        form: bool = true,

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            // Half size from the corner: 200 by 100 shows in 100 by 50.
            const box = ui.div(cx, .{ .scroll = &self.scroll, .focus = .of("box"), .style = .{
                .width = .px(200),
                .height = .px(100),
                .overflow_y = .scroll,
                .transform = .scale(0.5),
                .transform_origin = .{ .pct(0), .pct(0) },
            } }).child(ui.div(cx, .{ .style = .{ .height = .px(400) } }));
            if (self.menu) box.add(ui.div(cx, .{ .overlay = .{ .anchor = .{ .point = .{ 60, 0 } } }, .style = .{ .width = .px(60), .height = .px(60) } }));
            return ui.div(cx, .{}).children(.{ box, if (self.form) ui.input(cx, .{ .focus = .of("field") }, &self.field) else null });
        }
        pub fn deinit(self: *@This(), a: *App) void {
            self.field.deinit(a.gpa);
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    try app.keymap.bind("pagedown", .of(Lost{}), "");
    try app.keymap.bind("alt-q", .of(Lost{}), "");
    const v = try app.view(Screen, .{});
    const p = v.get(app).?;
    var h: Headless = .init(app, v, .{ 300, 200 });
    defer h.deinit();
    h.window.input.smooth_scroll = false;
    try h.settle();
    try testing.expectEqual(@as(f32, 300), p.scroll.max[1]);

    // The bar shows at the right of the 100 px, where dragging its thumb to the end scrolls to it.
    try h.pointer(97, 6, 1, .{}, .{ 97, 60 });
    try testing.expectEqual(@as(f32, 300), p.scroll.offset[1]);
    p.scroll.to(0, 0);
    p.menu = true;
    v.notify(app);
    try h.settle();
    try h.pointer(97, 6, 1, .{}, .{ 97, 60 });
    try testing.expectEqual(@as(f32, 0), p.scroll.offset[1]);

    p.menu = false;
    v.notify(app);
    try h.settle();
    h.window.input.focus(.of("box"));
    try h.settle();
    try h.press("pagedown");
    try testing.expect(p.scroll.offset[1] > 0);

    // The key is no shortcut there: its text comes on its own.
    h.window.input.focus(.of("field"));
    try h.settle();
    _ = try h.window.handle(.{ .key_down = .{ .window = 0, .code = .char('q'), .mods = .{ .alt = true }, .repeat = false, .typed = true } }, h.now_ms);
    try h.textInput("@");
    try testing.expectEqualStrings("@", p.field.text());
    // Gone, the input leaves no caret blinking.
    try testing.expect(h.window.input.caret_gid != 0);
    p.form = false;
    v.notify(app);
    try h.settle();
    try testing.expectEqual(@as(u64, 0), h.window.input.caret_gid);
}

test "a window scrolls to what spills from a page as tall as it is, over the page's color" {
    const Page = struct {
        clicked: ?usize = null,
        clips: bool = false,
        rows: usize = 12,

        fn click(self: *@This(), _: *App.EventCx, i: usize) void {
            self.clicked = i;
        }
        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            const rows = ui.div(cx, .{});
            for (0..self.rows) |i| rows.add(ui.div(cx, .{ .style = .{ .height = .px(50) }, .on_click = .on(cx, self, click, .{i}) }));
            return ui.div(cx, .{ .style = .{
                .height = .pct(100),
                .padding = .px(24),
                .background = .hex("#ff0000"),
                .overflow = if (self.clips) .hidden else null,
            } }).child(ui.div(cx, .{ .style = .{ .height = .pct(100) } }).child(rows));
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Page, .{});
    const p = v.get(app).?;
    var h: Headless = .init(app, v, .{ 300, 200 });
    defer h.deinit();
    h.window.input.smooth_scroll = false;
    try h.settle();
    const port = &h.window.frame.viewport;
    try testing.expectEqual([2]bool{ false, true }, port.bars);
    try testing.expectEqual([2]f32{ 0, 24 + 600 - 200 }, port.max);

    try h.wheel(50, 50, 100);
    try testing.expectEqual(port.max[1], port.offset[1]);
    try h.click(50, 190);
    try testing.expectEqual(@as(?usize, 11), p.clicked);
    var red: f32 = 0;
    for (h.window.scene.quads.items) |q| if (q.background.r > 0.9 and q.background.g < 0.1 and q.background.a > 0.9 and q.bounds.y + q.bounds.h >= 200) {
        red = @max(red, q.bounds.h);
    };
    try testing.expectEqual(@as(f32, 200), red);

    // What fits again has no bar.
    p.rows = 3;
    v.notify(app);
    try h.settle();
    try testing.expectEqual([2]bool{ false, false }, port.bars);
    try testing.expectEqual([2]f32{ 0, 0 }, port.offset);

    p.rows = 12;
    p.clips = true;
    v.notify(app);
    try h.settle();
    try testing.expectEqual([2]bool{ false, false }, port.bars);
}

test "a box does not scroll by less than layout rounds" {
    const Page = struct {
        scroll: element.Scroll = .{},

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{ .scroll = &self.scroll, .style = .{ .width = .px(100), .height = .px(100), .overflow = .auto } })
                .child(ui.div(cx, .{ .style = .{ .width = .px(100.3), .height = .px(100.3) } }));
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Page, .{});
    var h: Headless = .init(app, v, .{ 300, 200 });
    defer h.deinit();
    try h.settle();
    try testing.expectEqual([2]f32{ 0, 0 }, v.get(app).?.scroll.max);
}

test "Escape closes what is open before it runs what is bound to it behind that, but not in it" {
    const Undo = struct {};
    const Page = struct {
        open: bool = true,
        inside: u32 = 0,
        behind: u32 = 0,

        fn close(self: *@This(), cx: *EventCx) void {
            self.open = false;
            cx.notify();
        }
        fn within(self: *@This(), _: *EventCx, _: *const Undo) void {
            self.inside += 1;
        }
        fn back(self: *@This(), _: *EventCx, _: *const Undo) void {
            self.behind += 1;
        }
        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{ .style = .{ .width = .pct(100), .height = .pct(100) }, .focus = .of("page"), .actions = &.{.on0(cx, self, back)} }).child(
                if (self.open) ui.div(cx, .{ .overlay = .{ .anchor = .window }, .style = .{ .width = .px(100), .height = .px(100) }, .on_dismiss = .on0(cx, self, close) }).child(
                    ui.div(cx, .{ .style = .{ .width = .px(50), .height = .px(50) }, .focus = .of("editor"), .actions = &.{.on0(cx, self, @This().within)} }),
                ) else null,
            );
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    try app.keymap.bind("escape", .of(Undo{}), "");
    const v = try app.view(Page, .{});
    const p = v.get(app).?;
    var h: Headless = .init(app, v, .{ 300, 200 });
    defer h.deinit();
    try h.settle();

    try h.click(20, 20);
    try h.press("escape");
    try testing.expectEqual(1, p.inside);
    try testing.expect(p.open);
    h.window.input.focus(.of("page"));
    try h.press("escape");
    try testing.expect(!p.open);
    try testing.expectEqual(0, p.behind);
    try h.press("escape");
    try testing.expectEqual(1, p.behind);
}
