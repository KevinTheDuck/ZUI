//! Tests ZUI in a real window on macOS, Windows, X11 and Wayland, with input sent through the system.
//! `zig build test-desktop` runs it through `run.mjs`, which provides the display on Linux.
//!
//!   desktop <folder for screenshots>
//!
//! Exits with 0 when all steps pass, 1 when one fails, and 2 when the machine provides no usable window.

const std = @import("std");
const builtin = @import("builtin");
const zui = @import("zui");
const Input = @import("input.zig").Input;
const System = @import("input.zig").System;
const screen = @import("screen.zig");
const ui = zui.ui;
const kit = zui.kit;

const window_size: [2]u32 = .{ 640, 480 };
const smaller: [2]u32 = .{ 580, 440 };
const second_size: [2]u32 = .{ 320, 240 };
/// The color of the box the screenshots are searched for, `#ff00aa`.
const marker: [3]u8 = .{ 255, 0, 170 };
const marker_size = 64;

const poll_ms = 20;
/// How long a result has to stay before it counts, so that one that is only passed through does not.
const steady_ms = 250;
const limit_ms = 10_000;
const total_limit_s = 120;

const Greet = struct {};

const Except = struct { on: System, why: []const u8 };
const no_moves: Except = .{ .on = .macos, .why = "relative mouse movement cannot be sent without the Accessibility permission" };

const windows_keeps: Except = .{ .on = .windows, .why = "only Windows handles events itself meanwhile, in a place the test can reach" };

const Step = struct {
    name: []const u8,
    act: *const fn (*Suite, *zui.EventCx) anyerror!void = nothing,
    done: *const fn (*Suite, *zui.EventCx) anyerror!bool,
    /// Where the system has no such thing, and why.
    except: ?Except = null,
    /// The one system it is for, and why.
    only: ?Except = null,

    fn nothing(_: *Suite, _: *zui.EventCx) !void {}
};

const steps = [_]Step{
    .{ .name = "opens a window with the requested size", .done = Suite.opened },
    .{ .name = "draws on the screen", .done = Suite.drawn },
    .{ .name = "clicks a button", .act = Suite.clickButton, .done = Suite.buttonClicked },
    .{ .name = "focuses a field with a click", .act = Suite.clickField, .done = Suite.fieldFocused },
    .{ .name = "types text", .act = Suite.typeText, .done = Suite.textTyped },
    .{ .name = "runs a keyboard shortcut", .act = Suite.pressShortcut, .done = Suite.shortcutRan },
    .{ .name = "copies the selected text", .act = Suite.copy, .done = Suite.copied },
    .{ .name = "pastes over the selected text", .act = Suite.paste, .done = Suite.pasted },
    .{ .name = "opens a menu", .act = Suite.clickMenu, .done = Suite.menuOpen },
    .{ .name = "chooses a menu item with the keyboard", .act = Suite.chooseItem, .done = Suite.itemChosen },
    .{ .name = "holds the pointer in place", .act = Suite.holdDial, .done = Suite.dialHeld, .except = no_moves },
    .{ .name = "moves a held pointer past the edge of the screen", .act = Suite.turnDial, .done = Suite.dialTurned, .except = no_moves },
    .{ .name = "lets go of the pointer", .act = Suite.releaseDial, .done = Suite.dialReleased, .except = no_moves },
    .{ .name = "returns the pointer to where it was held", .act = Suite.nudge, .done = Suite.pointerBack, .except = no_moves },
    .{ .name = "shows a list", .act = Suite.showList, .done = Suite.listShown },
    .{ .name = "scrolls with the mouse wheel", .act = Suite.turnWheel, .done = Suite.scrolled, .except = .{ .on = .macos, .why = "wheel events cannot be sent without the Accessibility permission" } },
    .{ .name = "resizes the window", .act = Suite.shrink, .done = Suite.isSmaller },
    .{ .name = "draws while an edge of the window is dragged", .act = Suite.dragEdge, .done = Suite.drawnDuring, .only = windows_keeps },
    .{ .name = "returns to the previous size", .act = Suite.shrink, .done = Suite.isSmaller, .only = windows_keeps },
    .{ .name = "enters full screen", .act = Suite.enterFullScreen, .done = Suite.isFullScreen },
    .{ .name = "returns from full screen to the previous size", .act = Suite.leaveFullScreen, .done = Suite.isSmaller },
    .{ .name = "maximizes the window", .act = Suite.toggleMaximize, .done = Suite.isMaximized, .except = .{ .on = .wayland, .why = "Sway does not maximize windows" } },
    .{ .name = "restores the window to the previous size", .act = Suite.toggleMaximize, .done = Suite.isSmaller, .except = .{ .on = .wayland, .why = "Sway does not maximize windows" } },
    .{ .name = "minimizes the window", .act = Suite.minimize, .done = Suite.isHidden, .except = .{ .on = .wayland, .why = "Sway does not minimize windows" } },
    .{ .name = "brings the window back", .act = Suite.raise, .done = Suite.isSmaller, .except = .{ .on = .wayland, .why = "Sway does not minimize windows" } },
    .{ .name = "opens a second window", .act = Suite.openSecond, .done = Suite.secondShown },
    .{ .name = "closes the second window", .act = Suite.closeSecond, .done = Suite.secondClosed },
    .{ .name = "receives each input once", .done = Suite.countedOnce },
};

const Report = struct {
    failed: u32 = 0,
    skipped: u32 = 0,
    usable: bool = false,

    fn say(comptime fmt: []const u8, args: anytype) void {
        std.debug.print(fmt ++ "\n", args);
    }
};

const Suite = struct {
    io: std.Io,
    input: Input,
    report: *Report,
    folder: []const u8,

    step: usize = 0,
    acted_ms: ?i64 = null,
    steady_since_ms: ?i64 = null,

    listing: bool = false,
    list: kit.List = .{},
    line: zui.TextField = .{},
    clicks: u32 = 0,
    greetings: u32 = 0,
    choices: u32 = 0,
    turned: f32 = 0,
    edge: struct { held: std.atomic.Value(bool) = .init(false), width: f32 = 0, widths: u32 = 0 } = .{},
    second: struct { size: [2]f32 = .{ 0, 0 }, close: bool = false, closed: bool = false } = .{},

    const field: zui.Element.Key = .of("field");

    pub fn mounted(self: *Suite, cx: *zui.EventCx) !void {
        _ = try cx.after(poll_ms, self, poll);
    }

    pub fn deinit(self: *Suite, app: *zui.App) void {
        self.list.deinit(app);
        self.line.deinit(app);
    }

    fn poll(self: *Suite, cx: *zui.EventCx) !void {
        if (self.step == steps.len) return cx.quit();
        const s = steps[self.step];
        if (s.except) |x| if (x.on == self.input.system()) {
            Report.say("skip  {s}: {s}", .{ s.name, x.why });
            self.report.skipped += 1;
            return self.next(cx);
        };
        if (s.only) |x| if (x.on != self.input.system()) {
            Report.say("skip  {s}: {s}", .{ s.name, x.why });
            self.report.skipped += 1;
            return self.next(cx);
        };
        const now = self.nowMs();
        const since = self.acted_ms orelse {
            self.acted_ms = now;
            s.act(self, cx) catch |err| return self.fail(cx, @errorName(err));
            cx.notify();
            _ = try cx.after(poll_ms, self, poll);
            return;
        };
        if (s.done(self, cx) catch |err| return self.fail(cx, @errorName(err))) {
            const steady = self.steady_since_ms orelse now;
            self.steady_since_ms = steady;
            if (self.nowMs() - steady >= steady_ms) {
                if (self.step == 0) self.report.usable = true;
                Report.say("ok    {s} ({d} ms)", .{ s.name, steady - since });
                return self.next(cx);
            }
        } else {
            self.steady_since_ms = null;
            if (now - since >= limit_ms) return self.fail(cx, "timed out");
        }
        _ = try cx.after(poll_ms, self, poll);
    }

    fn next(self: *Suite, cx: *zui.EventCx) !void {
        self.step += 1;
        self.acted_ms = null;
        self.steady_since_ms = null;
        _ = try cx.after(0, self, poll);
    }

    fn fail(self: *Suite, cx: *zui.EventCx, why: []const u8) !void {
        const w = cx.window.?;
        Report.say("FAIL  {s}: {s}", .{ steps[self.step].name, why });
        Report.say("      window {d}x{d} at scale {d}, visible {}, maximized {}, full screen {}; field \"{s}\"; {d} clicks, {d} shortcuts, {d} menu choices; dial at {d}; list at {d}; {d} sizes drawn in a drag", .{
            w.size[0],        w.size[1],   w.scale,        w.visible,    w.maximized.peek(), w.full_screen.peek(),
            self.line.text(), self.clicks, self.greetings, self.choices, self.turned,        self.list.scroll.offset[1],
            self.edge.widths,
        });
        self.report.failed += 1;
        var buf: [64]u8 = undefined;
        const name = std.fmt.bufPrint(&buf, "failed-step-{d}.png", .{self.step + 1}) catch unreachable;
        screen.capture(cx.app.gpa, self.io, self.input.system(), self.folder, name) catch |err| Report.say("      no screenshot: {t}", .{err});
        // Without a usable window the other steps say nothing about ZUI.
        if (!self.report.usable) return cx.quit();
        try self.next(cx);
    }

    fn nowMs(self: *Suite) i64 {
        return std.Io.Clock.awake.now(self.io).toMilliseconds();
    }

    fn sizeIs(cx: *zui.EventCx, size: [2]u32) bool {
        const now = cx.window.?.size;
        return @abs(now[0] - @as(f32, @floatFromInt(size[0]))) < 1 and @abs(now[1] - @as(f32, @floatFromInt(size[1]))) < 1;
    }

    fn opened(self: *Suite, cx: *zui.EventCx) !bool {
        return cx.window.?.drawn and sizeIs(cx, window_size) and self.input.focused();
    }

    fn drawn(self: *Suite, cx: *zui.EventCx) !bool {
        const scale = cx.window.?.scale;
        const seen = try screen.count(cx.app.gpa, self.io, self.input.system(), self.folder, marker);
        return @as(f32, @floatFromInt(seen)) > marker_size * marker_size * scale * scale * 0.9;
    }

    fn at(cx: *zui.EventCx, x: f32, y: f32) Input.Point {
        return .{ .x = x, .y = y, .height = cx.window.?.size[1], .scale = cx.window.?.scale };
    }

    fn clickButton(self: *Suite, cx: *zui.EventCx) !void {
        try self.input.click(at(cx, 60, 40));
    }

    fn buttonClicked(self: *Suite, _: *zui.EventCx) !bool {
        return self.clicks == 1;
    }

    fn clickField(self: *Suite, cx: *zui.EventCx) !void {
        try self.input.click(at(cx, 60, 100));
    }

    fn fieldFocused(_: *Suite, cx: *zui.EventCx) !bool {
        return cx.window.?.input.focused == field;
    }

    fn typeText(self: *Suite, _: *zui.EventCx) !void {
        for ([_]Input.Key{ .z, .u, .i }) |k| try self.input.press(k, .plain);
    }

    fn textTyped(self: *Suite, _: *zui.EventCx) !bool {
        return std.mem.eql(u8, self.line.text(), "zui");
    }

    fn pressShortcut(self: *Suite, _: *zui.EventCx) !void {
        try self.input.press(.u, .shortcut);
    }

    fn shortcutRan(self: *Suite, _: *zui.EventCx) !bool {
        return self.greetings == 1;
    }

    fn copy(self: *Suite, _: *zui.EventCx) !void {
        try self.input.press(.a, .shortcut);
        try self.input.press(.c, .shortcut);
    }

    fn copied(_: *Suite, cx: *zui.EventCx) !bool {
        const text = cx.clipboardText(cx.app.gpa) catch return false;
        defer cx.app.gpa.free(text);
        return std.mem.eql(u8, text, "zui");
    }

    fn paste(self: *Suite, cx: *zui.EventCx) !void {
        try cx.setClipboardText("pasted");
        try self.input.press(.v, .shortcut);
    }

    fn pasted(self: *Suite, _: *zui.EventCx) !bool {
        return std.mem.eql(u8, self.line.text(), "pasted");
    }

    fn clickMenu(self: *Suite, cx: *zui.EventCx) !void {
        try self.input.click(at(cx, 60, 160));
    }

    fn menuOpen(_: *Suite, cx: *zui.EventCx) !bool {
        return cx.window.?.frame.overlays.items.len > 0;
    }

    fn chooseItem(self: *Suite, _: *zui.EventCx) !void {
        try self.input.press(.down, .plain);
        try self.input.press(.enter, .plain);
    }

    fn itemChosen(self: *Suite, _: *zui.EventCx) !bool {
        return self.choices == 1;
    }

    const dial: [2]f32 = .{ 430, 160 };
    const far = 3000;

    fn holdDial(self: *Suite, cx: *zui.EventCx) !void {
        try self.input.pressDown(at(cx, dial[0], dial[1]));
    }

    fn dialHeld(_: *Suite, cx: *zui.EventCx) !bool {
        return cx.window.?.input.holding;
    }

    fn turnDial(self: *Suite, _: *zui.EventCx) !void {
        for (0..10) |_| try self.input.moveBy(-far / 10);
    }

    fn dialTurned(self: *Suite, _: *zui.EventCx) !bool {
        // The system may speed up or slow down a mouse.
        return self.turned < -far / 2;
    }

    fn releaseDial(self: *Suite, _: *zui.EventCx) !void {
        try self.input.release();
    }

    fn dialReleased(_: *Suite, cx: *zui.EventCx) !bool {
        return !cx.window.?.input.holding;
    }

    fn nudge(self: *Suite, _: *zui.EventCx) !void {
        try self.input.moveBy(4);
    }

    fn pointerBack(_: *Suite, cx: *zui.EventCx) !bool {
        const p = cx.window.?.input.pointer orelse return false;
        return p[0] > dial[0] and p[0] < dial[0] + 20 and @abs(p[1] - dial[1]) < 2;
    }

    fn holdPointer(_: *Suite, cx: *zui.EventCx) void {
        cx.holdPointer();
    }

    fn turn(self: *Suite, e: *zui.MouseEvent) void {
        if (e.held != null) self.turned += e.delta[0];
    }

    fn showList(self: *Suite, _: *zui.EventCx) !void {
        self.listing = true;
    }

    fn listShown(self: *Suite, _: *zui.EventCx) !bool {
        return self.list.scroll.max[1] > 0;
    }

    fn turnWheel(self: *Suite, cx: *zui.EventCx) !void {
        try self.input.wheelDown(at(cx, 200, 200));
    }

    fn scrolled(self: *Suite, _: *zui.EventCx) !bool {
        return self.list.scroll.offset[1] > 0;
    }

    fn shrink(_: *Suite, cx: *zui.EventCx) !void {
        cx.resizeWindow(smaller);
    }

    fn isSmaller(_: *Suite, cx: *zui.EventCx) !bool {
        const w = cx.window.?;
        return sizeIs(cx, smaller) and w.visible and !w.full_screen.peek() and !w.maximized.peek();
    }

    /// How many sizes are to be drawn, and how long the edge is dragged for them at most.
    const sizes = 10;
    const pulls = 250;

    fn dragEdge(self: *Suite, cx: *zui.EventCx) !void {
        const size = cx.window.?.size;
        self.edge.width = size[0];
        self.edge.held.store(true, .release);
        try self.input.pressDown(at(cx, size[0] + 3, size[1] / 2));
        // The main thread is the system's until the button is released.
        (try std.Thread.spawn(.{}, pullEdge, .{self})).detach();
    }

    fn pullEdge(self: *Suite) void {
        for (0..pulls) |i| {
            if (@atomicLoad(u32, &self.edge.widths, .monotonic) >= sizes) break;
            self.io.sleep(.fromMilliseconds(20), .awake) catch {};
            self.input.moveBy(if (i / 40 % 2 == 0) 4 else -4) catch {};
        }
        self.edge.held.store(false, .release);
        self.input.release() catch {};
    }

    fn drawnDuring(self: *Suite, _: *zui.EventCx) !bool {
        return !self.edge.held.load(.acquire) and self.edge.widths >= sizes;
    }

    fn enterFullScreen(_: *Suite, cx: *zui.EventCx) !void {
        cx.setFullScreen(true);
    }

    fn isFullScreen(_: *Suite, cx: *zui.EventCx) !bool {
        const w = cx.window.?;
        return w.full_screen.peek() and isLarger(w.size);
    }

    fn isLarger(size: [2]f32) bool {
        return size[0] > smaller[0] and size[1] > smaller[1];
    }

    fn leaveFullScreen(_: *Suite, cx: *zui.EventCx) !void {
        cx.setFullScreen(false);
    }

    fn toggleMaximize(_: *Suite, cx: *zui.EventCx) !void {
        cx.toggleMaximize();
    }

    fn isMaximized(_: *Suite, cx: *zui.EventCx) !bool {
        const w = cx.window.?;
        return w.maximized.peek() and isLarger(w.size);
    }

    fn minimize(_: *Suite, cx: *zui.EventCx) !void {
        cx.minimizeWindow();
    }

    fn isHidden(_: *Suite, cx: *zui.EventCx) !bool {
        return !cx.window.?.visible;
    }

    fn raise(_: *Suite, cx: *zui.EventCx) !void {
        cx.raiseWindow();
    }

    fn openSecond(self: *Suite, cx: *zui.EventCx) !void {
        _ = try cx.openWindow(Second, .{ .suite = self }, .{ .title = "Second window", .size = second_size });
    }

    fn secondShown(self: *Suite, _: *zui.EventCx) !bool {
        return self.second.size[0] == second_size[0] and self.second.size[1] == second_size[1];
    }

    fn closeSecond(self: *Suite, _: *zui.EventCx) !void {
        self.second.close = true;
    }

    fn secondClosed(self: *Suite, _: *zui.EventCx) !bool {
        return self.second.closed;
    }

    fn countedOnce(self: *Suite, _: *zui.EventCx) !bool {
        return self.clicks == 1 and self.greetings == 1 and self.choices == 1;
    }

    pub fn render(self: *Suite, cx: *zui.RenderCx) *zui.Element {
        const width = cx.windowSize()[0];
        if (self.edge.held.load(.acquire) and width != self.edge.width) {
            self.edge.width = width;
            @atomicStore(u32, &self.edge.widths, self.edge.widths + 1, .monotonic);
        }
        const page = if (self.listing)
            kit.list(cx, .{ .count = 1000, .row_height = .px(30), .list = &self.list, .label = "Rows", .style = .{ .height = .pct(100) } }, self, row)
        else
            ui.div(cx, .{}).children(.{
                placed(cx, 24, 24, kit.button(cx, .{ .text = "Button", .on_click = .on0(cx, self, clicked) })),
                placed(cx, 24, 84, ui.input(cx, .{ .focus = field, .placeholder = "Field", .style = .{ .width = .px(200), .height = .px(32) } }, &self.line)),
                placed(cx, 24, 144, kit.menuButton(cx, .{ .button = .{ .text = "Menu" }, .items = &.{.{ .text = "Item", .on_click = .on0(cx, self, chosen) }} })),
                placed(cx, 400, 24, ui.div(cx, .{ .style = .{ .width = .px(marker_size), .height = .px(marker_size), .background = .hex("#ff00aa") } })),
                placed(cx, 400, 130, ui.div(cx, .{ .style = .{ .width = .px(60), .height = .px(60), .background = .hex("#3355ff") }, .on_mouse_down = .on0(cx, self, holdPointer), .on_mouse_move = .on0(cx, self, turn) })),
            });
        return ui.div(cx, .{ .actions = &.{.on0(cx, self, greeted)}, .style = .{ .height = .pct(100) } }).child(page);
    }

    fn placed(cx: *zui.RenderCx, left: f32, top: f32, el: *zui.Element) *zui.Element {
        return ui.div(cx, .{ .style = .{ .position = .absolute, .inset = .{ .left = .px(left), .top = .px(top) } } }).child(el);
    }

    fn row(_: *Suite, cx: *zui.RenderCx, r: kit.Row) *zui.Element {
        return ui.div(cx, .{}).child(ui.fmt(cx, "Row {d}", .{r.index + 1}));
    }

    fn clicked(self: *Suite, _: *zui.EventCx) void {
        self.clicks += 1;
    }

    fn chosen(self: *Suite, _: *zui.EventCx) void {
        self.choices += 1;
    }

    fn greeted(self: *Suite, _: *zui.EventCx, _: *const Greet) void {
        self.greetings += 1;
    }
};

const Second = struct {
    suite: *Suite,

    pub fn mounted(self: *Second, cx: *zui.EventCx) !void {
        _ = try cx.after(poll_ms, self, poll);
    }

    pub fn deinit(self: *Second, _: *zui.App) void {
        self.suite.second.closed = true;
    }

    fn poll(self: *Second, cx: *zui.EventCx) !void {
        if (self.suite.second.close) return cx.closeWindow();
        _ = try cx.after(poll_ms, self, poll);
    }

    pub fn render(self: *Second, cx: *zui.RenderCx) *zui.Element {
        self.suite.second.size = cx.windowSize();
        return ui.div(cx, .{ .style = .{ .padding = .px(24) } }).child("Second window");
    }
};

fn watch(io: std.Io) void {
    io.sleep(.fromSeconds(total_limit_s), .awake) catch return;
    Report.say("FAIL  did not finish within {d} seconds", .{total_limit_s});
    std.process.exit(1);
}

pub fn main(init: std.process.Init) !void {
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    if (args.len != 2) return error.ExpectedFolder;
    try std.Io.Dir.cwd().createDirPath(init.io, args[1]);
    (try std.Thread.spawn(.{}, watch, .{init.io})).detach();

    var report: Report = .{};
    run(init, args[1], &report) catch |err| {
        Report.say("FAIL  {t}", .{err});
        std.process.exit(if (report.usable) 1 else 2);
    };
    Report.say("{d} passed, {d} failed, {d} not supported here", .{ steps.len - report.failed - report.skipped, report.failed, report.skipped });
    if (report.failed > 0) std.process.exit(if (report.usable) 1 else 2);
}

fn run(init: std.process.Init, folder: []const u8, report: *Report) !void {
    var input: Input = try .init(init.gpa, init.io, init.environ_map);
    defer input.deinit();
    Report.say("Desktop tests on {t} {t}", .{ input.system(), builtin.cpu.arch });
    const app = try zui.App.create(init.gpa, .{ .io = init.io });
    defer app.destroy();
    try app.keymap.bind("primary-u", .of(Greet{}), "");
    try app.run(try app.view(Suite, .{ .io = init.io, .input = input, .report = report, .folder = folder }), .{ .title = "ZUI desktop tests", .size = window_size });
}
