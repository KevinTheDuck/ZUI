//! Text areas as editors use them: scrolling, gutters, marks, limits and carets, in a window.

const std = @import("std");
const element = @import("element");
const text = @import("text");
const style = @import("style");
const scene = @import("scene");
const App = @import("App.zig");
const Headless = @import("Headless.zig");
const ui = element.ui;
const testing = std.testing;

const Editor = struct {
    code: text.Field = .{},
    scroll: element.Scroll = .{},
    options: struct { white_space: style.WhiteSpace = .pre, gutter: ?element.Gutter = .{}, read_only: bool = false, max_length: ?u32 = null } = .{},
    caret: ?element.CaretEvent = null,
    told: u32 = 0,
    pressed_line: ?usize = null,
    keep: bool = false,
    drawn: u32 = 0,
    completing: bool = false,
    list: element.Element.Key = .of("list"),

    const box: style.Style = .{ .width = .px(300), .height = .px(120), .padding = .px(6), .font_size = .px(14), .line_height = .{ .len = .px(20) }, .color = .hex("#eeeeee") };

    pub fn deinit(self: *Editor, app: *App) void {
        self.code.deinit(app.gpa);
    }
    fn onCaret(self: *Editor, e: *element.CaretEvent) void {
        self.caret = e.*;
        self.told += 1;
    }
    fn onDown(self: *Editor, e: *element.MouseEvent) void {
        self.pressed_line = e.region;
        if (self.keep) e.stop();
    }
    fn drawLine(self: *Editor, line: *element.Gutter.Line) void {
        self.drawn = @max(self.drawn, line.number);
        line.drawNumber();
    }
    pub fn render(self: *Editor, cx: *App.RenderCx) *element.Element {
        var st = box;
        st.white_space = self.options.white_space;
        return ui.div(cx, .{}).children(.{
            ui.textArea(cx, .{
                .key = .of("code"),
                .style = st,
                .scroll = &self.scroll,
                .gutter = self.options.gutter,
                .read_only = self.options.read_only,
                .max_length = self.options.max_length,
                .current_line = .hex("#123456"),
                .on_caret = .on0(cx, self, onCaret),
                .on_mouse_down = .on0(cx, self, onDown),
            }, &self.code),
            if (self.completing) ui.div(cx, .{ .key = self.list, .overlay = .{ .anchor = .{ .caret = &self.code }, .gap = 2 }, .style = .{ .width = .px(80), .height = .px(40) } }) else ui.none,
        });
    }
};

/// Gives every glyph a picture, for counting them.
const solid: scene.Atlas = .{ .ptr = undefined, .vtable = &.{
    .get = struct {
        fn f(_: *anyopaque, k: scene.Atlas.Key) ?scene.Atlas.Tile {
            return .{ .kind = k.kind, .texture = 0, .uv = @splat(0), .size = .{ 8, 8 }, .origin = .{ 0, 0 } };
        }
    }.f,
    .insert = struct {
        fn f(_: *anyopaque, k: scene.Atlas.Key, _: scene.Atlas.Bitmap) scene.Atlas.Error!scene.Atlas.Tile {
            return .{ .kind = k.kind, .texture = 0, .uv = @splat(0), .size = .{ 8, 8 }, .origin = .{ 0, 0 } };
        }
    }.f,
} };

const Open = struct {
    app: *App,
    h: Headless,
    e: *Editor,
    view: App.View(Editor),

    fn deinit(self: *Open) void {
        self.h.deinit();
        self.app.destroy();
    }
    fn set(self: *Open, s: []const u8) !void {
        try self.e.code.set(self.app.gpa, s);
        self.e.code.moveTo(0, false);
        try self.again();
    }
    /// Renders after a change from the test.
    fn again(self: *Open) !void {
        self.view.notify(self.app);
        self.h.window.dirty = true;
        try self.h.settle();
    }
};

fn open(options: @FieldType(Editor, "options")) !Open {
    const app: *App = try .create(testing.allocator, .{});
    errdefer app.destroy();
    const v = try app.view(Editor, .{ .options = options });
    var h: Headless = .init(app, v, .{ 500, 300 });
    errdefer h.deinit();
    try h.settle();
    return .{ .app = app, .h = h, .e = v.get(app).?, .view = v };
}

fn numbered(gpa: std.mem.Allocator, n: usize, wide: usize) ![]u8 {
    var s: std.ArrayList(u8) = .empty;
    for (0..n) |i| {
        try s.print(gpa, "line {d}", .{i + 1});
        for (0..wide) |_| try s.appendSlice(gpa, " more");
        if (i + 1 < n) try s.append(gpa, '\n');
    }
    return s.toOwnedSlice(gpa);
}

test "a text area scrolls both ways as any box does, with bars, and keeps its caret in view" {
    var o = try open(.{});
    defer o.deinit();
    const s = &o.e.scroll;
    try testing.expectEqual([2]bool{ false, false }, s.bars);
    const lines = try numbered(testing.allocator, 40, 0);
    defer testing.allocator.free(lines);
    try o.set(lines);
    try testing.expectEqual([2]bool{ false, true }, s.bars);
    try testing.expectApproxEqAbs(@as(f32, 40 * 20 + 12 - 120), s.max[1], 0.01);

    // Typing brings bars and takes them away with no layout asked for.
    try o.set("short");
    try testing.expectEqual([2]bool{ false, false }, s.bars);
    try o.h.click(100, 15);
    try o.h.textInput(" and then far too long to be shown in a box three hundred wide");
    try testing.expectEqual([2]bool{ true, false }, s.bars);
    try testing.expectApproxEqAbs(s.max[0], s.offset[0], 7);
    try o.h.press("home");
    try testing.expectEqual(@as(f32, 0), s.offset[0]);

    // The wheel, the thumb and the caret all move the one offset.
    try o.set(lines);
    try o.h.wheel(100, 50, 1);
    try o.h.advance(250);
    try testing.expectEqual(@as(f32, element.Scroll.wheel_step), s.offset[1]);
    try o.h.hold(295, 30);
    try o.h.move(295, 119);
    try o.h.release(295, 119);
    try testing.expectApproxEqAbs(s.max[1], s.offset[1], 30);
    try testing.expectEqual(@as(u32, 0), o.e.code.head);
    try o.h.press("down");
    try testing.expect(s.offset[1] <= 20);
    // From code, too.
    s.to(0, 200);
    try o.again();
    try testing.expectEqual(@as(f32, 200), o.e.code.view.scroll[1]);
}

test "a selection dragged past the edge of a text area goes on scrolling while held" {
    var o = try open(.{});
    defer o.deinit();
    const lines = try numbered(testing.allocator, 60, 0);
    defer testing.allocator.free(lines);
    try o.set(lines);
    try o.h.hold(100, 50);
    try o.h.move(100, 160);
    const first = o.e.code.head;
    const y = o.e.scroll.offset[1];
    for (0..20) |_| try o.h.advance(16);
    try testing.expect(o.e.scroll.offset[1] > y + 60);
    try testing.expect(o.e.code.head > first);
    try o.h.release(100, 160);
    const at = o.e.scroll.offset[1];
    try o.h.advance(200);
    try testing.expectEqual(at, o.e.scroll.offset[1]);
}

test "a gutter numbers lines, tells the pointer which it is on, and selects them" {
    var o = try open(.{ .white_space = .pre_wrap });
    defer o.deinit();
    try o.set("one\ntwo words that wrap to another row of the box because there are many\nthree\n");
    const v = &o.e.code.view;
    try testing.expect(v.gutter > 20);
    try testing.expectEqual(@as(f32, 6) + v.gutter, v.origin[0]);

    // Line 2 takes two rows; line 3 is under them.
    try o.h.click(15, 6 + 10);
    try testing.expectEqual(1, o.e.pressed_line);
    try testing.expectEqualStrings("one\n", o.e.code.selected());
    try o.h.click(15, 6 + 50);
    try testing.expectEqual(2, o.e.pressed_line);
    try o.h.click(15, 6 + 70);
    try testing.expectEqualStrings("three\n", o.e.code.selected());
    // Dragged up it takes whole lines.
    try o.h.hold(15, 6 + 70);
    try o.h.move(15, 6 + 10);
    try o.h.release(15, 6 + 10);
    try testing.expectEqual([2]u32{ 0, @intCast(o.e.code.text().len) }, o.e.code.selection());
    try testing.expectEqual(@as(u32, 0), o.e.code.head);
    // Stopped, as a breakpoint's press is, it selects nothing.
    o.e.keep = true;
    o.e.code.moveTo(1, false);
    try o.h.click(15, 6 + 10);
    try testing.expectEqual([2]u32{ 1, 1 }, o.e.code.selection());
    try o.h.click(100, 6 + 10);
    try testing.expectEqual(null, o.e.pressed_line);

    // More digits take more room.
    const narrow = v.gutter;
    const lines = try numbered(testing.allocator, 1200, 0);
    defer testing.allocator.free(lines);
    try o.set(lines);
    try testing.expect(v.gutter > narrow + 5);
}

test "a triple click takes a line, and a drag from it lines" {
    var o = try open(.{ .gutter = null });
    defer o.deinit();
    try o.set("first line\nsecond line\nthird");
    try o.h.pointer(40, 36, 3, .{}, .{ 40, 36 });
    try testing.expectEqualStrings("second line\n", o.e.code.selected());
    try o.h.pointer(40, 36, 3, .{}, .{ 40, 56 });
    try testing.expectEqualStrings("second line\nthird", o.e.code.selected());
    try o.h.pointer(40, 36, 3, .{}, .{ 40, 16 });
    try testing.expectEqualStrings("first line\nsecond line\n", o.e.code.selected());
}

test "marks color glyphs, highlight and underline, and move with edits" {
    const gpa = testing.allocator;
    var o = try open(.{ .gutter = null });
    defer o.deinit();
    try o.set("let name = 1;\nlet more = 2;");
    const f = &o.e.code;
    const sc = &o.h.window.scene;
    const glyphs = struct {
        fn of(h: *Headless, color: scene.Rgba) !usize {
            _ = try h.window.draw(solid);
            var n: usize = 0;
            for (h.window.scene.mono_sprites.items) |g| {
                if (std.meta.eql(g.color, color)) n += 1;
            }
            return n;
        }
    }.of;
    const red: scene.Rgba = .from(.hex("#ff0000"));
    try testing.expectEqual(@as(usize, 0), try glyphs(&o.h, red));
    const quads = sc.quads.items.len;
    try f.setMarks(gpa, "syntax", &.{ .{ .start = 14, .end = 17, .color = .hex("#ff0000") }, .{ .start = 0, .end = 3, .color = .hex("#ff0000") } });
    try f.setMarks(gpa, "search", &.{.{ .start = 4, .end = 8, .background = .hex("#333300") }});
    try f.setMarks(gpa, "problems", &.{.{ .start = 4, .end = 22, .underline = .{} }});
    try o.again();
    try testing.expectEqual(@as(usize, 6), try glyphs(&o.h, red));
    // The highlight, and the underline on its two lines.
    try testing.expectEqual(quads + 3, sc.quads.items.len);

    // Typed before them, they go along; within one, it grows.
    try o.h.click(7, 16);
    f.moveTo(0, false);
    try o.h.textInput("xy");
    try testing.expectEqual(@as(usize, 6), try glyphs(&o.h, red));
    f.moveTo(3, false);
    try o.h.textInput("e");
    try testing.expectEqual(@as(usize, 7), try glyphs(&o.h, red));
    // What an IME composes has the text's own color.
    try o.h.textEditing("ni", 2, 0);
    try testing.expectEqual(@as(usize, 7), try glyphs(&o.h, red));
    try o.h.textEditing("", 0, 0);
    for ([_]@FieldType(text.Marks.Underline, "shape"){ .dotted, .dashed, .wavy }) |shape| {
        try f.setMarks(gpa, "problems", &.{.{ .start = 4, .end = 22, .underline = .{ .shape = shape } }});
        try o.again();
    }
    // By the look's name for it.
    const plain: style.Theme = .{};
    try f.setMarks(gpa, "syntax", &.{.{ .start = 0, .end = 3, .color = .danger }});
    try o.again();
    try testing.expectEqual(@as(usize, 3), try glyphs(&o.h, .from(plain.named.get(.danger))));
    try f.set(gpa, "let");
    try o.again();
    try testing.expectEqual(@as(usize, 0), try glyphs(&o.h, red));
}

test "read-only text is selected and moved in, not changed; a longest length holds what is typed" {
    var o = try open(.{ .read_only = true, .max_length = 8 });
    defer o.deinit();
    try o.set("fixed");
    try o.h.click(290, 16);
    try o.h.textInput("x");
    try o.h.press("backspace enter primary-z primary-x");
    try o.h.textEditing("ni", 2, 0);
    try testing.expectEqualStrings("fixed", o.e.code.text());
    try testing.expectEqual(@as(usize, 0), o.e.code.composing.items.len);
    try o.h.press("shift-home");
    try testing.expectEqualStrings("fixed", o.e.code.selected());

    o.e.options.read_only = false;
    try o.again();
    try o.h.press("end");
    try o.h.textInput("1234567");
    try testing.expectEqualStrings("fixed123", o.e.code.text());
    try o.h.press("backspace");
    try testing.expectEqualStrings("fixed12", o.e.code.text());
}

test "on_caret hears where the caret goes, and an overlay is placed by it" {
    var o = try open(.{});
    defer o.deinit();
    try o.set("one\n  tw\u{f6}\nthree");
    const told = o.e.told;
    try o.h.click(100, 16);
    try o.h.press("down end");
    const c = o.e.caret.?;
    try testing.expect(o.e.told > told);
    try testing.expectEqual(@as(u32, 2), c.line);
    try testing.expectEqual(@as(u32, 6), c.column);
    try testing.expectEqual(@as(f32, 26), c.bounds.y);
    try testing.expectEqual(@as(f32, 20), c.bounds.h);
    const still = o.e.told;
    try o.h.advance(500);
    try testing.expectEqual(still, o.e.told);
    try o.h.press("shift-home");
    try testing.expectEqual(c.head, o.e.caret.?.end);

    o.e.completing = true;
    try o.again();
    try o.h.press("down end");
    const at = o.e.caret.?.bounds;
    const list = for (o.h.window.frame.hits.items) |hit| {
        if (hit.el.key == o.e.list) break hit.bounds;
    } else return error.NoList;
    try testing.expectApproxEqAbs(at.x, list.x, 0.5);
    try testing.expectApproxEqAbs(at.y + at.h + 2, list.y, 0.01);
}

test "a long text opens on what shows, keeps its place while the rest is measured, and draws only what shows" {
    var o = try open(.{ .white_space = .pre_wrap, .gutter = .{} });
    defer o.deinit();
    const lines = try numbered(testing.allocator, 20_000, 12);
    defer testing.allocator.free(lines);
    try o.e.code.set(o.app.gpa, lines);
    o.e.code.moveTo(@intCast(std.mem.find(u8, lines, "line 9000 ").?), false);
    o.h.window.dirty = true;
    _ = try o.h.window.draw(Headless.null_atlas);
    const v = &o.e.code.view;
    const text_lines = v.lines.getPtr(.box);
    try testing.expect(text_lines.built < 2000);
    try testing.expect(!text_lines.measured());
    // The caret's line stays where it is on screen as lines above and below are measured.
    const y = v.caret.?.y;
    try testing.expect(y >= 0 and y < 120);
    while (o.h.window.needsFrame()) {
        o.h.now_ms += 16;
        _ = try o.h.window.draw(Headless.null_atlas);
        try testing.expectApproxEqAbs(y, v.caret.?.y, 1);
    }
    try testing.expect(text_lines.measured());
    try testing.expectApproxEqAbs(o.e.scroll.max[1], text_lines.height + 12 - 120, 1);
    _ = try o.h.window.draw(solid);
    const drawn = o.h.window.scene.mono_sprites.items.len;
    try testing.expect(drawn > 100 and drawn < 2000);
}

test "in a field that runs from right to left, keys and clicks go where they are seen" {
    const gpa = testing.allocator;
    const Page = struct {
        field: text.Field = .{},
        area: text.Field = .{},

        pub fn deinit(self: *@This(), app: *App) void {
            self.field.deinit(app.gpa);
            self.area.deinit(app.gpa);
        }
        pub fn render(self: *@This(), cx: *App.RenderCx) *element.Element {
            return ui.div(cx, .{}).children(.{
                ui.input(cx, .{ .style = .{ .width = .px(300), .height = .px(30) } }, &self.field),
                ui.textArea(cx, .{ .style = .{ .width = .px(300), .height = .px(90) } }, &self.area),
            });
        }
    };
    const app: *App = try .create(gpa, .{});
    defer app.destroy();
    const v = try app.view(Page, .{});
    const f = &v.get(app).?.field;
    try f.set(gpa, "אבגד");
    var h: Headless = .init(app, v, .{ 300, 120 });
    defer h.deinit();
    try h.settle();
    // It starts at the right: a click past it there is before all of it.
    try h.click(298, 15);
    try testing.expectEqual(@as(u32, 0), f.head);
    try testing.expect(f.view.caret.?.x > 290);
    try h.press("left left");
    try testing.expectEqual(@as(u32, 4), f.head);
    try h.press("right");
    try testing.expectEqual(@as(u32, 2), f.head);
    try h.press("shift-left shift-left");
    try testing.expectEqualStrings("בג", f.selected());
    // Without Shift a selection ends on the side gone to.
    try h.press("left");
    try testing.expectEqual(@as(u32, 6), f.head);
    try h.press("end");
    try testing.expectEqual(@as(u32, 8), f.head);
    const at = f.view.caret.?.x;
    try h.textInput("ה");
    try testing.expect(f.view.caret.?.x < at);
    try h.press("backspace backspace");
    try testing.expectEqualStrings("אבג", f.text());

    // English typed into it goes the other way, and the caret passes through it in order.
    try h.press("end");
    try h.textInput(" ab");
    try h.press("home");
    var x = f.view.caret.?.x;
    for (0..6) |_| {
        try h.press("left");
        try testing.expect(f.view.caret.?.x < x);
        x = f.view.caret.?.x;
    }
    try testing.expectEqual(@as(u32, @intCast(f.text().len)), f.head);

    // A text area aligns each paragraph by its own direction, and goes on to the next line.
    const a = &v.get(app).?.area;
    try a.set(gpa, "ab\nאב");
    v.notify(app);
    try h.settle();
    try h.click(2, 40);
    try testing.expectEqual(@as(u32, 0), a.head);
    try h.press("right right right");
    try testing.expectEqual(@as(u32, 3), a.head);
    try testing.expect(a.view.caret.?.x > 280);
    try h.press("right");
    try testing.expectEqual(@as(u32, 2), a.head);
    try h.press("down");
    try testing.expectEqual(@as(u32, 7), a.head);
}
