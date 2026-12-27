//! Text on the screen: laid out, selected and typed.

const std = @import("std");
const core = @import("core");
const element = @import("element");
const style = @import("style");
const text = @import("text");
const builtin = @import("builtin");
const App = @import("App.zig");
const Headless = @import("Headless.zig");

const testing = std.testing;
const ui = element.ui;
const Element = element.Element;
const EventCx = App.EventCx;
const RenderCx = App.RenderCx;

/// Key caps: text in its own flex box, centered as the browser centers its anonymous item.
const Caps = struct {
    const cap: style.Style = .{ .display = .inline_flex, .align_items = .center, .justify_content = .center, .width = .px(60), .height = .px(40) };
    const top: style.Style = .{ .display = .flex, .width = .px(60), .height = .px(40) };

    pub fn render(_: *Caps, cx: *RenderCx) *Element {
        return ui.div(cx, .{}).children(.{
            ui.text(cx, .{ .class = &.{&cap} }, "F"),
            ui.text(cx, .{ .class = &.{&top} }, "F"),
        });
    }
};

test "text in a flex box of its own is centered by the box's alignment" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Caps, .{});
    var h: Headless = .init(app, v, .{ 200, 100 });
    defer h.deinit();
    try h.settle();
    var found: [2]?[3]f32 = .{ null, null };
    var n: usize = 0;
    for (h.window.frame.hits.items) |hit| if (hit.el.kind == .text) {
        found[n] = hit.text_at;
        n += 1;
    };
    const centered = found[0].?;
    const stretched = found[1].?;
    // Centered both ways in the first box, at the top: the line's own width, and as far from
    // its top as from its bottom.
    try testing.expect(centered[0] > 20 and centered[2] < 20);
    try testing.expect(centered[1] > 5);
    // In the second, below it, the defaults keep the text at the top-left, its own width.
    try testing.expectEqual(@as(f32, 0), stretched[0]);
    try testing.expectEqual(@as(f32, 40), stretched[1]);
    try testing.expectEqual(centered[2], stretched[2]);
}

const Upright = struct {
    const strip: style.Style = .{ .display = .flex, .align_items = .start, .height = .px(60) };
    /// Its items stretch to its height, which makes theirs definite.
    const stretch: style.Style = .{ .display = .flex, .height = .px(60) };
    const label: style.Style = .{ .writing_mode = .vertical_rl, .font_size = .px(16) };
    const across: style.Style = .{ .font_size = .px(16) };

    pub fn render(_: *Upright, cx: *RenderCx) *Element {
        return ui.div(cx, .{}).children(.{
            ui.div(cx, .{ .class = &.{&strip} }).child(ui.div(cx, .{ .class = &.{&label} }).child("Turned")),
            ui.div(cx, .{ .class = &.{&stretch} }).child(ui.div(cx, .{ .class = &.{&label} }).child("Turned and wrapped twice")),
            ui.div(cx, .{ .style = .{ .display = .flex } }).child(ui.div(cx, .{ .class = &.{&across} }).child("Turned")),
        });
    }

    fn boxes(h: *const Headless, class: *const style.Style, out: []@import("scene").Bounds) usize {
        var n: usize = 0;
        for (h.window.frame.hits.items) |hit| if (hit.el.class.len > 0 and hit.el.class[0] == class and n < out.len) {
            out[n] = hit.el.bounds;
            n += 1;
        };
        return n;
    }
};

test "vertical text swaps its box's sides, and wraps at the height it has" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Upright, .{});
    var h: Headless = .init(app, v, .{ 400, 400 });
    defer h.deinit();
    try h.settle();
    var turned: [2]@import("scene").Bounds = undefined;
    var flat: [1]@import("scene").Bounds = undefined;
    try testing.expectEqual(@as(usize, 2), Upright.boxes(&h, &Upright.label, &turned));
    try testing.expectEqual(@as(usize, 1), Upright.boxes(&h, &Upright.across, &flat));
    // One line: as wide as the line across is high, as high as it is wide.
    try testing.expectApproxEqAbs(flat[0].h, turned[0].w, 0.5);
    try testing.expectApproxEqAbs(flat[0].w, turned[0].h, 0.5);
    // Too long for the 60 it stretches to: it wraps there, and grows sideways.
    try testing.expectEqual(@as(f32, 60), turned[1].h);
    try testing.expect(turned[1].w >= 2 * flat[0].h - 0.5);
}

const Prose = struct {
    clicked: ?u32 = null,
    const para: style.Style = .{ .width = .px(300), .font_size = .px(16) };

    pub fn render(self: *Prose, cx: *RenderCx) *Element {
        return ui.div(cx, .{ .on_link = .on(cx, self, link, .{}) }).children(.{
            ui.rich(cx, .{ .class = &.{&para} }, &.{
                .{ .text = "Read " },
                .{ .text = "the guide", .link = 7, .decoration = .underline, .color = .of(.hex("#2255ff")) },
                .{ .text = " or run " },
                .{ .text = "zig build", .font = .{ .stack = &.{"monospace"} }, .background = .of(.hex("#eeeeee")) },
                .{ .text = " and then keep reading until this wraps onto a second line.", .font_weight = 700 },
            }),
        });
    }

    fn link(self: *Prose, e: *element.LinkEvent) void {
        self.clicked = e.link;
    }
};

const Boxed = struct {
    scroll: element.Scroll = .{},

    pub fn render(self: *Boxed, cx: *RenderCx) *Element {
        return ui.div(cx, .{ .style = .{ .height = .px(100), .overflow_y = .auto }, .scroll = &self.scroll }).children(.{
            ui.rich(cx, .{ .style = .{ .width = .px(60), .font_size = .px(10) } }, &.{
                .{ .text = "a " },
                .{ .text = "boxed code", .background = .hex("#ff0000"), .box = .{ .padding = .{ .px(6), .px(1) }, .border = .hex("#00ff00"), .radius = .px(4) } },
            }),
            ui.div(cx, .{ .style = .{ .height = .px(400) } }),
            ui.div(cx, .{ .key = .of("target"), .style = .{ .height = .px(20) } }),
            ui.div(cx, .{ .style = .{ .height = .px(400) } }),
        });
    }

    fn jump(_: *Boxed, cx: *EventCx) void {
        cx.scrollIntoView(.of("target"), .{ .alignment = .center, .smooth = true });
    }
};

test "a boxed span takes room, opens where it breaks, and a key scrolls smoothly to the middle" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Boxed, .{});
    var h: Headless = .init(app, v, .{ 300, 100 });
    defer h.deinit();
    try h.settle();
    var parts: [2]@import("scene").Quad = undefined;
    var n: usize = 0;
    for (h.window.scene.quads.items) |q| if (q.background.r > 0.9 and q.background.g < 0.1 and q.background.a > 0) {
        parts[n] = q;
        n += 1;
    };
    try testing.expectEqual(@as(usize, 2), n);
    try testing.expectEqual([2]f32{ 1, 0 }, [2]f32{ parts[0].border_widths.left, parts[0].border_widths.right });
    try testing.expectEqual([2]f32{ 0, 1 }, [2]f32{ parts[1].border_widths.left, parts[1].border_widths.right });
    try testing.expect(parts[0].corner_radii.top_left > 0 and parts[0].corner_radii.top_right == 0);
    // As high as the font with the padding and the border, not the line.
    try testing.expect(parts[0].bounds.h >= 14 and parts[0].bounds.h <= 18);

    var cx: EventCx = .{ .app = app, .graph = &app.graph, .window = &h.window, .view = v.id };
    Boxed.jump(v.get(app).?, &cx);
    try h.advance(16);
    const s = &v.get(app).?.scroll;
    try testing.expect(s.motion != null);
    try h.advance(1000);
    try testing.expect(s.motion == null and s.offset[1] > 350 and s.offset[1] < 420);

    // The window is in use from the first press until it loses focus; moving over it is not use.
    try h.move(10, 10);
    try testing.expectEqual(@as(?i64, null), cx.sinceInput());
    try h.click(10, 10);
    const pressed = cx.now();
    try h.advance(100);
    try testing.expectEqual(cx.now() - pressed, cx.sinceInput().?);
    _ = try h.window.handle(.{ .focus_lost = 0 }, h.window.now_ms);
    try testing.expectEqual(@as(?i64, null), cx.sinceInput());
}

test "rich text wraps its spans together, paints their backgrounds, and clicks its links" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Prose, .{});
    var h: Headless = .init(app, v, .{ 400, 300 });
    defer h.deinit();
    try h.settle();
    const el = for (h.window.frame.hits.items) |hit| {
        if (hit.el.kind == .rich) break hit.el;
    } else return error.TestExpectedRich;
    const lines = el.lines.?;
    try testing.expect(lines.lines.items.len >= 2);
    // A background quad behind the code span, under the text.
    var gray = false;
    for (h.window.scene.quads.items) |q| gray = gray or (q.background.r > 0.9 and q.background.r < 0.95 and q.bounds.h > 10);
    try testing.expect(gray);

    // The link is after "Read ", on the first line.
    const read_w = lines.caret(5)[0];
    const guide_end = lines.caret(14)[0];
    const y = el.bounds.y + lines.lines.items[0].baseline - 4;
    try h.click(el.bounds.x + read_w / 2, y);
    try testing.expectEqual(@as(?u32, null), v.get(app).?.clicked);
    try h.click(el.bounds.x + (read_w + guide_end) / 2, y);
    try testing.expectEqual(@as(?u32, 7), v.get(app).?.clicked);
}

const Reading = struct {
    told: std.ArrayList(u8) = .empty,
    bounds: ?@import("scene").Bounds = null,
    events: u32 = 0,
    pressed: u32 = 0,
    const para: style.Style = .{ .width = .px(300), .font_size = .px(16) };
    const centered: style.Style = .{ .width = .px(300), .font_size = .px(16), .text_align = .center };
    const button: style.Style = .{ .width = .px(60), .height = .px(20), .user_select = false };

    pub fn render(self: *Reading, cx: *RenderCx) *Element {
        return ui.div(cx, .{ .style = .{ .user_select = false } }).children(.{
            ui.div(cx, .{ .key = .of("reader"), .style = .{ .user_select = true, .padding = .px(10) }, .on_select = .on(cx, self, selected, .{}) }).children(.{
                ui.text(cx, .{ .class = &.{&para} }, "First paragraph here."),
                ui.rich(cx, .{ .class = &.{&para} }, &.{ .{ .text = "Second " }, .{ .text = "one", .font_weight = 700 }, .{ .text = " follows." } }),
                ui.text(cx, .{ .class = &.{&centered} }, "Centered line"),
            }),
            ui.text(cx, .{ .class = &.{&para}, .style = .{ .margin = .{ .top = .px(20) } } }, "Chrome, not selectable."),
            ui.div(cx, .{ .class = &.{&button}, .on_click = .on(cx, self, act, .{}) }),
        });
    }

    fn selected(self: *Reading, e: *element.SelectEvent) void {
        self.events += 1;
        self.told.clearRetainingCapacity();
        self.told.appendSlice(testing.allocator, e.text) catch {};
        self.bounds = e.bounds;
    }

    fn act(self: *Reading, _: *element.MouseEvent) void {
        self.pressed += 1;
    }
};

test "text selects by dragging, words and paragraphs, copies, stays in its area, and tells on_select" {
    const Clip = struct {
        buf: std.ArrayList(u8) = .empty,
        fn get(ctx: *anyopaque, gpa: std.mem.Allocator) error{ Clipboard, OutOfMemory }![]u8 {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            return gpa.dupe(u8, self.buf.items);
        }
        fn set(ctx: *anyopaque, _: std.mem.Allocator, t: []const u8) error{ Clipboard, OutOfMemory }!void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            self.buf.clearRetainingCapacity();
            try self.buf.appendSlice(testing.allocator, t);
        }
    };
    var clip: Clip = .{};
    defer clip.buf.deinit(testing.allocator);
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    app.clipboard = .{ .ctx = &clip, .get = Clip.get, .set = Clip.set };
    const v = try app.view(Reading, .{});
    defer v.get(app).?.told.deinit(testing.allocator);
    var h: Headless = .init(app, v, .{ 400, 300 });
    defer h.deinit();
    try h.settle();

    var boxes: [4]*const Element = undefined;
    var n: usize = 0;
    for (h.window.frame.hits.items) |hit| if (hit.el.kind == .text or hit.el.kind == .rich) {
        boxes[n] = hit.el;
        n += 1;
    };
    try testing.expectEqual(@as(usize, 4), n);
    const first, const second, const centered, const chrome = boxes;
    const r = v.get(app).?;
    const mid = struct {
        fn y(el: *const Element) f32 {
            return el.bounds.y + el.bounds.h / 2;
        }
        fn x(el: *const Element, index: u32) f32 {
            return el.bounds.x + el.lines.?.caret(index)[0];
        }
    };

    // From "paragraph" to inside "one": across both, joined by a line break.
    try h.pointer(mid.x(first, 6), mid.y(first), 1, .{}, .{ mid.x(second, 9), mid.y(second) });
    try testing.expectEqualStrings("paragraph here.\nSecond on", r.told.items);
    try testing.expectEqual(@as(u32, 1), r.events);
    const b = r.bounds.?;
    try testing.expect(b.y <= first.bounds.y + 1 and b.y + b.h >= second.bounds.y + second.bounds.h - 1);
    // Painted behind the text: quads in the selection color.
    var highlighted: usize = 0;
    for (h.window.scene.quads.items) |q| {
        if (q.background.b > 0.9 and q.background.a > 0.3 and q.background.a < 0.4) highlighted += 1;
    }
    try testing.expect(highlighted >= 2);

    // A press on a box that turns selection off leaves it, so a button acts on it.
    const btn = h.window.frame.hits.items[h.window.frame.hits.items.len - 1].el;
    try h.click(btn.bounds.x + 5, btn.bounds.y + 5);
    try testing.expectEqual(@as(u32, 1), r.pressed);
    try h.press("primary-c");
    try testing.expectEqualStrings("paragraph here.\nSecond on", clip.buf.items);

    // Shift extends it.
    try h.pointer(mid.x(second, 13), mid.y(second), 1, .{ .shift = true }, .{ mid.x(second, 13), mid.y(second) });
    try testing.expectEqualStrings("paragraph here.\nSecond one fo", r.told.items);

    // A double click selects a word, a triple click the paragraph.
    try h.pointer(mid.x(second, 8), mid.y(second), 2, .{}, .{ mid.x(second, 8), mid.y(second) });
    try testing.expectEqualStrings("one", r.told.items);
    try h.pointer(mid.x(first, 2), mid.y(first), 3, .{}, .{ mid.x(first, 2), mid.y(first) });
    try testing.expectEqualStrings("First paragraph here.", r.told.items);

    // Centered text: hit where it is drawn, not from the box's left.
    const line = centered.lines.?.lines.items[0];
    const left = centered.bounds.x + (centered.bounds.w - line.width) / 2;
    try h.pointer(left + centered.lines.?.caret(9)[0], mid.y(centered), 1, .{}, .{ left + line.width + 5, mid.y(centered) });
    try testing.expectEqualStrings("line", r.told.items);

    // Ctrl+A selects its area, not the text outside it.
    try h.press("primary-a");
    try testing.expectEqualStrings("First paragraph here.\nSecond one follows.\nCentered line", r.told.items);

    // Text outside the area does not select; a click in it clears, and on_select hears.
    try h.pointer(mid.x(chrome, 0), mid.y(chrome), 1, .{}, .{ mid.x(chrome, 10), mid.y(chrome) });
    try testing.expectEqualStrings("First paragraph here.\nSecond one follows.\nCentered line", r.told.items);
    const before = r.events;
    try h.click(mid.x(first, 3), mid.y(first));
    try testing.expectEqual(before + 1, r.events);
    try testing.expectEqualStrings("", r.told.items);
    try testing.expectEqual(@as(?@import("scene").Bounds, null), r.bounds);
}

const LongRead = struct {
    pub fn render(_: *LongRead, cx: *RenderCx) *Element {
        const box = ui.div(cx, .{ .style = .{ .height = .px(100), .width = .px(300), .overflow_y = .auto } });
        for (0..20) |i| _ = box.child(ui.text(cx, .{ .style = .{ .font_size = .px(16) } }, if (i % 2 == 0) "An even line" else "An odd line"));
        return ui.div(cx, .{ .style = .{ .padding = .px(20) } }).child(box);
    }
};

test "a selection dragged past its scroll box scrolls it and grows" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(LongRead, .{});
    var h: Headless = .init(app, v, .{ 400, 300 });
    defer h.deinit();
    try h.settle();
    const down: core.event.Button = .{ .window = 0, .x = 30, .y = 30, .button = .left, .clicks = 1, .mods = .{} };
    _ = try h.window.handle(.{ .mouse_moved = .{ .window = 0, .x = 30, .y = 30, .mods = .{} } }, h.now_ms);
    _ = try h.window.handle(.{ .mouse_down = down }, h.now_ms);
    try h.settle();
    // 60 px below the box: it scrolls on while the pointer stays there.
    _ = try h.window.handle(.{ .mouse_moved = .{ .window = 0, .x = 30, .y = 180, .mods = .{} } }, h.now_ms);
    try h.settle();
    const scroll = for (h.window.frame.hits.items) |x| {
        if (x.el.computed.overflow_y == .auto) break h.window.frame.scrollOf(x.el);
    } else return error.TestExpectedScroll;
    const first = scroll.offset[1];
    for (0..10) |_| try h.advance(50);
    try testing.expect(scroll.offset[1] > first + 100);
    var up = down;
    up.y = 180;
    _ = try h.window.handle(.{ .mouse_up = up }, h.now_ms);
    try h.settle();
    const got = try h.window.input.selectedText(&h.window.frame, testing.allocator);
    defer testing.allocator.free(got);
    try testing.expect(std.mem.count(u8, got, "\n") >= 6);
    try testing.expect(std.mem.startsWith(u8, got, "n even line\nAn odd line"));
}

test "an input: focus, typing past the app's keys, editing keys, clipboard, undo, IME, pointer and caret" {
    const Jump = struct {};
    const Form = struct {
        name: text.Field = .{},
        changes: u32 = 0,
        submitted: u32 = 0,
        jumps: u32 = 0,

        const fill: style.Style = .{ .width = .pct(100), .height = .pct(100) };
        const box: style.Style = .{ .width = .px(200), .height = .px(30), .padding = .{ .left = .px(4) } };

        fn changed(self: *@This()) void {
            self.changes += 1;
        }
        fn submit(self: *@This(), e: *element.SubmitEvent) void {
            if (std.mem.eql(u8, e.text, "x")) self.submitted += 1;
        }
        fn jump(self: *@This(), _: *const Jump) void {
            self.jumps += 1;
        }
        pub fn deinit(self: *@This(), a: *App) void {
            self.name.deinit(a.gpa);
        }
        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{ .style = fill, .actions = &.{.on0(cx, self, jump)} }).child(
                ui.input(cx, .{ .style = box, .placeholder = "Name", .on_change = .on0(cx, self, changed), .on_submit = .on0(cx, self, submit) }, &self.name),
            );
        }
    };
    const Clip = struct {
        held: std.ArrayList(u8) = .empty,
        fn get(ctx: *anyopaque, a: std.mem.Allocator) error{ Clipboard, OutOfMemory }![]u8 {
            const b: *@This() = @ptrCast(@alignCast(ctx));
            return a.dupe(u8, b.held.items);
        }
        fn set(ctx: *anyopaque, a: std.mem.Allocator, s: []const u8) error{ Clipboard, OutOfMemory }!void {
            const b: *@This() = @ptrCast(@alignCast(ctx));
            b.held.clearRetainingCapacity();
            try b.held.appendSlice(a, s);
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    var board: Clip = .{};
    defer board.held.deinit(testing.allocator);
    app.clipboard = .{ .ctx = &board, .get = Clip.get, .set = Clip.set };
    try app.keymap.bind("j", .of(Jump{}), "");
    const v = try app.view(Form, .{});
    const f = v.get(app).?;
    var h: Headless = .init(app, v, .{ 300, 200 });
    defer h.deinit();
    try h.settle();

    try h.press("j");
    try testing.expectEqual(@as(u32, 1), f.jumps);
    try h.click(50, 15);
    try testing.expect(h.window.input.caret_gid != 0);
    try testing.expectEqual(@as(?bool, true), h.window.pending.text_input);
    try testing.expect(h.window.pending.text_input_area != null);
    // The key that types goes to the input as text, not to the app's binding.
    try h.press("j");
    try testing.expectEqual(@as(u32, 1), f.jumps);
    try h.textInput("hello world");
    try testing.expectEqualStrings("hello world", f.name.text());
    try testing.expectEqual(@as(u32, 1), f.changes);
    try h.press(if (builtin.os.tag == .macos) "alt-backspace" else "ctrl-backspace");
    try testing.expectEqualStrings("hello ", f.name.text());
    try h.press("primary-a");
    try h.textInput("x");
    try testing.expectEqualStrings("x", f.name.text());
    try h.press("primary-a primary-c end primary-v");
    try testing.expectEqualStrings("xx", f.name.text());
    try h.press("primary-z");
    try testing.expectEqualStrings("x", f.name.text());
    try h.press("enter");
    try testing.expectEqual(@as(u32, 1), f.submitted);
    try testing.expectEqual(@as(u32, 5), f.changes);

    try h.textEditing("ni", 2, 0);
    try testing.expectEqualStrings("x", f.name.text());
    try testing.expectEqualStrings("ni", f.name.composing.items);
    try h.textInput("\u{65E5}");
    try testing.expectEqualStrings("x\u{65E5}", f.name.text());
    try testing.expectEqual(@as(usize, 0), f.name.composing.items.len);

    // As a phone corrects a word, and as a browser pastes, once asked where it gives nothing at once.
    try h.textInput("tow");
    _ = try h.window.handle(.{ .text_input = .{ .window = 0, .text = "wo", .before = 2 } }, h.now_ms);
    try testing.expectEqualStrings("x\u{65E5}two", f.name.text());
    const Later = struct {
        var asked: u32 = 0;
        fn get(_: *anyopaque, _: std.mem.Allocator) error{ Clipboard, OutOfMemory }![]u8 {
            return error.Clipboard;
        }
        fn ask(_: *anyopaque) void {
            asked += 1;
        }
    };
    app.clipboard = .{ .ctx = &board, .get = Later.get, .set = Clip.set, .ask = Later.ask };
    try h.settle();
    h.window.input.clipboard = app.clipboard;
    try h.press("primary-v");
    try testing.expectEqual(1, Later.asked);
    _ = try h.window.handle(.{ .pasted = .{ .window = 0, .text = "\n!" } }, h.now_ms);
    try testing.expectEqualStrings("x\u{65E5}two!", f.name.text());
    try h.press("primary-a");
    try h.textInput("x\u{65E5}");

    // A press at the text's start puts the caret there; a drag across selects it all.
    try h.textInput(" two");
    try h.pointer(4.5, 15, 1, .{}, .{ 4.5, 15 });
    try testing.expectEqual([2]u32{ 0, 0 }, f.name.selection());
    try h.pointer(4.5, 15, 1, .{}, .{ 290, 15 });
    try testing.expectEqual([2]u32{ 0, @intCast(f.name.text().len) }, f.name.selection());
    try h.pointer(4.5, 15, 2, .{}, .{ 4.5, 15 });
    try testing.expectEqualStrings("x\u{65E5}", f.name.selected());
    try h.pointer(4.5, 15, 1, .{ .shift = true }, .{ 4.5, 15 });
    try testing.expectEqual(@as(u32, 0), f.name.head);

    // A window that is not in front shows none.
    _ = try h.window.handle(.{ .focus_lost = 0 }, h.now_ms);
    try h.settle();
    try testing.expect(!h.window.input.caret_drawn);
    try h.advance(1000);
    try testing.expect(!h.window.input.caret_drawn);
    try testing.expectEqual(null, h.window.input.deadline());
    _ = try h.window.handle(.{ .focus_gained = 0 }, h.now_ms);
    try h.settle();
    // One that comes back into sight, or is woken, keeps the pointer's cursor.
    for ([_]@import("core").event.Event{ .{ .occluded = 0 }, .{ .restored = 0 }, .wake }) |e| {
        try testing.expectEqual(.text, (try h.window.handle(e, h.now_ms)).cursor);
    }
    try h.settle();

    // The caret blinks after a moment still, and rests shown after a while.
    try testing.expect(h.window.input.caret_drawn);
    try h.advance(500);
    try testing.expect(!h.window.input.caret_drawn);
    try h.advance(500);
    try testing.expect(h.window.input.caret_drawn);
    try h.advance(10_000);
    try testing.expect(h.window.input.caret_drawn);
    try testing.expectEqual(@as(?i64, null), h.window.input.deadline());

    // Focus leaving turns text input off.
    try h.click(150, 150);
    try testing.expectEqual(@as(u64, 0), h.window.input.caret_gid);
    try testing.expectEqual(@as(?bool, false), h.window.pending.text_input);
}

test "a text area: lines, Up and Down, Home and End by row, scrolling, wrapping and growing" {
    const Notes = struct {
        body: text.Field = .{},
        grows: text.Field = .{},
        submitted: u32 = 0,

        const col: style.Style = .{ .display = .flex, .flex_direction = .column, .align_items = .start };
        const fixed: style.Style = .{ .width = .px(200) };
        const grow: style.Style = .{ .width = .px(200), .field_sizing = .content, .max_height = .px(200) };

        fn submit(self: *@This()) void {
            self.submitted += 1;
        }
        pub fn deinit(self: *@This(), a: *App) void {
            self.body.deinit(a.gpa);
            self.grows.deinit(a.gpa);
        }
        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{ .style = col }).children(.{
                ui.textArea(cx, .{ .style = fixed, .on_submit = .on0(cx, self, submit) }, &self.body),
                ui.textArea(cx, .{ .style = grow }, &self.grows),
            });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Notes, .{});
    const n = v.get(app).?;
    var h: Headless = .init(app, v, .{ 400, 400 });
    defer h.deinit();
    try h.settle();

    try h.click(20, 5);
    try h.textInput("line one");
    try h.press("enter");
    try h.textInput("line two");
    try testing.expectEqualStrings("line one\nline two", n.body.text());
    try testing.expectEqual(@as(u32, 0), n.submitted);
    try h.press("primary-enter");
    try testing.expectEqual(@as(u32, 1), n.submitted);

    // Up keeps near the same x on the line above; Down comes back.
    try h.press("up");
    try testing.expect(n.body.head >= 6 and n.body.head <= 8);
    try h.press("down");
    try testing.expectEqual(@as(u32, 17), n.body.head);
    try h.press("home");
    try testing.expectEqual(@as(u32, 9), n.body.head);
    try h.press("shift-end");
    try testing.expectEqualStrings("line two", n.body.selected());
    try h.press("up up");
    try testing.expectEqual(@as(u32, 0), n.body.head);

    // Two lines show; typing on scrolls the caret into view, and the wheel scrolls back.
    try h.press(if (builtin.os.tag == .macos) "cmd-down enter" else "ctrl-end enter");
    const before = h.window.input.caretRect(&h.window.frame).?;
    try h.textInput("three");
    try h.press("enter");
    try h.textInput("four");
    try testing.expect(n.body.view.scroll[1] > 0);
    try testing.expect(h.window.input.caretRect(&h.window.frame).?.y >= before.y);
    const scrolled = n.body.view.scroll[1];
    try h.wheel(20, 10, -1);
    try h.advance(250);
    try testing.expect(n.body.view.scroll[1] < scrolled);

    // A long line wraps in the box; one sized by its content grows with its lines.
    try n.body.set(app, "a long line of words that cannot fit in two hundred pixels");
    h.window.dirty = true;
    try h.settle();
    try testing.expect(n.body.view.extent[1] > n.body.view.size[1] / 2 + 1);
    try testing.expect(n.body.view.extent[0] <= 201);
    const grows_y = n.grows.view.origin[1] + 4;
    try h.click(20, grows_y);
    const one = n.grows.view.size[1];
    try h.textInput("a");
    try h.press("enter");
    try h.textInput("b");
    try h.press("enter");
    try h.textInput("c");
    try testing.expect(n.grows.view.size[1] > one * 2.5);
}
