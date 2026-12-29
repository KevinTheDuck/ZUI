//! ZUI: views render element trees from their state; signals they read re-render them.
//!
//! Three contexts, by where code runs:
//! - `*RenderCx` in `render`: build elements (`ui.div(cx, ...)`), read signals (`.get(cx)`),
//!   bind handlers (`.on(cx, self, f, args)`), mount child views (`cx.mount`).
//! - `*EventCx` in handlers bound with `cx.on`: change signals (`.set(cx, v)`), move focus,
//!   `notify` the view.
//! - `*App` anywhere else (timers, threads that call `zui.app.wake`, setup): signals take it too.
//! `ui` builders also take a bare `*ui.Build`, for trees built outside a view (tests).
//!
//! Signals take any of them. Updates can use `s.set(cx, v)`, `s.updateWith(cx, arg, f)`,
//! `s.mutateWith(cx, arg, f)`, `s.toggle(cx)`, or comptime `update`/`mutate`.
pub const core = @import("core");
pub const anim = @import("anim");
pub const reactive = @import("reactive");
pub const scene = @import("scene");
pub const platform = @import("platform");
pub const render = @import("render");
pub const text = @import("text");
pub const style = @import("style");
pub const layout = @import("layout");
pub const image = @import("image");
/// Markdown parsed into blocks and styled spans; `kit.markdown` shows it.
pub const markdown = @import("markdown");
/// Code in tokens for coloring.
pub const syntax = @import("syntax");
pub const Image = image.Image;
pub const ImageSource = image.Source;
/// Tracy zones, frame marks and messages, compiled away unless built with `-Dtracy=true`.
pub const trace = @import("trace");
pub const element = @import("element");
/// Line, area, bar and pie charts.
pub const charts = @import("charts");
pub const ui = element.ui;
pub const Element = element.Element;
pub const input = @import("input");
/// A window as assistive technology sees it: see `app.Headless.access`.
pub const a11y = @import("a11y");
pub const Input = input.Input;
pub const Keymap = input.Keymap;
pub const Action = element.Action;
pub const MouseEvent = element.MouseEvent;
/// What a component of one's own takes to call back: `on_pick: zui.Handler(zui.MouseEvent)`.
pub const Handler = element.Handler;
pub const KeyEvent = element.KeyEvent;
pub const TextInputEvent = element.TextInputEvent;
pub const TextEditingEvent = element.TextEditingEvent;
/// What a `.drops` handler receives: `fn place(self: *Board, cx: *EventCx, drop: *const zui.Drop(Card)) void`.
pub const Drop = element.dragging.Drop;
pub const DragEvent = element.dragging.DragEvent;
pub const DragEndEvent = element.dragging.DragEndEvent;
/// Files and text dropped from other apps.
pub const Files = element.dragging.Files;
pub const DroppedText = element.dragging.DroppedText;
pub const WheelEvent = element.WheelEvent;
pub const GesturePhase = element.GesturePhase;
pub const PanEvent = element.PanEvent;
pub const PinchEvent = element.PinchEvent;
pub const FocusEvent = element.FocusEvent;
pub const Scroll = element.Scroll;
pub const ScrollEvent = element.ScrollEvent;
pub const ResizeEvent = element.ResizeEvent;
pub const MotionEvent = element.MotionEvent;
pub const DismissEvent = element.DismissEvent;
pub const Overlay = element.Overlay;
/// What the draw function of `ui.canvas` draws with.
pub const Canvas = element.Canvas;
pub const ChangeEvent = element.ChangeEvent;
pub const SubmitEvent = element.SubmitEvent;
pub const LinkEvent = element.LinkEvent;
pub const SelectEvent = element.SelectEvent;
/// A piece of `ui.rich` text.
pub const Span = element.Span;
/// What `ui.input` edits: keep one in the view, `name: zui.TextField = .{}`.
pub const TextField = text.Field;
/// A color, highlight or underline on a range of a field: see `TextField.setMarks`.
pub const Mark = text.Marks.Mark;
pub const Gutter = element.Gutter;
pub const GutterLine = element.Gutter.Line;
pub const CaretEvent = element.CaretEvent;
/// The editing actions inputs bind keys to, in the `TextInput` key context.
pub const editing = input.editing;
pub const app = @import("app");
pub const App = app.App;
pub const Date = core.Date;
pub const Time = core.Time;
pub const Locale = core.Locale;
/// Components: buttons, fields, menus, dialogs, lists, tables and more.
pub const kit = @import("kit");
pub const View = app.App.View;
pub const RenderCx = app.App.RenderCx;
pub const EventCx = app.App.EventCx;
/// A menu of the app's, for `App.setMenus`.
pub const Menu = app.Menu;
pub const Tray = app.Tray;
pub const Notification = app.Notification;
/// Keeps one copy of the app running, which later copies hand what they were started with.
pub const OnlyInstance = app.OnlyInstance;
pub const Opened = app.OnlyInstance.Opened;
/// Work off the UI thread to cancel or show the progress of: `clone: zui.Job = .{}`.
pub const Job = app.App.Job;
/// What a job's `run` may take, to report how far it is and hear whether it is still wanted.
pub const Progress = app.App.Tasks.Progress;
pub const bundled_fonts = @import("bundled_fonts");

pub const Color = core.Color;
pub const Easing = anim.Easing;
pub const Signal = reactive.Signal;
pub const Derived = reactive.Derived;
/// Passed to the function of a `Derived` value, which reads signals with `get(graph)`.
pub const Graph = reactive.Graph;
pub const Style = style.Style;
pub const Theme = style.Theme;
pub const Transition = style.Transition;
pub const Keyframe = style.Keyframe;
pub const Animation = style.Animation;
pub const Icon = scene.Icon;
pub const Svg = scene.Svg;
/// What `ui.surface` shows: pixels the app writes, a shader, or what it draws with the GPU.
pub const Pixels = scene.Pixels;
pub const Shader = scene.Shader;
pub const Gpu = scene.Gpu;

test {
    _ = core;
    _ = anim;
    _ = reactive;
    _ = scene;
    _ = image;
    _ = markdown;
    _ = syntax;
    _ = trace;
    _ = text;
    _ = style;
    _ = layout;
    _ = element;
    _ = input;
    _ = a11y;
    _ = app;
    _ = kit;
}

const Todos = struct {
    count: Signal(u32) = .init(3),
    done: Signal(u32) = .init(0),

    const row: Style = .{ .height = .px(20) };
    const finished: Style = .{ .opacity = 0.5 };
    const button: Style = .{ .width = .px(40), .height = .px(20) };
    const fade = [_]Keyframe{.{ .at = 1, .style = .{ .opacity = 0 } }};
    const leaving: Style = .{ .animation = &.{.{ .keyframes = &fade, .ms = 100 }} };

    fn add(self: *Todos, cx: *EventCx) void {
        self.count.set(cx, self.count.peek() + 1);
    }

    fn drop(self: *Todos, cx: *EventCx) void {
        self.count.set(cx, self.count.peek() - 1);
    }

    fn finish(self: *Todos, cx: *EventCx, i: u32) void {
        self.done.set(cx, self.done.peek() | @as(u32, 1) << @intCast(i));
    }

    pub fn render(self: *Todos, cx: *RenderCx) *Element {
        const done = self.done.get(cx);
        const list = ui.div(cx, .{});
        for (0..self.count.get(cx)) |n| {
            const i: u32 = @intCast(n);
            _ = list.child(ui.div(cx, .{
                .key = .of(i),
                .class = ui.classes(cx, .{ &row, .{ done >> @intCast(i) & 1 == 1, &finished } }),
                .leave = &leaving,
                .on_click = .on(cx, self, finish, .{i}),
            }).child(ui.fmt(cx, "item {d}", .{i})));
        }
        return ui.div(cx, .{}).children(.{
            ui.fmt(cx, "{d} done", .{@popCount(done)}),
            list,
            ui.div(cx, .{ .class = &.{&button}, .on_click = .on(cx, self, add, .{}) }).child("add"),
            ui.div(cx, .{ .class = &.{&button}, .on_click = .on(cx, self, drop, .{}) }).child("drop"),
        });
    }

    /// The `nth` painted box whose first class is `class`, in paint order, and how many there are.
    fn find(h: *const app.Headless, class: *const Style, nth: usize) struct { el: ?*const Element, n: usize } {
        var el: ?*const Element = null;
        var n: usize = 0;
        for (h.window.frame.hits.items) |hit| if (hit.el.class.len > 0 and hit.el.class[0] == class) {
            if (n == nth) el = hit.el;
            n += 1;
        };
        return .{ .el = el, .n = n };
    }

    fn clickOn(h: *app.Headless, class: *const Style, nth: usize) !void {
        const b = find(h, class, nth).el.?.bounds;
        try h.click(b.x + b.w / 2, b.y + b.h / 2);
    }
};

test "an app through the public API: signals, handlers, conditional classes, keyed lists that leave" {
    const testing = @import("std").testing;
    const a = try App.create(testing.allocator, .{});
    defer a.destroy();
    const v = try a.view(Todos, .{});
    var h: app.Headless = .init(a, v, .{ 300, 300 });
    defer h.deinit();
    try h.settle();
    try testing.expectEqual(@as(usize, 3), Todos.find(&h, &Todos.row, 0).n);

    try Todos.clickOn(&h, &Todos.row, 1);
    const dump = try h.dumpAlloc(testing.allocator);
    defer testing.allocator.free(dump);
    try testing.expect(@import("std").mem.indexOf(u8, dump, "\"1 done\"") != null);
    for (h.window.frame.hits.items) |hit| if (hit.el.class.len > 0 and hit.el.class[0] == &Todos.row) {
        const finished = hit.el.key == Element.Key.of(@as(u32, 1));
        try testing.expectEqual(@as(f32, if (finished) 0.5 else 1), hit.el.computed.opacity);
    };

    try Todos.clickOn(&h, &Todos.button, 0);
    try testing.expectEqual(@as(usize, 4), Todos.find(&h, &Todos.row, 0).n);
    // The dropped row stays while it fades out.
    try Todos.clickOn(&h, &Todos.button, 1);
    try testing.expectEqual(@as(usize, 4), Todos.find(&h, &Todos.row, 0).n);
    try h.advance(150);
    try testing.expectEqual(@as(usize, 3), Todos.find(&h, &Todos.row, 0).n);
}
