//! Toasts: short notices that come and go at a corner of the window without taking focus.
//! Push one from anywhere with `kit.toast`; render `kit.toaster` once, in the root view.
//!
//!   kit.toast(cx, .{ .text = "Saved", .kind = .success })
//!   kit.toast(cx, .{ .text = "Moved to trash", .action = .{ .text = "Undo", .on_click = .of(self, View.undo) } })

const std = @import("std");
const reactive = @import("reactive");
const element = @import("element");
const App = @import("app").App;
const kit = @import("root.zig");

const ui = element.ui;
const Element = element.Element;
const Handler = element.Handler;
const MouseEvent = element.MouseEvent;
const RenderCx = App.RenderCx;
const EventCx = App.EventCx;

pub const Kind = enum { info, success, warning, @"error" };

pub const Toast = struct {
    /// Copied.
    text: []const u8,
    /// A second, quieter line. Copied.
    description: []const u8 = "",
    kind: Kind = .info,
    /// How long it shows; 0 keeps it until closed.
    ms: i64 = 4000,
    action: ?Action = null,

    /// A button on the toast that closes it after running. Text and handler are copied; what
    /// `.of(ptr, f)` points at must live as long as the toast.
    pub const Action = struct { text: []const u8, on_click: Handler(MouseEvent) };
};

/// At most this many show; pushing another closes the oldest.
pub const max_shown = 4;

const Entry = struct {
    id: u64,
    toast: Toast,
    until: ?i64,
    timer: ?App.TimerId = null,
};

/// The app's toasts, as `kit.toast` pushes them.
pub const Toasts = struct {
    items: std.ArrayList(Entry) = .empty,
    next: u64 = 1,
    changed: reactive.Signal(u64) = .init(0),
    /// Set by `toast` and `toaster`, for the timers that close toasts.
    app: ?*App = null,

    pub fn deinit(self: *Toasts, app: *App) void {
        for (self.items.items) |e| free(app, e);
        self.items.deinit(app.gpa);
    }

    fn free(app: *App, e: Entry) void {
        if (e.timer) |t| app.cancel(t);
        app.gpa.free(e.toast.text);
        app.gpa.free(e.toast.description);
        if (e.toast.action) |a| {
            app.gpa.free(a.text);
            a.on_click.drop(app.gpa);
        }
    }

    fn push(self: *Toasts, app: *App, t: Toast) error{OutOfMemory}!void {
        var copy = t;
        copy.text = try app.gpa.dupe(u8, t.text);
        errdefer app.gpa.free(copy.text);
        copy.description = try app.gpa.dupe(u8, t.description);
        errdefer app.gpa.free(copy.description);
        copy.action = null;
        if (t.action) |a| {
            const text = try app.gpa.dupe(u8, a.text);
            errdefer app.gpa.free(text);
            copy.action = .{ .text = text, .on_click = try a.on_click.keep(app.gpa) };
        }
        errdefer if (copy.action) |a| {
            app.gpa.free(a.text);
            a.on_click.drop(app.gpa);
        };
        // Everything that can fail first: once the toast is in the list, it owns its strings.
        try self.items.ensureUnusedCapacity(app.gpa, 1);
        const timer = if (t.ms > 0) try app.after(t.ms, self, expire) else null;
        self.items.appendAssumeCapacity(.{ .id = self.next, .toast = copy, .until = if (t.ms > 0) app.now_ms +| t.ms else null, .timer = timer });
        self.next += 1;
        while (self.items.items.len > max_shown) free(app, self.items.orderedRemove(0));
        self.bump(app);
    }

    fn bump(self: *Toasts, app: *App) void {
        self.changed.set(app, self.changed.peek() +% 1);
    }

    /// Closes the toasts whose time is up.
    fn expire(self: *Toasts) void {
        const app = self.app orelse return;
        var i: usize = 0;
        var any = false;
        while (i < self.items.items.len) {
            const e = self.items.items[i];
            if (e.until) |u| if (u <= app.now_ms) {
                free(app, self.items.orderedRemove(i));
                any = true;
                continue;
            };
            i += 1;
        }
        if (any) self.bump(app);
    }

    fn close(self: *Toasts, cx: *EventCx, id: u64) void {
        for (self.items.items, 0..) |e, i| if (e.id == id) {
            free(cx.app, self.items.orderedRemove(i));
            self.bump(cx.app);
            return;
        };
    }

    fn act(self: *Toasts, cx: *EventCx, e: *MouseEvent, id: u64) void {
        for (self.items.items) |entry| if (entry.id == id) {
            if (entry.toast.action) |a| a.on_click.call(e);
            break;
        };
        self.close(cx, id);
    }
};

/// Shows `t` in the app's toaster. Takes any context: `*EventCx`, `*RenderCx` or `*App`.
pub fn toast(cx: anytype, t: Toast) void {
    const app: *App = if (@TypeOf(cx) == *App) cx else cx.app;
    const ts = app.global(Toasts) catch return;
    ts.app = app;
    ts.push(app, t) catch {};
}

pub const ToasterOptions = struct {
    /// Insets from the window's corner; bottom right by default.
    style: ?@import("style").Style = null,
};

/// Where toasts show. Render it once, in the root view.
pub fn toaster(cx: *RenderCx, opts: ToasterOptions) *Element {
    const l = kit.look(cx);
    const ts = cx.app.global(Toasts) catch return @constCast(ui.none);
    ts.app = cx.app;
    _ = ts.changed.get(cx);
    const stack = ui.div(cx, .{ .overlay = .{ .anchor = .window }, .class = &.{&l.toaster}, .style = opts.style });
    for (ts.items.items) |e| {
        const t = e.toast;
        const loud = t.kind == .@"error";
        const icon = switch (t.kind) {
            .info => l.info_icon,
            .success => l.success_icon,
            .warning => l.warning_icon,
            .@"error" => l.error_icon,
        };
        const icon_class = switch (t.kind) {
            inline else => |k| &@field(l.toast_icon, @tagName(k)),
        };
        stack.add(ui.div(cx, .{
            .key = .of(e.id),
            .class = &.{&l.toast},
            .leave = &l.toast_leave,
            .a11y = .{ .role = if (loud) .alert else .status, .live = if (loud) .assertive else .polite },
        }).children(.{
            ui.icon(cx, .{ .class = &.{icon_class} }, icon, 16),
            ui.div(cx, .{ .class = &.{&l.toast_text} }).children(.{
                t.text,
                if (t.description.len > 0) ui.div(cx, .{ .class = &.{&l.toast_description} }).child(t.description) else null,
            }),
            if (t.action) |a| kit.button(cx, .{ .text = a.text, .size = .sm, .on_click = .on(cx, ts, Toasts.act, .{e.id}) }) else null,
            kit.button(cx, .{ .icon = l.close_icon, .label = "Close", .variant = .ghost, .size = .sm, .on_click = .on(cx, ts, Toasts.close, .{e.id}) }),
        }));
    }
    return stack;
}
