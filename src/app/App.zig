//! The application. Owns the views, signals, fonts, key bindings and theme, which are shared by all
//! windows.
//!
//! A view is a struct with `pub fn render(self: *T, cx: *RenderCx) *Element`. It renders again when
//! a signal it read changes or when `notify` is called. Otherwise its previous tree is reused.
//! Views are usually created with `RenderCx.mount`. A view created with `App.view` is placed in a
//! tree with `child.element(cx)`, or with `child.withProps(cx, p)` to pass a value to its `props`
//! field.
//!
//! `app.global(T)` returns the shared instance of `T`. `app.watch(&signal, ctx, f)` calls `f` with
//! the old and new value after each change.

const std = @import("std");
const builtin = @import("builtin");
const core = @import("core");
const anim = @import("anim");
const reactive = @import("reactive");
const text = @import("text");
const style = @import("style");
const element = @import("element");
const input = @import("input");
const OwnClipboard = @import("OwnClipboard.zig");
const Window = @import("Window.zig");
const platform = @import("platform");
pub const Images = @import("Images.zig");
pub const Tasks = @import("Tasks.zig");
pub const Job = @import("Job.zig");
pub const Menus = @import("Menus.zig");
const binding = @import("binding.zig");
const views_mod = @import("views.zig");
pub const EventCx = @import("EventCx.zig");
pub const RenderCx = @import("RenderCx.zig");
const ui = element.ui;
const Element = element.Element;

const App = @This();

gpa: std.mem.Allocator,
graph: reactive.Graph,
views: core.SlotMap(*views_mod.Node) = .empty,
fonts: text.Fonts,
/// Images by where they come from (see `image`).
images: Images,
/// Jobs running off the UI thread: see `spawn`.
tasks: Tasks,
/// In use by the render under way (`RenderCx.state`).
stand_ins: ?*views_mod.StandIn = null,
texts: text.Cache = .{},
/// Default family when `Style.font` matches no registered or system family.
default_family: text.Fonts.FamilyId,
keymap: input.Keymap,
themes: struct { light: *const style.Theme, dark: *const style.Theme },
/// Counts `setTheme` calls: a theme rewritten in place keeps its pointer.
theme_version: u64 = 0,
/// Transitions jump and animations play once instantly; see `setReducedMotion`.
reduced_motion: bool = false,
/// The app chose, so that what the system asks for no longer counts.
motion_chosen: bool = false,
/// Whether the system asks for light or dark apps, unknown until a window runs, which keeps it
/// current. What the app shows is `appearance`.
system_theme: reactive.Signal(core.event.SystemTheme) = .init(.unknown),
/// Whether the app follows the system's light or dark, or has its own: see `setScheme`.
scheme: reactive.Signal(Scheme) = .init(.system),
/// Counts the changes of the theme, for `RenderCx.pixels`.
themed: reactive.Signal(u64) = .init(0),
/// The colors styles take by name, in light and in dark: see `setColors`.
colors: struct { light: style.Colors, dark: style.Colors } = .{ .light = style.Theme.light, .dark = style.Theme.dark },
/// `theme` with those colors, as they are now.
shown: style.Theme = .{},
/// The format of dates, times and numbers. `run` initializes the date order, clock and first day of
/// the week from the system unless `system_locale` is false. Names are in English unless changed.
locale: core.Locale = .{},
/// The time where the user is, from the system while `run` runs the app. Without it `now` is
/// always noon on 1 January 2026, so tests see the same day.
wall_clock: ?*const fn (at: ?i64) core.DateTime = null,
/// The last reveal asked for, and how many have been: each window plays the ones it has not.
last_reveal: Reveal = .{},
reveals: u64 = 0,
/// Callbacks waiting for their time, from `after`; `now_ms` is the latest time a window ticked.
timers: std.ArrayList(Timer) = .empty,
/// Views released and trees done leaving, each freed once the window that showed it has drawn
/// without it: until then that window's last frame points into it.
released: std.ArrayList(views_mod.Released) = .empty,
/// Above zero while a handler, timer or draw runs, which what it releases must outlive.
busy: u32 = 0,
/// Being destroyed: nothing released waits any longer.
closing: bool = false,
next_timer: u64 = 1,
now_ms: i64 = 0,
/// The window currently running handlers, ticks, or rendering.
active_window: ?*Window = null,
/// Monotonic id assigned to each `Window` on `init` for single-window view ownership.
next_window_id: u64 = 1,
/// Counts the times a view changed or the theme did: a window whose last frame saw fewer
/// draws a new one.
frames: u64 = 1,
/// Windows the app asked for with `openWindow`, which `run` opens.
opening: std.ArrayList(Opening) = .empty,
/// Incremented whenever any view is created, marked dirty, re-rendered, or released.
views_version: u64 = 0,
globals: std.AutoArrayHashMapUnmanaged(usize, Owned) = .empty,
/// Handlers bound in event handlers. Reset by each frame.
handlers: std.heap.ArenaAllocator,
watchers: core.SlotMap(Watcher) = .empty,
/// The system's while `run` runs the app, else its own.
clipboard: ?Clipboard = null,
own_clipboard: OwnClipboard,
/// The system's file dialogs, or null if they are not available, as in tests.
dialogs: ?Dialogs = null,
/// The app's name to the system, from `Options.id`.
id: ?[:0]const u8 = null,
/// The menus, tray icon and notifications, which the system shows while `run` runs the app.
menus: Menus,
/// Called with errors returned by handlers. Errors are logged when null.
on_error: ?*const fn (app: *App, err: anyerror) void = null,
/// Asked to end, by `quit`.
quitting: bool = false,
/// What brings the app the arguments of its later copies.
only: ?*@import("OnlyInstance.zig") = null,
/// Opens a URL with the system; null where it cannot, as in tests.
open_url: ?*const fn (url: [*:0]const u8) bool = null,

pub const Clipboard = input.editing.Clipboard;

/// Options for `chooseFiles`.
pub const FileDialog = struct {
    kind: platform.Platform.FileDialog.Kind = .open,
    /// File type filters. Extensions are separated by semicolons and have no dot: `.{ .name =
    /// "Archive", .extensions = "zip;tar" }`.
    filters: []const Filter = &.{},
    /// The initial folder or, for `save`, the suggested path.
    default: ?[]const u8 = null,
    many: bool = false,

    pub const Filter = struct { name: []const u8, extensions: []const u8 };
};

pub const Dialogs = struct {
    ctx: *anyopaque,
    show: *const fn (ctx: *anyopaque, gpa: std.mem.Allocator, window: ?*Window, d: platform.Platform.FileDialog, done: platform.Platform.FileDialogDone, done_ctx: *anyopaque) error{OutOfMemory}!void,
};

/// Something the app made and frees: a store.
const Owned = struct {
    ptr: *anyopaque,
    destroy: *const fn (app: *App, ptr: *anyopaque) void,
};

const Watcher = struct {
    ptr: *anyopaque,
    ctx_addr: usize,
    destroy: *const fn (app: *App, ptr: *anyopaque) void,
};

pub const Error = error{OutOfMemory} || text.Fonts.Error;

pub const DefaultFont = union(enum) {
    /// The desktop's own. A browser tells of none: the bundled Outfit there.
    system,
    bytes: struct { name: []const u8 = "Default", data: []const u8 },
};

pub const Options = struct {
    theme: *const style.Theme = &empty_theme,
    /// The `Io` used by background jobs, usually `init.io` from `main`. Child processes inherit its
    /// environment. When null, the app creates an `Io` with an empty environment.
    io: ?std.Io = null,
    /// A reverse domain name such as `com.example.notes`. The system uses it to group windows and
    /// find the installed icon. ZUI uses it to name the folder for persistent data.
    id: ?[:0]const u8 = null,
    default_font: DefaultFont = .system,
    text_cache: TextCache = .{},
};

/// Limits of the cache of shaped paragraphs. Paragraphs drawn in the last two frames are always
/// retained. `idle` is the number of unused paragraphs to retain, and `max` limits the total.
pub const TextCache = struct {
    max: usize = text.Cache.default_max_entries,
    idle: usize = text.Cache.default_idle_entries,
};

const empty_theme: style.Theme = .{};

/// Creates an app on the heap. Release it with `destroy`.
pub fn create(gpa: std.mem.Allocator, opts: Options) Error!*App {
    const app = try gpa.create(App);
    errdefer gpa.destroy(app);
    var fonts = try text.Fonts.init(gpa);
    errdefer fonts.deinit();
    const default_family = switch (opts.default_font) {
        .system => try fonts.addSystemDefault() orelse if (platform.web)
            try fonts.addFamily("Outfit", @import("bundled_fonts").outfit)
        else
            return error.FontLoad,
        .bytes => |b| try fonts.addFamily(b.name, b.data),
    };
    var tasks: Tasks = try .init(gpa, opts.io);
    errdefer tasks.deinit();
    app.* = .{
        .gpa = gpa,
        .graph = .init(gpa),
        .handlers = .init(gpa),
        .fonts = fonts,
        .default_family = default_family,
        .keymap = .init(gpa),
        .images = .init(gpa),
        .tasks = tasks,
        .own_clipboard = .{ .gpa = gpa },
        .menus = .init(gpa),
        .themes = .{ .light = opts.theme, .dark = opts.theme },
        .id = opts.id,
        .texts = .{ .max_entries = opts.text_cache.max, .idle_entries = opts.text_cache.idle },
    };
    app.recolor();
    app.clipboard = app.own_clipboard.clipboard();
    errdefer app.keymap.deinit();
    input.editing.bindDefaults(&app.keymap) catch return error.OutOfMemory;
    app.fonts.openSystemSoon();
    return app;
}

pub fn destroy(app: *App) void {
    if (app.only) |only| only.app = null;
    // Jobs still running end first, told that nobody waits for them, then the views, which cancel what is left of theirs.
    app.tasks.cancelWithin(0, std.math.maxInt(usize));
    app.tasks.finish();
    app.closing = true;
    app.releaseAll();
    // Then stores, newest first, as later ones may use earlier ones. Their `deinit` may still
    // cancel timers, stop watchers and release views, so all of that goes after them.
    while (app.globals.pop()) |kv| kv.value.destroy(app, kv.value.ptr);
    app.globals.deinit(app.gpa);
    app.releaseAll();
    app.handlers.deinit();
    app.own_clipboard.deinit();
    app.menus.deinit();
    app.views.deinit(app.gpa);
    app.released.deinit(app.gpa);
    app.tasks.deinit();
    var ws = app.watchers.iterator();
    while (ws.next()) |id| app.unwatch(.{ .id = id });
    app.watchers.deinit(app.gpa);
    app.timers.deinit(app.gpa);
    for (app.opening.items) |o| app.gpa.free(o.title);
    app.opening.deinit(app.gpa);
    app.keymap.deinit();
    app.texts.deinit(app.gpa);
    app.images.deinit();
    app.fonts.deinit();
    app.graph.deinit();
    app.gpa.destroy(app);
}

fn releaseAll(app: *App) void {
    var it = app.views.iterator();
    while (it.next()) |id| app.releaseId(id);
    // In the order they went: what is mounted in a view goes before it, and may still use it.
    while (app.released.items.len > 0) app.released.orderedRemove(0).free(app);
}

pub const Scheme = enum { system, light, dark };
pub const Appearance = enum { light, dark };

/// Sets the color scheme. The default, `.system`, follows the system setting.
pub fn setScheme(app: *App, to: Scheme) void {
    app.scheme.set(app, to);
    app.recolor();
}

/// What the system asks for: `run` calls it.
pub fn setSystemTheme(app: *App, to: core.event.SystemTheme) void {
    app.system_theme.set(app, to);
    app.recolor();
}

/// Sets the values of the theme colors (such as `.color = .muted`) in light and in dark mode.
pub fn setColors(app: *App, light: style.Colors, dark: style.Colors) void {
    app.colors = .{ .light = light, .dark = dark };
    app.recolor();
}

/// Returns the current appearance and subscribes the calling view to changes. Returns `.light` if
/// the system does not report a preference.
pub fn appearance(app: *App, cx: anytype) Appearance {
    const scheme = app.scheme.get(cx);
    return appearanceOf(scheme, if (scheme == .system) app.system_theme.get(cx) else .unknown);
}

fn appearanceOf(scheme: Scheme, system: core.event.SystemTheme) Appearance {
    return switch (scheme) {
        .light => .light,
        .dark => .dark,
        .system => if (system == .dark) .dark else .light,
    };
}

fn recolor(app: *App) void {
    const theme, const colors = switch (appearanceOf(app.scheme.peek(), app.system_theme.peek())) {
        .light => .{ app.themes.light, app.colors.light },
        .dark => .{ app.themes.dark, app.colors.dark },
    };
    app.shown = theme.*;
    inline for (comptime std.meta.tags(style.ColorName)) |name| {
        app.shown.named.set(name, style.Computed.resolveColor(@field(colors, @tagName(name)), .black, theme));
    }
    app.theme_version +%= 1;
    app.themed.set(app, app.theme_version);
    app.wantFrame();
}

/// Opens a window with `root` as its content. Returns after the last window is closed.
pub fn run(app: *App, root: anytype, opts: @import("run.zig").Options) !void {
    return @import("run.zig").run(app, root, opts);
}

/// Sets the values of the app's own tokens. The theme must outlive its use.
pub fn setTheme(app: *App, theme: *const style.Theme) void {
    app.setThemes(theme, theme);
}

/// Sets the values of the app's own tokens in light and in dark mode. The themes must outlive
/// their use.
pub fn setThemes(app: *App, light: *const style.Theme, dark: *const style.Theme) void {
    app.themes = .{ .light = light, .dark = dark };
    app.recolor();
}

const Timer = struct {
    id: TimerId,
    at_ms: i64,
    ctx: *anyopaque,
    f: *const fn (ctx: *anyopaque, cx: *EventCx) void,
    /// The view and window it was scheduled from, which its `EventCx` acts for.
    view: core.Id,
    window: ?*Window,
};

/// A callback `after` scheduled, to `cancel` it.
pub const TimerId = enum(u64) { _ };

/// Calls `f(ctx)` or `f(ctx, cx)`, where `cx` is an `*EventCx`, on the main thread after `ms`
/// milliseconds, then renders a frame. To repeat, call `after` again from `f`. With
/// `EventCx.after`, `cx` belongs to the same view and window as the caller. `ctx` must remain valid
/// until the call. Timers bound to a view are cancelled when it is released.
pub fn after(app: *App, ms: i64, ctx: anytype, comptime f: anytype) error{OutOfMemory}!TimerId {
    return app.afterFor(null, .none, ms, ctx, f);
}

pub fn afterFor(app: *App, window: ?*Window, view_id: core.Id, ms: i64, ctx: anytype, comptime f: anytype) error{OutOfMemory}!TimerId {
    const Ctx = @TypeOf(ctx);
    const id: TimerId = @fromBackingInt(@intCast(app.next_timer));
    app.next_timer += 1;
    try app.timers.append(app.gpa, .{
        .id = id,
        .at_ms = app.now_ms + @max(ms, 0),
        .ctx = @ptrCast(@constCast(ctx)),
        .f = struct {
            fn call(p: *anyopaque, cx: *EventCx) void {
                const c: Ctx = @ptrCast(@alignCast(p));
                switch (@typeInfo(@TypeOf(f)).@"fn".param_types.len) {
                    1 => binding.heed(cx.app, f(c)),
                    2 => binding.heed(cx.app, f(c, cx)),
                    else => @compileError("a timer's callback takes its context, and an *EventCx if it wants one"),
                }
            }
        }.call,
        .view = view_id,
        .window = window,
    });
    return id;
}

/// Forgets `window`, closing: callbacks scheduled from it run without it.
pub fn forgetWindow(app: *App, window: *Window) void {
    if (app.active_window == window) app.active_window = null;
    app.tasks.forgetWindow(window);
    for (app.timers.items) |*t| if (t.window == window) {
        t.window = null;
    };
}

/// Cancels a callback scheduled with `after`. Has no effect if it was already called.
pub fn cancel(app: *App, id: TimerId) void {
    for (app.timers.items, 0..) |t, i| if (t.id == id) {
        _ = app.timers.orderedRemove(i);
        return;
    };
}

/// Drops the callbacks and background jobs whose context lies in `[start, start + len)`: a
/// view's state, when the view is released, so none runs on freed memory.
pub fn cancelWithin(app: *App, start: usize, len: usize) void {
    if (len == 0) return;
    app.tasks.cancelWithin(start, len);
    var i: usize = 0;
    while (i < app.timers.items.len) {
        const at = @intFromPtr(app.timers.items[i].ctx);
        if (at >= start and at - start < len) _ = app.timers.orderedRemove(i) else i += 1;
    }
}

/// Returns the current local date and time.
pub fn now(app: *const App) core.DateTime {
    if (app.wall_clock) |f| return f(null);
    return .{ .date = .{ .year = 2026, .month = 1, .day = 1 }, .time = .{ .hour = 12 } };
}

/// The date and time it was where the user is, `seconds` after 1970 began in UTC, as file times
/// are given. In tests it is UTC's.
pub fn timeOf(app: *const App, seconds: i64) core.DateTime {
    return if (app.wall_clock) |f| f(seconds) else .utc(seconds);
}

/// Moves the app's clock to `now_ms`, never back: timers scheduled from now count from it.
pub fn advanceClock(app: *App, now_ms: i64) void {
    app.now_ms = @max(app.now_ms, now_ms);
}

/// When the next callback is due, for an event loop that sleeps until then.
pub fn nextTimer(app: *const App) ?i64 {
    var at: ?i64 = null;
    for (app.timers.items) |t| at = if (at) |a| @min(a, t.at_ms) else t.at_ms;
    return at;
}

/// Runs `job` on a worker thread, then calls `land` on the main thread with `owner`, the view with
/// id `view_id`, and the finished job. With `.none` for `view_id`, `owner` must remain valid until
/// then. See `Tasks`.
pub fn spawn(app: *App, window: ?*Window, view_id: core.Id, owner: anytype, job: anytype, comptime land: fn (@TypeOf(owner), *EventCx, *@TypeOf(job)) void) error{OutOfMemory}!void {
    _ = try app.spawnTask(window, view_id, owner, job, land);
}

/// As `spawn`, and the id a `Job` follows it by.
pub fn spawnTask(app: *App, window: ?*Window, view_id: core.Id, owner: anytype, job: anytype, comptime land: fn (@TypeOf(owner), *EventCx, *@TypeOf(job)) void) error{OutOfMemory}!u64 {
    const J = @TypeOf(job);
    const O = @TypeOf(owner);
    const S = struct {
        fn run(p: *anyopaque, io: std.Io, progress: Tasks.Progress) void {
            const j: *J = @ptrCast(@alignCast(p));
            if (@typeInfo(@TypeOf(J.run)).@"fn".param_types.len == 3) j.run(io, progress) else j.run(io);
        }
        fn landed(o: *anyopaque, cx: *anyopaque, p: *anyopaque) void {
            land(@ptrCast(@alignCast(o)), @ptrCast(@alignCast(cx)), @ptrCast(@alignCast(p)));
        }
        fn destroy(gpa: std.mem.Allocator, p: *anyopaque) void {
            const j: *J = @ptrCast(@alignCast(p));
            if (@hasDecl(J, "deinit")) j.deinit(gpa);
            gpa.destroy(j);
        }
    };
    const j = try app.gpa.create(J);
    j.* = job;
    // The job is the task's from here, even if it never starts: its `deinit` runs.
    errdefer S.destroy(app.gpa, j);
    const t = try app.gpa.create(Tasks.Task);
    errdefer app.gpa.destroy(t);
    t.* = .{ .view = view_id, .owner = @ptrCast(@constCast(@as(O, owner))), .job = j, .window = window orelse app.active_window, .run = S.run, .land = S.landed, .destroy = S.destroy };
    try app.tasks.start(t);
    return t.id;
}

/// The folder for the app's own files, such as settings, ending with a path separator and owned by
/// the caller. It is created if needed. Returns null without `Options.id`, or if the system has no
/// such folder.
pub fn dataDir(app: *const App, gpa: std.mem.Allocator) error{OutOfMemory}!?[]u8 {
    return platform.Platform.dataDir(gpa, app.id orelse return null);
}

/// Opens the system's file dialog above `window`, then calls `land` on the main thread with
/// `owner`, the view with id `view_id`, and the selected paths. With `.none` for `view_id`, `owner`
/// must remain valid until then. The list is empty if the dialog was cancelled or failed. Returns `error.Unsupported` if dialogs are not available, as in tests.
pub fn chooseFiles(app: *App, window: ?*Window, view_id: core.Id, owner: anytype, opts: FileDialog, comptime land: fn (@TypeOf(owner), *EventCx, []const []const u8) void) error{ OutOfMemory, Unsupported }!void {
    const dialogs = app.dialogs orelse return error.Unsupported;
    const O = @TypeOf(owner);
    const Chosen = struct {
        gpa: std.mem.Allocator,
        /// What the answer goes through: it outlives the app while the dialog is open.
        hub: *Tasks.Hub,
        task: *Tasks.Task,
        /// The dialog's strings, zero-terminated, which must last until it answers.
        strings: std.ArrayList([:0]u8) = .empty,
        filters: []platform.Platform.FileDialog.Filter = &.{},
        paths: std.ArrayList([]const u8) = .empty,

        const Self = @This();

        fn z(self: *Self, v: []const u8) error{OutOfMemory}![*:0]const u8 {
            const copy = try self.gpa.dupeSentinel(u8, v, 0);
            errdefer self.gpa.free(copy);
            try self.strings.append(self.gpa, copy);
            return copy.ptr;
        }

        fn answered(ctx: *anyopaque, paths: ?[]const [*:0]const u8) void {
            const self: *Self = @ptrCast(@alignCast(ctx));
            // From any thread, and maybe after the app is gone: only the hub is touched.
            if (paths) |ps| for (ps) |p| {
                const copy = self.gpa.dupe(u8, std.mem.span(p)) catch break;
                self.paths.append(self.gpa, copy) catch {
                    self.gpa.free(copy);
                    break;
                };
            };
            Tasks.answer(self.hub, self.task);
        }

        fn run(_: *anyopaque, _: std.Io, _: Tasks.Progress) void {}

        fn landed(o: *anyopaque, cx: *anyopaque, p: *anyopaque) void {
            const self: *Self = @ptrCast(@alignCast(p));
            land(@ptrCast(@alignCast(o)), @ptrCast(@alignCast(cx)), self.paths.items);
        }

        fn destroy(gpa: std.mem.Allocator, p: *anyopaque) void {
            const self: *Self = @ptrCast(@alignCast(p));
            for (self.strings.items) |v| gpa.free(v);
            self.strings.deinit(gpa);
            gpa.free(self.filters);
            for (self.paths.items) |v| gpa.free(v);
            self.paths.deinit(gpa);
            gpa.destroy(self);
        }
    };
    const t = try app.gpa.create(Tasks.Task);
    errdefer app.gpa.destroy(t);
    const chosen = try app.gpa.create(Chosen);
    chosen.* = .{ .gpa = app.gpa, .hub = app.tasks.hub, .task = t };
    t.* = .{ .view = view_id, .owner = @ptrCast(@constCast(@as(O, owner))), .job = chosen, .window = window orelse app.active_window, .run = Chosen.run, .land = Chosen.landed, .destroy = Chosen.destroy };
    errdefer Chosen.destroy(app.gpa, chosen);
    chosen.filters = try app.gpa.alloc(platform.Platform.FileDialog.Filter, opts.filters.len);
    for (opts.filters, chosen.filters) |f, *o| o.* = .{ .name = try chosen.z(f.name), .pattern = try chosen.z(f.extensions) };
    const default = if (opts.default) |d| try chosen.z(d) else null;
    app.tasks.begin(t);
    dialogs.show(dialogs.ctx, app.gpa, window, .{ .kind = opts.kind, .filters = chosen.filters, .default = default, .many = opts.many }, Chosen.answered, chosen) catch |err| {
        app.tasks.abandon(t);
        return err;
    };
}

/// Opens `url` with its default application. Returns whether it succeeded.
pub fn openUrl(app: *App, url: []const u8) bool {
    const open = app.open_url orelse return false;
    const z = app.gpa.dupeSentinel(u8, url, 0) catch return false;
    defer app.gpa.free(z);
    return open(z);
}

/// Hands jobs that are done to their views, waiting for those still running when `wait`, and
/// has those of jobs that reported render again; whether any landed.
pub fn landTasks(app: *App, wait: bool) bool {
    if (wait) app.tasks.finish();
    app.busy += 1;
    defer app.rest();
    var before: u64 = std.math.maxInt(u64);
    while (app.tasks.nextReport(before)) |r| {
        before = r.id;
        const cx: EventCx = .{ .app = app, .graph = &app.graph, .window = null, .view = r.view };
        cx.notify();
    }
    var it = app.tasks.collect();
    const any = it != null;
    while (it) |t| {
        it = t.done_next;
        // Its owner may be state that went away with its view, or before it.
        const live = if (t.view == .none) true else if (app.views.get(t.view)) |n| !n.*.leaving else false;
        t.landing = true;
        if (!t.cancelled and !t.stopped.load(.acquire) and live) {
            const w: ?*Window = if (t.window) |p| @ptrCast(@alignCast(p)) else app.active_window;
            var cx: EventCx = .{ .app = app, .graph = &app.graph, .window = w, .view = t.view };
            t.land(t.owner, &cx, t.job);
            app.wantFrame();
        }
        app.tasks.drop(t);
    }
    return any;
}

/// Runs one job or image load that waits, where the program has no threads to run it: for the
/// loop, after a frame.
pub fn workHere(app: *App) void {
    if (builtin.single_threaded and !app.tasks.runHere()) _ = app.images.loadHere();
}

/// Runs the callbacks due at `now_ms`, in the order they fall due, after landing the jobs
/// that are done.
pub fn runTimers(app: *App, now_ms: i64) void {
    // The clock first: what a job schedules as it lands counts from now.
    app.advanceClock(now_ms);
    _ = app.landTasks(false);
    app.busy += 1;
    defer app.rest();
    // One scheduled by a callback waits for the next round, even if due at once: one that
    // schedules itself again after 0 ms runs once a frame.
    const ceiling = app.next_timer;
    while (true) {
        var due: ?usize = null;
        for (app.timers.items, 0..) |t, i| if (@backingInt(t.id) < ceiling and t.at_ms <= app.now_ms and (due == null or t.at_ms < app.timers.items[due.?].at_ms)) {
            due = i;
        };
        const t = app.timers.orderedRemove(due orelse return);
        var cx: EventCx = .{ .app = app, .graph = &app.graph, .window = t.window orelse app.active_window, .view = t.view };
        t.f(t.ctx, &cx);
        app.wantFrame();
    }
}

/// How `reveal` shows a change.
pub const Reveal = struct {
    /// Where the circle grows from, in window coordinates; by default where the pointer is,
    /// or the window's center when it is outside.
    from: ?[2]f32 = null,
    ms: f32 = 500,
    ease: anim.Easing = .cubic(0.22, 1, 0.36, 1),
};

/// Reveals the changes of the next frame in an expanding circle: `app.reveal(.{});
/// app.setTheme(t);`. With reduced motion, the changes are displayed immediately.
pub fn reveal(app: *App, r: Reveal) void {
    app.last_reveal = r;
    app.reveals +%= 1;
    app.wantFrame();
}

pub const WindowOptions = @import("run.zig").Options;

/// A window `openWindow` asked for, waiting for the loop.
pub const Opening = struct {
    root: core.Id,
    opts: WindowOptions,
    /// The title, owned until the window opens.
    title: [:0]u8,
};

/// Opens a window with a new view of type `T`, initialized with `value`. The app exits when its
/// last window is closed.
pub fn openWindow(app: *App, comptime T: type, value: T, opts: WindowOptions) error{OutOfMemory}!View(T) {
    const v = try app.view(T, value);
    errdefer app.release(v);
    const title = try app.gpa.dupeSentinel(u8, opts.title, 0);
    errdefer app.gpa.free(title);
    try app.opening.append(app.gpa, .{ .root = v.id, .opts = opts, .title = title });
    app.wantFrame();
    return v;
}

/// Closes all windows and exits after the current handler returns. If the `on_close_requested`
/// callback of any window returns false, all windows remain open.
pub fn quit(app: *App) void {
    app.quitting = true;
    app.wantFrame();
}

/// Replaces the app's menus. On macOS they are displayed in the system menu bar. On other platforms
/// they are displayed by `kit.menuBar`.
pub fn setMenus(app: *App, menus: []const Menus.Menu) error{OutOfMemory}!void {
    try app.menus.setBar(menus);
    app.views_version +%= 1;
    app.wantFrame();
}

/// Displays an icon in the system tray, replacing the current one. Null removes it.
pub fn setTray(app: *App, tray: ?Menus.Tray) error{OutOfMemory}!void {
    try app.menus.setTray(tray);
    app.wantFrame();
}

/// Displays a system notification.
pub fn showNotification(app: *App, n: Menus.Notification) error{OutOfMemory}!void {
    try app.menus.notify(n);
    app.wantFrame();
}

pub fn clipboardText(app: *const App, gpa: std.mem.Allocator) error{ Clipboard, OutOfMemory }![]u8 {
    const cb = app.clipboard orelse return error.Clipboard;
    return cb.get(cb.ctx, gpa);
}

pub fn setClipboardText(app: *const App, text_val: []const u8) error{ Clipboard, OutOfMemory }!void {
    const cb = app.clipboard orelse return error.Clipboard;
    return cb.set(cb.ctx, app.gpa, text_val);
}

pub fn nextWindowId(app: *App) u64 {
    const id = app.next_window_id;
    app.next_window_id += 1;
    return id;
}

/// Claims `id` for window `wid` if unowned or already owned by `wid`; false if another open
/// window owns it.
pub fn tryClaimView(app: *App, id: core.Id, wid: u64) bool {
    const slot = app.views.get(id) orelse return true;
    const node = slot.*;
    if (node.owner_window != 0 and node.owner_window != wid) return false;
    node.owner_window = wid;
    return true;
}

/// Claims `id` for window `wid`; a view another open window shows is a bug in the app.
pub fn claimView(app: *App, id: core.Id, wid: u64) void {
    if (!app.tryClaimView(id, wid)) std.debug.panic(
        "View({s}) is already shown in another window: give each window its own view and share state through signals",
        .{app.views.get(id).?.*.name},
    );
}

/// Releases window `wid`'s claim on every view it owned, marking their trees dirty so no
/// future window reads computed styles from the closing window's freed style arena.
pub fn releaseWindowViews(app: *App, wid: u64) void {
    var it = app.views.iterator();
    while (it.next()) |id| {
        const slot = app.views.get(id) orelse continue;
        const node = slot.*;
        if (node.owner_window == wid) {
            node.owner_window = 0;
            if (node.root != null) {
                node.dirty = true;
                app.views_version +%= 1;
            }
        }
    }
}

/// Enables or disables reduced motion. When enabled, transitions and animations skip to their final
/// state. In a browser, the user's setting applies until this is called.
pub fn setReducedMotion(app: *App, on: bool) void {
    app.motion_chosen = true;
    app.reduced_motion = on;
    app.wantFrame();
}

/// What the system asks for: `run` calls it.
pub fn setSystemReducedMotion(app: *App, on: bool) void {
    if (app.motion_chosen or app.reduced_motion == on) return;
    app.reduced_motion = on;
    app.wantFrame();
}

/// Asks every window for a new frame.
pub fn requestFrame(app: *App) void {
    app.wantFrame();
    app.views_version +%= 1;
}

/// A new frame in every window, with the views as they are.
/// Hands images that loaded to their entries, waiting for those still loading when `wait`,
/// and renders again the views that showed them; whether any landed.
pub fn landImages(app: *App, wait: bool) bool {
    const landed = if (wait) app.images.finish() else app.images.collect();
    app.images.trim(app.now_ms);
    if (app.images.reloaded) {
        var it = app.views.iterator();
        while (it.next()) |id| if (app.views.get(id)) |n| {
            n.*.dirty = true;
        };
        app.images.reloaded = false;
    } else for (app.images.woken.items) |id| if (app.views.get(id)) |n| {
        n.*.dirty = true;
    };
    app.images.woken.clearRetainingCapacity();
    if (!landed) return false;
    app.views_version +%= 1;
    app.wantFrame();
    return true;
}

pub fn wantFrame(app: *App) void {
    app.frames +%= 1;
}

pub fn typeId(comptime T: type) usize {
    const Tag = struct {
        var id: u8 = 0;
        comptime {
            _ = T;
        }
    };
    return @intFromPtr(&Tag.id);
}

pub fn GlobalError(comptime T: type) type {
    if (!@hasDecl(T, "init")) return error{OutOfMemory};
    const RT = @typeInfo(@TypeOf(T.init)).@"fn".return_type.?;
    return switch (@typeInfo(RT)) {
        .error_union => |eu| error{OutOfMemory} || eu.error_set,
        else => error{OutOfMemory},
    };
}

/// Returns the app's shared instance of `T`. On first use it is created with `T.init(app)`, or from
/// its field defaults if `T` has no `init`. It is released with the app: `deinit(self, app)` is
/// called if present, then its `Signal` and `Derived` fields are released.
pub fn global(app: *App, comptime T: type) GlobalError(T)!*T {
    const key = typeId(T);
    if (app.globals.get(key)) |g| return @ptrCast(@alignCast(g.ptr));
    const ptr = try app.gpa.create(T);
    ptr.* = if (@hasDecl(T, "init")) switch (@typeInfo(@typeInfo(@TypeOf(T.init)).@"fn".return_type.?)) {
        .error_union => T.init(app) catch |err| {
            app.gpa.destroy(ptr);
            return err;
        },
        else => T.init(app),
    } else .{};
    // Room is made after `init`, which may itself make other globals.
    app.globals.put(app.gpa, key, .{ .ptr = ptr, .destroy = destroyer(T) }) catch |err| {
        destroyer(T)(app, ptr);
        return err;
    };
    return ptr;
}

pub fn destroyer(comptime T: type) *const fn (*App, *anyopaque) void {
    return struct {
        fn f(a: *App, p: *anyopaque) void {
            const t: *T = @ptrCast(@alignCast(p));
            if (@hasDecl(T, "deinit")) t.deinit(a);
            reactive.release(&a.graph, t);
            a.gpa.destroy(t);
        }
    }.f;
}

/// A watcher made by `watch`; stop it with `unwatch`.
pub const Watch = struct { id: core.Id };

/// Calls `f(ctx, old, new)` when the value of `source`, a `*Signal(T)` or `*Derived(T)`, changes.
/// Calls are made after the events of a frame are handled and before it renders. `f` is not called
/// with the initial value.
pub fn watch(app: *App, source: anytype, ctx: anytype, comptime f: fn (@TypeOf(ctx), Value(@TypeOf(source)), Value(@TypeOf(source))) void) error{OutOfMemory}!Watch {
    const T = Value(@TypeOf(source));
    const W = struct {
        source: @TypeOf(source),
        ctx: @TypeOf(ctx),
        last: T = undefined,
        node: core.Id = .none,

        fn read(w: *@This(), g: *reactive.Graph) error{OutOfMemory}!T {
            const prev = g.begin(w.node);
            const v = w.source.get(g);
            try g.end(prev);
            return v;
        }

        fn run(p: *anyopaque, g: *reactive.Graph, _: core.Id) error{OutOfMemory}!void {
            const w: *@This() = @ptrCast(@alignCast(p));
            const v = try w.read(g);
            if (reactive.same(T, w.last, v)) return;
            const old = w.last;
            w.last = v;
            f(w.ctx, old, v);
        }

        fn destroy(a: *App, p: *anyopaque) void {
            const w: *@This() = @ptrCast(@alignCast(p));
            a.graph.remove(w.node);
            a.gpa.destroy(w);
        }
    };
    const w = try app.gpa.create(W);
    errdefer app.gpa.destroy(w);
    w.* = .{ .source = source, .ctx = ctx };
    w.node = try app.graph.observer(w, W.run);
    errdefer app.graph.remove(w.node);
    w.last = try w.read(&app.graph);
    const ctx_addr: usize = switch (@typeInfo(@TypeOf(ctx))) {
        .pointer => |p| if (p.size == .one) @intFromPtr(ctx) else 0,
        else => 0,
    };
    return .{ .id = try app.watchers.insert(app.gpa, .{ .ptr = w, .ctx_addr = ctx_addr, .destroy = W.destroy }) };
}

fn Value(comptime S: type) type {
    return @FieldType(@typeInfo(S).pointer.child, "value");
}

pub fn unwatch(app: *App, w: Watch) void {
    const o = app.watchers.remove(w.id) orelse return;
    o.destroy(app, o.ptr);
}

/// Drops watchers whose `ctx` lies in `[start, start + len)`: a view's state, when released.
pub fn unwatchWithin(app: *App, start: usize, len: usize) void {
    if (len == 0) return;
    var it = app.watchers.iterator();
    while (it.next()) |id| {
        const w = app.watchers.get(id) orelse continue;
        if (w.ctx_addr >= start and w.ctx_addr - start < len) app.unwatch(.{ .id = id });
    }
}

/// A handle to a view of type `T`. It becomes invalid when the view is released.
pub fn View(comptime T: type) type {
    return struct {
        id: core.Id,

        /// Returns the view, or null if it was released.
        pub fn get(self: @This(), app: *App) ?*T {
            const n = app.views.get(self.id) orelse return null;
            if (n.*.gone) return null;
            return @ptrCast(@alignCast(n.*.ptr));
        }

        /// Returns an element that displays the view. A view can be displayed in one window at a
        /// time.
        pub fn element(self: @This(), cx: *RenderCx) *Element {
            if (cx.app.active_window) |w| cx.app.claimView(self.id, w.id);
            return ui.viewElement(cx, .none, @backingInt(self.id));
        }

        /// Returns an element that displays the view and sets its `props` field. The view renders
        /// again if the value changed.
        pub fn withProps(self: @This(), cx: *RenderCx, props: @FieldType(T, "props")) *Element {
            const n = (cx.app.views.get(self.id) orelse return self.element(cx)).*;
            const v: *T = @ptrCast(@alignCast(n.ptr));
            if (!reactive.same(@TypeOf(props), v.props, props)) {
                v.props = props;
                n.dirty = true;
                cx.app.views_version +%= 1;
            }
            return self.element(cx);
        }

        /// Schedules the view to render again on the next frame.
        pub fn notify(self: @This(), app: *App) void {
            const n = app.views.get(self.id) orelse return;
            n.*.dirty = true;
            app.wantFrame();
            app.views_version +%= 1;
        }
    };
}

pub const WindowActions = struct { minimize: bool = true, maximize: bool = true, close: bool = true };

/// Creates a view from `value`. `mounted(self, cx: *EventCx)`, if present, is called once before
/// the first render. The app takes ownership of `value`: on release, or if creation fails,
/// `deinit(self, app)` is called if present, and its `Signal` and `Derived` fields are released.
pub fn view(app: *App, comptime T: type, value: T) error{OutOfMemory}!View(T) {
    const gpa = app.gpa;
    var made = value;
    const ptr = gpa.create(T) catch |err| {
        if (@hasDecl(T, "deinit")) made.deinit(app);
        reactive.release(&app.graph, &made);
        return err;
    };
    ptr.* = made;
    errdefer destroyer(T)(app, ptr);
    const node = try gpa.create(views_mod.Node);
    errdefer gpa.destroy(node);
    const memory = try views_mod.Memory.create(gpa);
    errdefer memory.retire(app);
    node.* = .{
        .app = app,
        .ptr = ptr,
        .name = @typeName(T),
        .size = @sizeOf(T),
        .memory = memory,
        .render = struct {
            fn f(p: *anyopaque, cx: *RenderCx) *Element {
                return T.render(@ptrCast(@alignCast(p)), cx);
            }
        }.f,
        .destroy = destroyer(T),
        .mount = if (@hasDecl(T, "mounted")) struct {
            fn f(p: *anyopaque, cx: *EventCx) void {
                binding.heed(cx.app, T.mounted(@ptrCast(@alignCast(p)), cx));
            }
        }.f else null,
    };
    node.node = try app.graph.observer(node, views_mod.Node.run);
    errdefer app.graph.remove(node.node);
    const id = try app.views.insert(gpa, node);
    memory.view = id;
    app.wantFrame();
    app.views_version +%= 1;
    return .{ .id = id };
}

pub const releaseId = views_mod.releaseId;
pub const rootOf = views_mod.rootOf;
pub const shownRoot = views_mod.shownRoot;
pub const viewIn = views_mod.viewIn;
pub const innerOf = views_mod.innerOf;
pub const viewResolver = views_mod.resolver;
pub const rest = views_mod.rest;
pub const freeReleased = views_mod.freeReleased;

/// Releases a view. Its `deinit` is called when the last frame that displays it, including exit
/// animations, is no longer shown. Views created with `App.view` must be released by the caller
/// after they are removed from the tree.
pub fn release(app: *App, v: anytype) void {
    app.releaseId(v.id);
}

const testing = std.testing;
const Headless = @import("Headless.zig");

const Swatch = struct {
    pub fn render(_: *Swatch, cx: *RenderCx) *Element {
        return ui.div(cx, .{ .style = .{ .width = .px(10), .height = .px(10), .color = .{ .token = @fromBackingInt(@intCast(0)) } } });
    }
};

test "a theme rewritten in place restyles views that did not render again" {
    var colors = [_]core.Color{.hex("#111111")};
    var theme: style.Theme = .{ .colors = &colors };
    const app = try App.create(testing.allocator, .{ .theme = &theme });
    defer app.destroy();
    const v = try app.view(Swatch, .{});
    var h: Headless = .init(app, v, .{ 100, 100 });
    defer h.deinit();
    try h.settle();
    try testing.expectEqual(core.Color.hex("#111111"), h.window.frame.hits.items[0].el.computed.color);

    colors[0] = .hex("#222222");
    app.setTheme(&theme);
    try h.settle();
    try testing.expectEqual(core.Color.hex("#222222"), h.window.frame.hits.items[0].el.computed.color);
}

/// Counts in the background: a job's result lands in the view that started it.
const Counting = struct {
    total: u64 = 0,
    landed: u32 = 0,

    const Sum = struct {
        upto: u64,
        result: u64 = 0,
        on_worker: bool = false,
        ui: std.Thread.Id,

        pub fn run(job: *Sum, _: std.Io) void {
            for (1..@intCast(job.upto + 1)) |i| job.result += i;
            job.on_worker = std.Thread.getCurrentId() != job.ui;
        }
    };

    fn clicked(self: *Counting, cx: *EventCx) void {
        cx.spawn(self, Sum{ .upto = 100, .ui = std.Thread.getCurrentId() }, summed) catch {};
    }

    fn summed(self: *Counting, cx: *EventCx, job: *Sum) void {
        self.total = if (job.on_worker != builtin.single_threaded) job.result else 0;
        self.landed += 1;
        cx.notify();
    }

    pub fn render(self: *Counting, cx: *RenderCx) *Element {
        return ui.div(cx, .{ .style = .{ .width = .px(100), .height = .px(40) }, .on_click = .on(cx, self, clicked, .{}) })
            .child(ui.text(cx, .{}, ui.fmt(cx, "{d}", .{self.total})));
    }
};

test "a job runs off the UI thread and lands in the view that started it" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Counting, .{});
    var h: Headless = .init(app, v, .{ 200, 100 });
    defer h.deinit();
    try h.settle();
    try h.click(20, 20);
    try h.finishTasks();
    const c = v.get(app).?;
    try testing.expectEqual(@as(u64, 5050), c.total);
    try testing.expectEqual(@as(u32, 1), c.landed);
    try h.finishTasks();
    try testing.expectEqual(@as(u32, 1), c.landed);
}

/// Opens an archive: the system dialog's answer lands in the view.
const Picking = struct {
    count: usize = 0,
    first: [64]u8 = undefined,
    first_len: usize = 0,
    unsupported: bool = false,

    fn clicked(self: *Picking, cx: *EventCx) void {
        cx.chooseFiles(self, .{ .filters = &.{.{ .name = "Archive", .extensions = "zip;tar" }} }, picked) catch |err| {
            self.unsupported = err == error.Unsupported;
        };
    }

    fn picked(self: *Picking, _: *EventCx, paths: []const []const u8) void {
        self.count = paths.len;
        if (paths.len > 0) {
            self.first_len = paths[0].len;
            @memcpy(self.first[0..paths[0].len], paths[0]);
        }
    }

    pub fn render(self: *Picking, cx: *RenderCx) *Element {
        return ui.div(cx, .{ .style = .{ .width = .px(100), .height = .px(40) }, .on_click = .on(cx, self, clicked, .{}) });
    }
};

/// Answers at once, with one file, if asked for archives.
const StubDialogs = struct {
    fn show(_: *anyopaque, _: std.mem.Allocator, _: ?*Window, d: platform.Platform.FileDialog, done: platform.Platform.FileDialogDone, done_ctx: *anyopaque) error{OutOfMemory}!void {
        const pattern = std.mem.span(d.filters[0].pattern);
        const paths = [_][*:0]const u8{"/tmp/notes.zip"};
        done(done_ctx, if (std.mem.eql(u8, pattern, "zip;tar")) &paths else &.{});
    }
};

test "a file dialog's answer lands in the view that asked, and none is unsupported" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Picking, .{});
    var h: Headless = .init(app, v, .{ 200, 100 });
    defer h.deinit();
    try h.settle();
    try h.click(20, 20);
    const p = v.get(app).?;
    try testing.expect(p.unsupported);

    var ctx: u8 = 0;
    app.dialogs = .{ .ctx = &ctx, .show = StubDialogs.show };
    try h.click(20, 20);
    try h.finishTasks();
    try testing.expectEqual(@as(usize, 1), p.count);
    try testing.expectEqualStrings("/tmp/notes.zip", p.first[0..p.first_len]);
}

test "answers and jobs asked for by a timer of no view land, unless their owner went with its view" {
    const Asks = struct {
        fn both(p: *Picking, cx: *EventCx) void {
            p.clicked(cx);
            cx.spawn(p, Counting.Sum{ .upto = 100, .ui = std.Thread.getCurrentId() }, summed) catch {};
        }
        fn summed(p: *Picking, _: *EventCx, job: *Counting.Sum) void {
            p.count += @intCast(job.result);
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    var ctx: u8 = 0;
    app.dialogs = .{ .ctx = &ctx, .show = StubDialogs.show };
    const v = try app.view(Picking, .{});
    const gone = try app.view(Picking, .{});
    var h: Headless = .init(app, v, .{ 200, 100 });
    defer h.deinit();
    try h.settle();
    const p = v.get(app).?;
    _ = try app.after(10, p, Asks.both);
    try h.advance(20);
    try h.finishTasks();
    try testing.expectEqual(@as(usize, 5051), p.count);

    _ = try app.after(10, gone.get(app).?, Asks.both);
    try h.advance(20);
    app.release(gone);
    try h.finishTasks();
}

test "the text cache's budget is the app's to set" {
    const app = try App.create(testing.allocator, .{ .text_cache = .{ .max = 100, .idle = 10 } });
    defer app.destroy();
    try testing.expectEqual(@as(usize, 100), app.texts.max_entries);
    try testing.expectEqual(@as(usize, 10), app.texts.idle_entries);
}

const Ticker = struct {
    count: reactive.Signal(u32) = .init(0),
    app: *App,

    fn step(self: *Ticker) void {
        self.count.set(self.app, self.count.peek() + 1);
        if (self.count.peek() < 3) _ = self.app.after(100, self, step) catch {};
    }

    pub fn render(self: *Ticker, cx: *RenderCx) *Element {
        return ui.div(cx, .{ .style = .{ .width = .px(10 * @as(f32, @floatFromInt(self.count.get(cx)))), .height = .px(10) } });
    }
};

test "timers run on time, repeat from their callback, and cancel" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Ticker, .{ .app = app });
    const t = v.get(app).?;
    var h: Headless = .init(app, v, .{ 100, 100 });
    defer h.deinit();
    try h.settle();
    _ = try app.after(50, t, Ticker.step);
    const dropped = try app.after(60, t, Ticker.step);
    app.cancel(dropped);
    try testing.expectEqual(@as(?i64, 50), app.nextTimer());
    try h.advance(40);
    try testing.expectEqual(@as(u32, 0), t.count.peek());
    try h.advance(10);
    try testing.expectEqual(@as(u32, 1), t.count.peek());
    try testing.expectEqual(@as(f32, 10), h.window.frame.hits.items[0].el.bounds.w);
    try h.advance(100);
    try h.advance(100);
    try testing.expectEqual(@as(u32, 3), t.count.peek());
    try h.advance(500);
    try testing.expectEqual(@as(u32, 3), t.count.peek());
    try testing.expectEqual(@as(?i64, null), app.nextTimer());
}

test "releasing a view drops the timers that would call into it" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const keep = try app.view(Ticker, .{ .app = app });
    const gone = try app.view(Ticker, .{ .app = app });
    _ = try app.after(50, keep.get(app).?, Ticker.step);
    // One on the view itself, one on a field inside it.
    _ = try app.after(50, gone.get(app).?, Ticker.step);
    const Field = struct {
        fn f(_: *reactive.Signal(u32)) void {}
    };
    _ = try app.after(50, &gone.get(app).?.count, Field.f);
    app.release(gone);
    try testing.expectEqual(@as(usize, 1), app.timers.items.len);
    app.runTimers(100);
    try testing.expectEqual(@as(u32, 1), keep.get(app).?.count.peek());
}

const Prefs = struct {
    theme: reactive.Signal(u8) = .init(0),
    seen: std.ArrayList([2]u8) = .empty,

    pub fn deinit(self: *Prefs, app: *App) void {
        self.seen.deinit(app.gpa);
    }

    fn saw(self: *Prefs, old: u8, new: u8) void {
        self.seen.append(testing.allocator, .{ old, new }) catch {};
    }
};

const Sessions = struct {
    prefs: *Prefs,

    pub fn init(app: *App) error{OutOfMemory}!Sessions {
        return .{ .prefs = try app.global(Prefs) };
    }
};

test "stores are made once on first use; watchers see each change once" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const s = try app.global(Sessions);
    const p = try app.global(Prefs);
    try testing.expectEqual(p, s.prefs);
    try testing.expectEqual(s, try app.global(Sessions));

    const w = try app.watch(&p.theme, p, Prefs.saw);
    try app.graph.flush();
    try testing.expectEqual(@as(usize, 0), p.seen.items.len);
    p.theme.set(app, 2);
    p.theme.set(app, 3);
    try app.graph.flush();
    try testing.expectEqualSlices([2]u8, &.{.{ 0, 3 }}, p.seen.items);
    p.theme.set(app, 3);
    try app.graph.flush();
    try testing.expectEqual(@as(usize, 1), p.seen.items.len);
    app.unwatch(w);
    p.theme.set(app, 4);
    try app.graph.flush();
    try testing.expectEqual(@as(usize, 1), p.seen.items.len);
}

test "watch followed immediately by signal write flushes without hanging" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const p = try app.global(Prefs);
    const w = try app.watch(&p.theme, p, Prefs.saw);
    defer app.unwatch(w);
    p.theme.set(app, 2);
    try app.graph.flush();
    try testing.expectEqualSlices([2]u8, &.{.{ 0, 2 }}, p.seen.items);
    p.theme.set(app, 5);
    try app.graph.flush();
    try testing.expectEqualSlices([2]u8, &.{ .{ 0, 2 }, .{ 2, 5 } }, p.seen.items);
}

test "default system font option initializes App without bundled fonts" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    try testing.expect(app.fonts.families.items.len >= 1);
}

test "App.global uses collision-free type ids and supports custom init error sets" {
    const GoodStore = struct {
        val: u32 = 42,
    };
    const FailingStore = struct {
        pub fn init(_: *App) error{ CustomFailure, OutOfMemory }!@This() {
            return error.CustomFailure;
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const g = try app.global(GoodStore);
    try testing.expectEqual(@as(u32, 42), g.val);
    try testing.expectError(error.CustomFailure, app.global(FailingStore));
}

const Blank = struct {
    pub fn render(_: *Blank, cx: *RenderCx) *Element {
        return ui.div(cx, .{});
    }
};

test "every window draws what the app asks for, and openWindow queues a window for the loop" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const a = try app.view(Blank, .{});
    const b = try app.view(Blank, .{});
    var ha: Headless = .init(app, a, .{ 200, 200 });
    defer ha.deinit();
    var hb: Headless = .init(app, b, .{ 300, 100 });
    defer hb.deinit();
    try ha.settle();
    try hb.settle();
    try testing.expect(!ha.window.needsFrame() and !hb.window.needsFrame());

    // One window drawing does not take the request from the other.
    app.requestFrame();
    try testing.expect(ha.window.needsFrame() and hb.window.needsFrame());
    try ha.settle();
    try testing.expect(hb.window.needsFrame());
    try hb.settle();

    // A reveal plays in each window; one opened after it does not play it.
    app.reveal(.{});
    try testing.expect(ha.window.wantsFreeze() and hb.window.wantsFreeze());
    const c = try app.view(Blank, .{});
    var hc: Headless = .init(app, c, .{ 100, 100 });
    defer hc.deinit();
    try testing.expect(!hc.window.wantsFreeze());

    var title_buf = "second".*;
    const d = try app.openWindow(Blank, .{}, .{ .title = &title_buf, .size = .{ 320, 240 } });
    title_buf[0] = 'X';
    try testing.expectEqual(@as(usize, 1), app.opening.items.len);
    try testing.expectEqualStrings("second", app.opening.items[0].title);
    try testing.expectEqual(d.id, app.opening.items[0].root);
}

test "an app's own colors change between light and dark" {
    const light: style.Theme = .{ .colors = &.{.hex("#111111")} };
    const dark: style.Theme = .{ .colors = &.{.hex("#eeeeee")} };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    app.setThemes(&light, &dark);
    var h: Headless = .init(app, try app.view(Swatch, .{}), .{ 100, 100 });
    defer h.deinit();
    try h.settle();
    try testing.expectEqual(core.Color.hex("#111111"), h.window.frame.hits.items[0].el.computed.color);
    app.setSystemTheme(.dark);
    try h.settle();
    try testing.expectEqual(core.Color.hex("#eeeeee"), h.window.frame.hits.items[0].el.computed.color);
    app.setScheme(.light);
    try h.settle();
    try testing.expectEqual(core.Color.hex("#111111"), h.window.frame.hits.items[0].el.computed.color);
}
test "EventCx exposes window, IME, theme reveal, and clipboard helpers without storing *App" {
    const MockClip = struct {
        buf: []u8 = &.{},
        gpa: std.mem.Allocator,

        fn get(ctx: *anyopaque, gpa: std.mem.Allocator) error{ Clipboard, OutOfMemory }![]u8 {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            return gpa.dupe(u8, self.buf);
        }
        fn set(ctx: *anyopaque, gpa: std.mem.Allocator, val: []const u8) error{ Clipboard, OutOfMemory }!void {
            const self: *@This() = @ptrCast(@alignCast(ctx));
            if (self.buf.len > 0) self.gpa.free(self.buf);
            self.buf = try gpa.dupe(u8, val);
        }
    };
    const V = struct {
        pasted: ?[]u8 = null,
        clicks: u32 = 0,

        pub fn deinit(self: *@This(), a: *App) void {
            if (self.pasted) |p| a.gpa.free(p);
        }

        fn trigger(self: *@This(), cx: *EventCx) void {
            self.clicks += 1;
            cx.setWindowTitle("Updated Title") catch {};
            cx.startTextInput();
            cx.setTextInputArea(.{ .x = 10, .y = 20, .w = 120, .h = 24, .cursor = 4 });
            cx.stopTextInput();
            cx.scrollToFocus();
            cx.reveal(.{});
            cx.setClipboardText("copied-text") catch {};
            if (self.pasted) |p| testing.allocator.free(p);
            self.pasted = cx.clipboardText(testing.allocator) catch null;
            cx.closeWindow();
        }

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{ .focus = .of("box"), .style = .{ .width = .px(80), .height = .px(40) }, .on_click = .on(cx, self, trigger, .{}) });
        }
    };

    var clip: MockClip = .{ .gpa = testing.allocator };
    defer if (clip.buf.len > 0) testing.allocator.free(clip.buf);
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    app.clipboard = .{ .ctx = &clip, .get = MockClip.get, .set = MockClip.set };

    const v = try app.view(V, .{});
    var h: Headless = .init(app, v, .{ 100, 100 });
    defer h.deinit();
    try h.settle();
    const reveals_before = app.reveals;

    try h.click(20, 20);
    const state = v.get(app).?;
    try testing.expectEqual(@as(u32, 1), state.clicks);
    try testing.expectEqualStrings("copied-text", state.pasted.?);
    try testing.expectEqualStrings("Updated Title", h.window.pending.title.?);
    try testing.expectEqual(@as(?bool, false), h.window.pending.text_input);
    try testing.expectEqual(@as(i32, 120), h.window.pending.text_input_area.?.w);
    try testing.expectEqual(@as(?input.Input.WindowAction, .close), h.window.pending.window_action);
    try testing.expectEqual(reveals_before + 1, app.reveals);
}

test "releasing a view automatically unwatches watchers targeting it or its fields" {
    const FieldState = struct { hits: u32 = 0 };
    const Observed = struct {
        self_hits: u32 = 0,
        field: FieldState = .{},

        fn onSelf(self: *@This(), _: u32, _: u32) void {
            self.self_hits += 1;
        }
        fn onField(f: *FieldState, _: u32, _: u32) void {
            f.hits += 1;
        }
        pub fn render(_: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{});
        }
    };

    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    var source: reactive.Signal(u32) = .init(0);
    defer source.deinit(&app.graph);

    var external: FieldState = .{};
    const v = try app.view(Observed, .{});
    const ptr = v.get(app).?;

    _ = try app.watch(&source, ptr, Observed.onSelf);
    _ = try app.watch(&source, &ptr.field, Observed.onField);
    const keep_watch = try app.watch(&source, &external, Observed.onField);
    try testing.expectEqual(@as(u32, 3), app.watchers.len);

    source.set(app, 1);
    try app.graph.flush();
    try testing.expectEqual(@as(u32, 1), ptr.self_hits);
    try testing.expectEqual(@as(u32, 1), ptr.field.hits);
    try testing.expectEqual(@as(u32, 1), external.hits);

    // Releasing the view automatically removes watchers scoped to `v` or `&v.field`, while
    // keeping unrelated watchers alive.
    app.release(v);
    try testing.expectEqual(@as(u32, 1), app.watchers.len);

    source.set(app, 2);
    try app.graph.flush();
    try testing.expectEqual(@as(u32, 2), external.hits);
    app.unwatch(keep_watch);
    try testing.expectEqual(@as(u32, 0), app.watchers.len);
}

test "releasing a zero-sized view does not overflow or cancel another zero-sized view's timers or watchers" {
    const Empty = struct {
        pub fn render(_: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{});
        }
        fn noopTimer(_: *@This()) void {}
        fn noopWatch(_: *@This(), _: u32, _: u32) void {}
    };
    comptime std.debug.assert(@sizeOf(Empty) == 0);

    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    var source: reactive.Signal(u32) = .init(0);
    defer source.deinit(&app.graph);

    const v1 = try app.view(Empty, .{});
    const v2 = try app.view(Empty, .{});
    const p2 = v2.get(app).?;

    const tid = try app.after(50, p2, Empty.noopTimer);
    const wid = try app.watch(&source, p2, Empty.noopWatch);

    // Zero-sized allocations share Zig's sentinel pointer address; releasing v1 must not
    // overflow `start + len` or touch v2's timer/watcher.
    app.release(v1);
    try testing.expectEqual(@as(usize, 1), app.timers.items.len);
    try testing.expectEqual(@as(u32, 1), app.watchers.len);

    app.cancel(tid);
    app.unwatch(wid);
    app.release(v2);
}

const Poller = struct {
    log: std.ArrayList(u8) = .empty,
    n: u32 = 0,
    renders: u32 = 0,

    pub fn deinit(self: *Poller, app: *App) void {
        self.log.deinit(app.gpa);
    }

    pub fn mounted(self: *Poller, cx: *EventCx) void {
        self.log.appendSlice(cx.app.gpa, "mounted ") catch {};
        _ = cx.after(50, self, poll) catch {};
    }

    fn poll(self: *Poller, cx: *EventCx) void {
        self.n += 1;
        if (self.n < 3) _ = cx.after(50, self, poll) catch {};
        cx.notify();
    }

    pub fn render(self: *Poller, cx: *RenderCx) *Element {
        self.log.appendSlice(cx.app.gpa, "render ") catch {};
        self.renders += 1;
        return ui.div(cx, .{}).child(ui.fmt(cx, "{d}", .{self.n}));
    }
};

test "a view is told once before it first renders, and its timers act for it" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Poller, .{});
    const p = v.get(app).?;
    try testing.expectEqual(@as(usize, 0), p.log.items.len);
    var h: Headless = .init(app, v, .{ 100, 100 });
    defer h.deinit();
    try h.settle();
    try testing.expectEqualStrings("mounted render ", p.log.items);
    for (0..5) |_| try h.advance(50);
    try testing.expectEqual(@as(u32, 3), p.n);
    try testing.expectEqualStrings("mounted render render render render ", p.log.items);
}

test "what follows the system's theme hears it change" {
    const Follows = struct {
        dark: ?bool = null,

        fn changed(self: *@This(), _: core.event.SystemTheme, to: core.event.SystemTheme) void {
            self.dark = to == .dark;
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    var f: Follows = .{};
    const w = try app.watch(&app.system_theme, &f, Follows.changed);
    defer app.unwatch(w);
    try app.graph.flush();
    try testing.expectEqual(null, f.dark);
    app.system_theme.set(app, .dark);
    try app.graph.flush();
    try testing.expectEqual(true, f.dark.?);
}

test "a handler asks its window for full screen, a size and to end the app" {
    const Player = struct {
        const button: style.Style = .{ .width = .px(100), .height = .px(40) };

        fn full(_: *@This(), cx: *EventCx) void {
            cx.toggleFullScreen();
            cx.resizeWindow(.{ 300, 200 });
            cx.setAlwaysOnTop(true);
        }

        fn leave(_: *@This(), cx: *EventCx) void {
            cx.quit();
        }

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{}).children(.{
                ui.div(cx, .{ .class = &.{&button}, .on_click = .on0(cx, self, full) }).child(if (cx.isFullScreen()) "Leave" else "Fill"),
                ui.div(cx, .{ .class = &.{&button}, .on_click = .on0(cx, self, leave) }).child("Quit"),
            });
        }
    };
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    var h: Headless = .init(app, try app.view(Player, .{}), .{ 200, 100 });
    defer h.deinit();
    try h.settle();
    try h.click(50, 20);
    try testing.expectEqual(true, h.window.pending.full_screen.?);
    try testing.expectEqual(true, h.window.pending.always_on_top.?);
    try testing.expectEqual([2]u32{ 300, 200 }, h.window.pending.size.?);
    // As the platform does once it is.
    h.window.pending.full_screen = null;
    h.window.setFullScreen(true);
    try h.settle();
    const seen = try h.dumpAlloc(testing.allocator);
    defer testing.allocator.free(seen);
    try testing.expect(std.mem.find(u8, seen, "Leave") != null);
    try h.click(50, 20);
    try testing.expectEqual(false, h.window.pending.full_screen.?);
    try testing.expect(!app.quitting);
    try h.click(50, 60);
    try testing.expect(app.quitting);
}
