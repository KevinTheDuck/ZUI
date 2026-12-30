//! The context passed to event and action handlers. Provides access to the app, the window that
//! dispatched the event and the view the handler is bound to.

const std = @import("std");
const core = @import("core");
const element = @import("element");
const image_mod = @import("image");
const input = @import("input");
const reactive = @import("reactive");
const style = @import("style");
const App = @import("App.zig");
const Menus = @import("Menus.zig");
const Window = @import("Window.zig");
const binding = @import("binding.zig");
const Element = element.Element;

const EventCx = @This();

app: *App,
graph: *reactive.Graph,
window: ?*Window,
view: core.Id,

pub fn notify(self: *const EventCx) void {
    if (self.app.views.get(self.view)) |n| {
        n.*.dirty = true;
        self.app.wantFrame();
        self.app.views_version +%= 1;
    }
}

pub fn focus(self: *const EventCx, key: Element.Key) void {
    if (self.window) |w| {
        w.input.focus(key);
        w.dirty = true;
    }
}

/// Gives focus back to `key`, as when what covered it closes. Where there is an on-screen
/// keyboard, it stays away until the user taps the field.
pub fn refocus(self: *const EventCx, key: Element.Key) void {
    if (self.window) |w| {
        w.input.refocus(key);
        w.dirty = true;
    }
}

/// Hides the pointer and keeps it in place until the pressed button is released. Moves continue
/// past the edges of the window and the screen, for dragging without limits such as turning a 3D
/// view or changing a number: `MouseEvent.delta` and `PanEvent.delta` have the distance. Call it in
/// `on_mouse_down` or when a pan starts. Has no effect on touch.
pub fn holdPointer(self: *const EventCx) void {
    if (self.window) |w| w.input.holdPointer();
}

pub fn blur(self: *const EventCx) void {
    self.focus(.none);
}

/// Clears the text selection of the window.
pub fn clearSelection(self: *const EventCx) void {
    if (self.window) |w| {
        w.input.clearSelection();
        w.dirty = true;
    }
}

/// Returns the selected text of the window, or an empty string. Caller owns the returned
/// memory.
pub fn selectedText(self: *const EventCx, gpa: std.mem.Allocator) error{OutOfMemory}![]u8 {
    const w = self.window orelse return gpa.alloc(u8, 0);
    return w.input.selectedText(&w.frame, gpa);
}

/// Scrolls the focused element into view on the next frame.
pub fn scrollToFocus(self: *const EventCx) void {
    if (self.window) |w| {
        w.input.reveal = true;
        w.dirty = true;
    }
}

pub fn revealFocus(self: *const EventCx, key: Element.Key) void {
    if (self.window) |w| {
        w.input.focus(key);
        w.input.reveal = true;
        w.dirty = true;
    }
}

/// Scrolls the element with this key or focus key into view by the smallest possible distance.
/// Does not move focus.
pub fn scrollTo(self: *const EventCx, key: Element.Key) void {
    self.scrollIntoView(key, .{});
}

/// Scrolls the element with this key into view with the given alignment and animation:
/// `cx.scrollIntoView(.of("check"), .{ .alignment = .center, .smooth = true })`.
pub fn scrollIntoView(self: *const EventCx, key: Element.Key, how: input.Input.Reveal) void {
    if (self.window) |w| {
        w.input.reveal_key = key;
        w.input.reveal_how = how;
        w.dirty = true;
    }
}

/// Dispatches an action to the nearest handler, starting from the focused element:
/// `cx.dispatch(.of(Save{}))`. Returns whether the action was handled.
pub fn dispatch(self: *const EventCx, action: element.Action) bool {
    const w = self.window orelse return false;
    const ran = w.input.dispatch(&w.frame, action);
    // An input's own edits have no view to say they changed something.
    if (ran) w.dirty = true;
    return ran;
}

/// Reveals the changes of the next frame in an expanding circle. See `App.reveal`.
pub fn reveal(self: *const EventCx, r: App.Reveal) void {
    self.app.reveal(r);
}

/// Sets the color scheme: `cx.setScheme(.dark)`. See `App.setScheme`.
pub fn setScheme(self: *const EventCx, to: App.Scheme) void {
    self.app.setScheme(to);
}

pub fn setTheme(self: *const EventCx, theme: *const style.Theme) void {
    self.app.setTheme(theme);
}

/// Calls `f(ctx)` or `f(ctx, cx)` after `ms` milliseconds: `cx.after(700, self, Setup.poll)`.
/// See `App.after`.
pub fn after(self: *const EventCx, ms: i64, ctx: anytype, comptime f: anytype) error{OutOfMemory}!App.TimerId {
    return self.app.afterFor(self.window, self.view, ms, ctx, f);
}

/// Opens `url` with its default application. Returns whether it succeeded.
pub fn openUrl(self: *const EventCx, url: []const u8) bool {
    return self.app.openUrl(url);
}

/// Opens the system's file dialog, then calls `land` on the main thread with `owner` and the
/// selected paths. The list is empty if the dialog was cancelled. `owner` must be the view of
/// this handler. See `App.chooseFiles`.
pub fn chooseFiles(self: *const EventCx, owner: anytype, opts: App.FileDialog, comptime land: fn (@TypeOf(owner), *EventCx, []const []const u8) void) error{ OutOfMemory, Unsupported }!void {
    return self.app.chooseFiles(self.window, self.view, owner, opts, land);
}

/// Runs `job` on a worker thread, then calls `land` on the main thread: `cx.spawn(self, Clone{
/// .url = url }, Library.cloned)`. `owner` must be the view of this handler. Use `Job` to
/// cancel a job or display its progress.
pub fn spawn(self: *const EventCx, owner: anytype, job: anytype, comptime land: fn (@TypeOf(owner), *EventCx, *@TypeOf(job)) void) error{OutOfMemory}!void {
    return self.app.spawn(self.window, self.view, owner, job, land);
}

pub fn createView(self: *const EventCx, comptime T: type, value: T) error{OutOfMemory}!App.View(T) {
    return self.app.view(T, value);
}

/// Returns the image from `source` and starts loading it on first use.
pub fn image(self: *const EventCx, source: image_mod.Source) *const image_mod.Entry {
    return self.app.images.get(source, self.app.now_ms);
}

pub fn global(self: *const EventCx, comptime T: type) App.GlobalError(T)!*T {
    return self.app.global(T);
}

pub fn openWindow(self: *const EventCx, comptime T: type, value: T, opts: App.WindowOptions) error{OutOfMemory}!App.View(T) {
    return self.app.openWindow(T, value, opts);
}

pub fn closeWindow(self: *const EventCx) void {
    if (self.app.innerOf(self.window, self.view)) |w| w.act(.close) else if (self.window) |w| w.requestWindowAction(.close);
}

pub fn minimizeWindow(self: *const EventCx) void {
    if (self.app.innerOf(self.window, self.view)) |w| w.act(.minimize) else if (self.window) |w| w.requestWindowAction(.minimize);
}

pub fn toggleMaximize(self: *const EventCx) void {
    if (self.app.innerOf(self.window, self.view)) |w| w.act(.toggle_maximize) else if (self.window) |w| w.requestWindowAction(.toggle_maximize);
}

/// Enters or leaves full screen.
pub fn setFullScreen(self: *const EventCx, on: bool) void {
    if (self.window) |w| w.pending.full_screen = on;
}

pub fn toggleFullScreen(self: *const EventCx) void {
    if (self.window) |w| w.pending.full_screen = !(w.pending.full_screen orelse w.full_screen.peek());
}

/// Keeps the window above other windows. Has no effect on Wayland.
pub fn setAlwaysOnTop(self: *const EventCx, on: bool) void {
    if (self.window) |w| w.pending.always_on_top = on;
}

/// Moves the window, in desktop coordinates. Has no effect on Wayland.
pub fn moveWindow(self: *const EventCx, to: [2]i32) void {
    if (self.app.innerOf(self.window, self.view)) |w| w.move(to) else if (self.window) |w| w.pending.position = to;
}

/// Resizes the window, in logical pixels.
pub fn resizeWindow(self: *const EventCx, size: [2]u32) void {
    if (self.app.innerOf(self.window, self.view)) |w| w.resize(size) else if (self.window) |w| w.pending.size = size;
}

/// Hides the window. Use `raiseWindow` to display it again.
pub fn hideWindow(self: *const EventCx) void {
    if (self.app.innerOf(self.window, self.view)) |w| w.show(false) else if (self.window) |w| w.pending.hide = true;
}

/// Displays a system notification. See `Menus.Notification`.
pub fn showNotification(self: *const EventCx, n: Menus.Notification) error{OutOfMemory}!void {
    return self.app.showNotification(n);
}

/// Displays the window and brings it to the front. If the system prevents this, the window
/// requests attention instead.
pub fn raiseWindow(self: *const EventCx) void {
    if (self.app.innerOf(self.window, self.view)) |w| w.show(true) else if (self.window) |w| w.pending.raise = true;
}

/// Closes all windows and exits. See `App.quit`.
pub fn quit(self: *const EventCx) void {
    self.app.quit();
}

/// Returns the time of the window's clock in milliseconds, for scroll animations:
/// `scroll.animateBy(.{ 0, 100 }, .keyboard, cx.now())`.
pub fn now(self: *const EventCx) i64 {
    return if (self.window) |w| w.now_ms else 0;
}

/// Returns the time in milliseconds since the last key, button or wheel input in the window.
/// Returns null if there was none, or if the window is unfocused or hidden.
pub fn sinceInput(self: *const EventCx) ?i64 {
    const w = self.window orelse return null;
    return w.now_ms - (w.used_ms orelse return null);
}

pub fn setWindowTitle(self: *const EventCx, title: []const u8) error{OutOfMemory}!void {
    if (self.app.innerOf(self.window, self.view)) |w| try w.setTitle(title) else if (self.window) |w| try w.setTitle(title);
}

/// What `Handler(E).on` calls. The handler lasts until the next frame, or for as long as what
/// it is given to keeps it, as a toast does.
pub fn bindHandler(self: *const EventCx, comptime E: type, ptr: anytype, comptime f: anytype, args: anytype) element.Handler(E) {
    return binding.bind(self.app, self.view, self.app.handlers.allocator(), E, ptr, f, args) catch |e| {
        binding.heed(self.app, @as(error{OutOfMemory}!void, e));
        return .ignore;
    };
}

pub fn startTextInput(self: *const EventCx) void {
    if (self.window) |w| w.startTextInput();
}

pub fn stopTextInput(self: *const EventCx) void {
    if (self.window) |w| w.stopTextInput();
}

pub fn setTextInputArea(self: *const EventCx, area: Window.TextInputArea) void {
    if (self.window) |w| w.setTextInputArea(area);
}

pub fn clipboardText(self: *const EventCx, gpa: std.mem.Allocator) error{ Clipboard, OutOfMemory }![]u8 {
    return self.app.clipboardText(gpa);
}

pub fn setClipboardText(self: *const EventCx, text_val: []const u8) error{ Clipboard, OutOfMemory }!void {
    return self.app.setClipboardText(text_val);
}
