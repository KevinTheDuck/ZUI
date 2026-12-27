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
const InnerWindows = @import("InnerWindows.zig");
const platform = @import("platform");
const image_mod = @import("image");
pub const Images = @import("Images.zig");
pub const Tasks = @import("Tasks.zig");
pub const Job = @import("Job.zig");
pub const Menus = @import("Menus.zig");
const ui = element.ui;
const Element = element.Element;

const App = @This();

gpa: std.mem.Allocator,
graph: reactive.Graph,
views: core.SlotMap(*ViewNode) = .empty,
fonts: text.Fonts,
/// Images by where they come from (see `image`).
images: Images,
/// Jobs running off the UI thread: see `spawn`.
tasks: Tasks,
/// In use by the render under way (`RenderCx.state`).
stand_ins: ?*StandIn = null,
texts: text.Cache = .{},
/// Default family when `Style.font` matches no registered or system family.
default_family: text.Fonts.FamilyId,
keymap: input.Keymap,
theme: *const style.Theme,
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
/// The colors styles take by name, in light and in dark: see `setColors`.
colors: struct { light: style.Colors, dark: style.Colors } = .{
    .light = .{
        .background = .hex("#f7f7f8"),
        .text = .hex("#1b1b1f"),
        .muted = .hex("#6b6b75"),
        .surface = .hex("#ffffff"),
        .border = .hex("#d4d4da"),
        .accent = .hex("#2f63d1"),
        .on_accent = .hex("#ffffff"),
        .danger = .hex("#c93636"),
        .success = .hex("#3fae6a"),
        .warning = .hex("#d99a2b"),
    },
    .dark = .{
        .background = .hex("#121215"),
        .text = .hex("#e8e8ea"),
        .muted = .hex("#9a9aa3"),
        .surface = .hex("#1d1d22"),
        .border = .hex("#34343c"),
        .accent = .hex("#4f7fe0"),
        .on_accent = .hex("#ffffff"),
        .danger = .hex("#d84a4a"),
        .success = .hex("#3fae6a"),
        .warning = .hex("#d99a2b"),
    },
},
/// `theme` with those colors, as they are now.
shown: style.Theme = .{},
/// The format of dates, times and numbers. `run` initializes the date order, clock and first day of
/// the week from the system unless `system_locale` is false. Names are in English unless changed.
locale: core.Locale = .{},
/// The time where the user is, from the system while `run` runs the app. Without it `now` is
/// always noon on 1 January 2026, so tests see the same day.
wall_clock: ?*const fn (at: ?i64) core.DateTime = null,
/// Asked for by `reveal`, for the next frame a window draws.
/// The last reveal asked for, and how many have been: each window plays the ones it has not.
last_reveal: Reveal = .{},
reveals: u64 = 0,
/// Callbacks waiting for their time, from `after`; `now_ms` is the latest time a window ticked.
timers: std.ArrayList(Timer) = .empty,
/// Views released and trees done leaving, each freed once the window that showed it has drawn
/// without it: until then that window's last frame points into it.
released: std.ArrayList(Released) = .empty,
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
        .fonts = fonts,
        .default_family = default_family,
        .keymap = .init(gpa),
        .images = .init(gpa),
        .tasks = tasks,
        .own_clipboard = .{ .gpa = gpa },
        .menus = .init(gpa),
        .theme = opts.theme,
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
    app.shown = app.theme.*;
    const colors = switch (appearanceOf(app.scheme.peek(), app.system_theme.peek())) {
        .light => app.colors.light,
        .dark => app.colors.dark,
    };
    inline for (comptime std.meta.tags(style.ColorName)) |name| {
        app.shown.named.set(name, style.Computed.resolveColor(@field(colors, @tagName(name)), .black, app.theme));
    }
    app.theme_version +%= 1;
    app.wantFrame();
}

/// Opens a window with `root` as its content. Returns after the last window is closed.
pub fn run(app: *App, root: anytype, opts: @import("run.zig").Options) !void {
    return @import("run.zig").run(app, root, opts);
}

pub fn setTheme(app: *App, theme: *const style.Theme) void {
    app.theme = theme;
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

fn afterFor(app: *App, window: ?*Window, view_id: core.Id, ms: i64, ctx: anytype, comptime f: anytype) error{OutOfMemory}!TimerId {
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
                    1 => cx.app.heed(f(c)),
                    2 => cx.app.heed(f(c, cx)),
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
fn cancelWithin(app: *App, start: usize, len: usize) void {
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
fn tryClaimView(app: *App, id: core.Id, wid: u64) bool {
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

fn typeId(comptime T: type) usize {
    const Tag = struct {
        var id: u8 = 0;
        comptime {
            _ = T;
        }
    };
    return @intFromPtr(&Tag.id);
}

fn GlobalError(comptime T: type) type {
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

fn destroyer(comptime T: type) *const fn (*App, *anyopaque) void {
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
fn unwatchWithin(app: *App, start: usize, len: usize) void {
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

/// The context passed to event and action handlers. Provides access to the app, the window that
/// dispatched the event and the view the handler is bound to.
pub const EventCx = struct {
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
    pub fn reveal(self: *const EventCx, r: Reveal) void {
        self.app.reveal(r);
    }

    /// Sets the color scheme: `cx.setScheme(.dark)`. See `App.setScheme`.
    pub fn setScheme(self: *const EventCx, to: Scheme) void {
        self.app.setScheme(to);
    }

    pub fn setTheme(self: *const EventCx, theme: *const style.Theme) void {
        self.app.setTheme(theme);
    }

    /// Calls `f(ctx)` or `f(ctx, cx)` after `ms` milliseconds: `cx.after(700, self, Setup.poll)`.
    /// See `App.after`.
    pub fn after(self: *const EventCx, ms: i64, ctx: anytype, comptime f: anytype) error{OutOfMemory}!TimerId {
        return self.app.afterFor(self.window, self.view, ms, ctx, f);
    }

    /// Opens `url` with its default application. Returns whether it succeeded.
    pub fn openUrl(self: *const EventCx, url: []const u8) bool {
        return self.app.openUrl(url);
    }

    /// Opens the system's file dialog, then calls `land` on the main thread with `owner` and the
    /// selected paths. The list is empty if the dialog was cancelled. `owner` must be the view of
    /// this handler. See `App.chooseFiles`.
    pub fn chooseFiles(self: *const EventCx, owner: anytype, opts: FileDialog, comptime land: fn (@TypeOf(owner), *EventCx, []const []const u8) void) error{ OutOfMemory, Unsupported }!void {
        return self.app.chooseFiles(self.window, self.view, owner, opts, land);
    }

    /// Runs `job` on a worker thread, then calls `land` on the main thread: `cx.spawn(self, Clone{
    /// .url = url }, Library.cloned)`. `owner` must be the view of this handler. Use `Job` to
    /// cancel a job or display its progress.
    pub fn spawn(self: *const EventCx, owner: anytype, job: anytype, comptime land: fn (@TypeOf(owner), *EventCx, *@TypeOf(job)) void) error{OutOfMemory}!void {
        return self.app.spawn(self.window, self.view, owner, job, land);
    }

    pub fn createView(self: *const EventCx, comptime T: type, value: T) error{OutOfMemory}!View(T) {
        return self.app.view(T, value);
    }

    /// Returns the image from `source` and starts loading it on first use.
    pub fn image(self: *const EventCx, source: image_mod.Source) *const image_mod.Entry {
        return self.app.images.get(source, self.app.now_ms);
    }

    pub fn global(self: *const EventCx, comptime T: type) GlobalError(T)!*T {
        return self.app.global(T);
    }

    pub fn openWindow(self: *const EventCx, comptime T: type, value: T, opts: WindowOptions) error{OutOfMemory}!View(T) {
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
};

/// Takes what a handler returned: nothing, or an error, which goes to `on_error` and the app
/// goes on.
fn heed(app: *App, result: anytype) void {
    if (@typeInfo(@TypeOf(result)) != .error_union) return result;
    result catch |err| if (app.on_error) |f| f(app, err) else std.log.err("a handler failed ({s})", .{@errorName(err)});
}

/// How `f` takes what a handler gives it: `(ptr, [*EventCx,] [event,] args...)`, the event
/// as `P` (`*MouseEvent`, `*const Save`).
fn Binding(comptime f: anytype, comptime P: type, comptime Args: type) type {
    const F = @TypeOf(f);
    const pt = @typeInfo(F).@"fn".param_types;
    const args_len = @typeInfo(Args).@"struct".field_names.len;
    const with_cx = pt.len > 1 and pt[1] == *EventCx;
    const at: usize = if (with_cx) 2 else 1;
    if (pt.len < at + args_len or pt.len > at + args_len + 1) @compileError(std.fmt.comptimePrint(
        "handler {s} does not match its {d} bound argument(s): a handler takes (self, [*EventCx,] [event,] arguments...), and .on(cx, self, handler, .{{ arguments }}) binds them",
        .{ @typeName(F), args_len },
    ));
    const with_event = pt.len == at + args_len + 1;
    if (with_event and pt[at] != P) @compileError(if (@typeInfo(pt[at].?) == .pointer)
        "handler " ++ @typeName(F) ++ " takes " ++ @typeName(pt[at].?) ++ ", but this event gives it " ++ @typeName(P)
    else
        "handler " ++ @typeName(F) ++ " takes a " ++ @typeName(pt[at].?) ++ " that is not bound: give its value in .on(cx, self, handler, .{value})");
    return struct {
        fn Bound(comptime Ptr: type) type {
            return struct {
                ptr: Ptr,
                app: *App,
                view: core.Id,
                args: Args,

                fn call(self: *const @This(), e: P) void {
                    // A handler kept past its render may outlive its view.
                    if (self.app.views.get(self.view) == null) return;
                    if (with_cx) {
                        var evcx: EventCx = .{ .app = self.app, .graph = &self.app.graph, .window = self.app.active_window, .view = self.view };
                        self.app.heed(if (with_event) @call(.auto, f, .{ self.ptr, &evcx, e } ++ self.args) else @call(.auto, f, .{ self.ptr, &evcx } ++ self.args));
                    } else self.app.heed(if (with_event) @call(.auto, f, .{ self.ptr, e } ++ self.args) else @call(.auto, f, .{self.ptr} ++ self.args));
                }
            };
        }
    };
}

/// The action type a handler takes: its `*const T` parameter.
fn ActionOf(comptime f: anytype) type {
    return Given(f) orelse @compileError("action handler " ++ @typeName(@TypeOf(f)) ++ " takes no `*const Action` after (ptr, [*EventCx])");
}

fn DropOf(comptime f: anytype) type {
    const D = Given(f) orelse void;
    if (D == void or @typeInfo(D) != .@"struct" or !@hasDecl(D, "Item")) @compileError("drop handler " ++ @typeName(@TypeOf(f)) ++ " takes no `*const Drop(T)` after (ptr, [*EventCx])");
    return D;
}

/// What the `*const` parameter of `f` after (ptr, [*EventCx]) points to.
fn Given(comptime f: anytype) ?type {
    const pt = @typeInfo(@TypeOf(f)).@"fn".param_types;
    const at: usize = if (pt.len > 1 and pt[1] == *EventCx) 2 else 1;
    if (pt.len > at) switch (@typeInfo(pt[at].?)) {
        .pointer => |p| if (p.size == .one and p.attrs.@"const") return p.child,
        else => {},
    };
    return null;
}

/// The context passed to `render`. Signals read with it subscribe the view, and elements created
/// with it are allocated in the arena of the view.
pub const RenderCx = struct {
    /// Signals cannot be set with it.
    pub const only_reads = {};

    app: *App,
    graph: *reactive.Graph,
    build: *ui.Build,
    view: core.Id,
    /// The view its handlers notify: itself, or for a list, the view that shows it.
    owner: core.Id,
    /// While nonzero, `state` with no key goes by the order of the calls since `scope` was
    /// set, apart from other scopes: rows of a list keep their own as rows come and go.
    scope: u64 = 0,

    /// What `Handler(E).on` calls: a handler for event `E` that calls `f` on `ptr` with
    /// `args`, copied into the view's arena. Only the values themselves: what a slice or
    /// pointer among them points to must last until the view renders again, as `ui.fmt`'s
    /// strings and the view's own fields do, and a local array does not.
    pub fn bindHandler(cx: *RenderCx, comptime E: type, ptr: anytype, comptime f: anytype, args: anytype) element.Handler(E) {
        const Bound = Binding(f, *E, @TypeOf(args)).Bound(@TypeOf(ptr));
        const S = struct {
            fn call(ctx: *anyopaque, e: *E) void {
                Bound.call(@ptrCast(@alignCast(ctx)), e);
            }
            fn ignore(_: *anyopaque, _: *E) void {}
        };
        const b = cx.build.arena.create(Bound) catch {
            cx.build.failed = true;
            return .{ .ctx = undefined, .f = S.ignore };
        };
        b.* = .{ .ptr = ptr, .app = cx.app, .view = cx.owner, .args = args };
        comptime std.debug.assert(@alignOf(Bound) <= element.Handler(E).max_align);
        return .{ .ctx = b, .f = S.call, .bound = @sizeOf(Bound) };
    }

    /// What `ActionHandler.on` calls: a handler for the action type `f` takes.
    pub fn bindAction(cx: *RenderCx, ptr: anytype, comptime f: anytype, args: anytype) element.ActionHandler {
        const T = ActionOf(f);
        const Bound = Binding(f, *const T, @TypeOf(args)).Bound(@TypeOf(ptr));
        const S = struct {
            fn call(ctx: *anyopaque, data: *const anyopaque) void {
                Bound.call(@ptrCast(@alignCast(ctx)), @ptrCast(@alignCast(data)));
            }
            fn ignore(_: *anyopaque, _: *const anyopaque) void {}
        };
        const b = cx.build.arena.create(Bound) catch {
            cx.build.failed = true;
            return .{ .id = .of(T), .ctx = undefined, .f = S.ignore };
        };
        b.* = .{ .ptr = ptr, .app = cx.app, .view = cx.owner, .args = args };
        return .{ .id = .of(T), .ctx = b, .f = S.call };
    }

    /// What `DropHandler.on` calls: a handler for the drops `f` takes.
    pub fn bindDrop(cx: *RenderCx, ptr: anytype, comptime f: anytype, args: anytype) element.dragging.DropHandler {
        const D = DropOf(f);
        const Bound = Binding(f, *const D, @TypeOf(args)).Bound(@TypeOf(ptr));
        const S = struct {
            fn call(ctx: *anyopaque, d: *const element.dragging.Dropping) void {
                const typed = d.as(D.Item);
                Bound.call(@ptrCast(@alignCast(ctx)), &typed);
            }
            fn ignore(_: *anyopaque, _: *const element.dragging.Dropping) void {}
        };
        const b = cx.build.arena.create(Bound) catch {
            cx.build.failed = true;
            return .{ .id = .of(D.Item), .ctx = undefined, .f = S.ignore };
        };
        b.* = .{ .ptr = ptr, .app = cx.app, .view = cx.owner, .args = args };
        return .{ .id = .of(D.Item), .ctx = b, .f = S.call };
    }

    /// As `mount`, for a child whose handlers act for this view (see `ViewNode.host`).
    pub fn mountHosted(cx: *RenderCx, key: Element.Key, comptime T: type, value: T) *Element {
        const el = cx.mount(key, T, value);
        if (el.kind == .view) if (cx.app.views.get(@fromBackingInt(el.data.view.id))) |n| {
            n.*.host = cx.owner;
        };
        return el;
    }

    /// How many times this view has rendered: a child given it as a prop renders with it.
    pub fn renders(cx: *const RenderCx) u64 {
        const n = cx.app.views.get(cx.view) orelse return 0;
        return n.*.mount_gen;
    }

    /// Returns a child view of type `T`, identified by `key`. The child is created from `value` on
    /// first use. On later renders it is reused and its `props` field is updated. It is released
    /// when a render does not mount it. Children mounted with the same key and type are
    /// distinguished by order.
    pub fn mount(cx: *RenderCx, key: Element.Key, comptime T: type, value: T) *Element {
        const parent = (cx.app.views.get(cx.view) orelse {
            cx.build.failed = true;
            return @constCast(ui.none);
        }).*;
        var mk: MountedKey = .{ .key = cx.scoped(key), .type_id = typeId(T) };
        while (parent.mounted.getPtr(mk)) |entry| : (mk.nth += 1) {
            if (entry.gen == parent.mount_gen) continue;
            if (cx.app.views.get(entry.id)) |child_ptr| {
                entry.gen = parent.mount_gen;
                const child_node = child_ptr.*;
                if (@hasField(T, "props")) {
                    const v: *T = @ptrCast(@alignCast(child_node.ptr));
                    const changed = !reactive.same(@FieldType(T, "props"), v.props, value.props);
                    // Taken even when alike: props may point into this render's memory, and
                    // the last render's goes with it.
                    v.props = value.props;
                    if (changed) {
                        child_node.dirty = true;
                        cx.app.views_version +%= 1;
                    }
                }
                return ui.viewElement(cx, mk.element(), @backingInt(entry.id));
            }
            _ = parent.mounted.remove(mk);
            break;
        }
        const v = cx.app.view(T, value) catch {
            cx.build.failed = true;
            return @constCast(ui.none);
        };
        parent.mounted.put(cx.app.gpa, mk, .{ .id = v.id, .gen = parent.mount_gen }) catch {
            cx.app.releaseId(v.id);
            cx.build.failed = true;
            return @constCast(ui.none);
        };
        return ui.viewElement(cx, mk.element(), @backingInt(v.id));
    }

    /// Returns the image from `source` and starts loading it on first use: `ui.image(cx, .{},
    /// cx.image(.{ .path = "cover.jpg" }))`. The `state` field of the result reports whether it is
    /// loaded.
    pub fn image(cx: *RenderCx, source: image_mod.Source) *const image_mod.Entry {
        return cx.app.images.getFor(source, cx.view, cx.app.now_ms);
    }

    /// `key` within the scope: each row of a list has its own of the keys its content uses.
    fn scoped(cx: *const RenderCx, key: Element.Key) Element.Key {
        if (cx.scope == 0 or key == .none) return key;
        return @fromBackingInt(std.hash.Wyhash.hash(cx.scope, std.mem.asBytes(&key)) & ~(@as(u64, 1) << 63) | 1);
    }

    /// Returns an instance of `T` that is preserved between renders of this view, for the internal
    /// state of a component. It is created from the field defaults of `T` on first use. It is
    /// released when a render does not request it, after calling `deinit(self, app)` if present.
    /// `key` distinguishes instances of the same type. With `.none`, instances are identified by
    /// order, which requires every render to request them in the same order.
    pub fn state(cx: *RenderCx, comptime T: type, key: Element.Key) *T {
        const node = (cx.app.views.get(cx.view) orelse return cx.standIn(T)).*;
        const k: Element.Key = if (key != .none) cx.scoped(key) else blk: {
            const nth = node.asked.next(cx.app.gpa, cx.scope, typeId(T), @returnAddress()) catch return cx.standIn(T);
            if (nth.moved) std.log.scoped(.zui).warn("a state of type {s} got another's place among those of its type: give those after a conditional one a key", .{@typeName(T)});
            break :blk @fromBackingInt(std.hash.Wyhash.hash(cx.scope, std.mem.asBytes(&nth.n)) | 1 << 63);
        };
        const sk: MountedKey = .{ .key = k, .type_id = typeId(T) };
        if (node.states.getPtr(sk)) |entry| {
            entry.gen = node.mount_gen;
            return @ptrCast(@alignCast(entry.ptr));
        }
        const ptr = cx.app.gpa.create(T) catch return cx.standIn(T);
        ptr.* = .{};
        node.states.put(cx.app.gpa, sk, .{ .ptr = ptr, .destroy = stateDestroyer(T), .gen = node.mount_gen }) catch {
            cx.app.gpa.destroy(ptr);
            return cx.standIn(T);
        };
        return ptr;
    }

    /// A `T` for the rest of a render that has no memory for one, which fails: `rootOf`
    /// releases it with what it came to hold.
    fn standIn(cx: *RenderCx, comptime T: type) *T {
        const S = struct {
            var value: T = .{};
            var link: StandIn = .{ .release = clear };

            fn clear(app: *App) void {
                endState(app, &value);
                value = .{};
            }
        };
        cx.build.failed = true;
        if (!S.link.used) {
            S.link.used = true;
            S.link.next = cx.app.stand_ins;
            cx.app.stand_ins = &S.link;
        }
        return &S.value;
    }

    /// Returns the size of the window in logical pixels and subscribes the view to changes.
    pub fn windowSize(cx: *RenderCx) [2]f32 {
        if (cx.app.innerOf(cx.app.active_window, cx.view)) |w| return w.inside.get(cx);
        return if (cx.app.active_window) |w| w.size_signal.get(cx) else .{ 0, 0 };
    }

    /// Returns the value being dragged in this window if its type is `T`, otherwise null. Use it to
    /// display a custom preview at the pointer, with `.drag_ghost = false` on the dragged element:
    ///
    ///   if (cx.dragged(CardRef)) |c| ui.div(cx, .{ .overlay = .{ .anchor = .pointer, .gap = 8 } }).child(...)
    pub fn dragged(cx: *RenderCx, comptime T: type) ?*const T {
        const w = cx.app.active_window orelse return null;
        _ = w.drags.get(cx);
        return if (w.input.dragging.item) |i| i.as(T) else null;
    }

    /// Returns whether the window is maximized, for custom title bars.
    pub fn isMaximized(cx: *RenderCx) bool {
        if (cx.app.innerOf(cx.app.active_window, cx.view)) |w| return w.maximized.get(cx);
        return if (cx.app.active_window) |w| w.maximized.get(cx) else false;
    }

    /// Returns which of the window's buttons have an effect: a page cannot be minimized or closed, for
    /// example. See `kit.windowButtons`.
    pub fn windowActions(cx: *RenderCx) WindowActions {
        if (cx.app.innerOf(cx.app.active_window, cx.view) != null) return .{ .minimize = false };
        return if (@import("platform").web) .{ .minimize = false, .maximize = false, .close = false } else .{};
    }

    pub fn isFullScreen(cx: *RenderCx) bool {
        return if (cx.app.active_window) |w| w.full_screen.get(cx) else false;
    }
};

pub const WindowActions = struct { minimize: bool = true, maximize: bool = true, close: bool = true };

const MountedKey = struct {
    key: Element.Key,
    type_id: usize,
    /// How many of the same came before it in the render.
    nth: u32 = 0,

    /// Its box's key, which siblings must not share.
    fn element(self: MountedKey) Element.Key {
        return if (self.key == .none or self.nth == 0) self.key else self.key.with(self.nth);
    }
};
const StateEntry = struct { ptr: *anyopaque, destroy: *const fn (*App, *anyopaque) void, gen: u64 };

fn stateDestroyer(comptime T: type) *const fn (*App, *anyopaque) void {
    return struct {
        fn f(a: *App, p: *anyopaque) void {
            const t: *T = @ptrCast(@alignCast(p));
            endState(a, t);
            a.gpa.destroy(t);
        }
    }.f;
}

/// Releases all a state holds, and what is under way for it.
fn endState(app: *App, state: anytype) void {
    const T = @TypeOf(state.*);
    if (@hasDecl(T, "deinit")) state.deinit(app);
    app.cancelWithin(@intFromPtr(state), @sizeOf(T));
    app.unwatchWithin(@intFromPtr(state), @sizeOf(T));
    reactive.release(&app.graph, state);
}

const MountedEntry = struct { id: core.Id, gen: u64 };

/// Where a view's tree lives. A render reuses it, unless leaving boxes hold it: then it
/// retires, freed once the last of them lets go.
const Memory = struct {
    arena: std.heap.ArenaAllocator,
    view: core.Id = .none,
    holds: u32 = 0,
    retired: bool = false,
    /// State the tree in it used and the view dropped while leaving boxes still showed it,
    /// freed with it: a scroll view's `Scroll` as the view fades out.
    deferred: std.ArrayList(StateEntry) = .empty,
    /// Views mounted in it that the view dropped meanwhile, released with it.
    dropped: std.ArrayList(core.Id) = .empty,

    fn create(gpa: std.mem.Allocator) error{OutOfMemory}!*Memory {
        const m = try gpa.create(Memory);
        m.* = .{ .arena = .init(gpa) };
        return m;
    }

    /// Frees it now, or once nothing holds it, with the state it kept.
    fn retire(m: *Memory, app: *App) void {
        if (m.holds > 0) {
            m.retired = true;
            return;
        }
        for (m.dropped.items) |id| app.releaseId(id);
        m.dropped.deinit(app.gpa);
        for (m.deferred.items) |e| e.destroy(app, e.ptr);
        m.deferred.deinit(app.gpa);
        m.arena.deinit();
        app.gpa.destroy(m);
    }
};

/// The states a view asks for without a key, each known by how many of its type came before it
/// in the render, or in its row of a list.
const Asked = struct {
    counts: std.AutoHashMapUnmanaged(struct { scope: u64, type_id: usize }, u32) = .empty,
    /// Who asked for each in the last render, in debug builds: one that another asks for next
    /// is not the one it was.
    by: if (checked) std.AutoHashMapUnmanaged(struct { scope: u64, type_id: usize, n: u32 }, Asker) else void = if (checked) .empty else {},
    render: u32 = 0,

    const checked = builtin.mode == .debug;
    const Asker = struct { from: usize, render: u32 };

    fn deinit(self: *Asked, gpa: std.mem.Allocator) void {
        self.counts.deinit(gpa);
        if (checked) self.by.deinit(gpa);
    }

    fn begin(self: *Asked) void {
        self.counts.clearRetainingCapacity();
        self.render +%= 1;
    }

    fn next(self: *Asked, gpa: std.mem.Allocator, scope: u64, type_id: usize, from: usize) error{OutOfMemory}!struct { n: u32, moved: bool } {
        const count = try self.counts.getOrPutValue(gpa, .{ .scope = scope, .type_id = type_id }, 0);
        const n = count.value_ptr.*;
        count.value_ptr.* += 1;
        // Rows come and go, and go by their own keys.
        if (!checked or scope != 0) return .{ .n = n, .moved = false };
        const was = try self.by.getOrPut(gpa, .{ .scope = scope, .type_id = type_id, .n = n });
        const moved = was.found_existing and was.value_ptr.render +% 1 == self.render and was.value_ptr.from != from;
        was.value_ptr.* = .{ .from = from, .render = self.render };
        return .{ .n = n, .moved = moved };
    }
};

const ViewNode = struct {
    app: *App,
    ptr: *anyopaque,
    /// The view's type, for messages.
    name: []const u8,
    /// The size of the view's state, so timers whose context lies in it go with it.
    size: usize,
    render: *const fn (ptr: *anyopaque, cx: *RenderCx) *Element,
    destroy: *const fn (app: *App, ptr: *anyopaque) void,
    /// Its `mounted`, until called.
    mount: ?*const fn (ptr: *anyopaque, cx: *EventCx) void = null,
    node: core.Id = .none,
    memory: *Memory,
    /// Leaving boxes that hold its trees, this one and any before it.
    holds: u32 = 0,
    /// Released, but kept while `holds`.
    gone: bool = false,
    /// No longer in its parent's tree: shown only by boxes that leave, as it last was.
    leaving: bool = false,
    root: ?*Element = null,
    dirty: bool = true,
    owner_window: u64 = 0,
    /// The view of the window it shows in that is drawn in another: see `InnerWindows`.
    inner: core.Id = .none,
    mounted: std.AutoHashMapUnmanaged(MountedKey, MountedEntry) = .empty,
    mount_gen: u64 = 0,
    states: std.AutoHashMapUnmanaged(MountedKey, StateEntry) = .empty,
    asked: Asked = .{},
    /// The view whose handlers its own stand for: a list's rows act for the view that shows
    /// the list, which renders the list again in turn.
    host: ?core.Id = null,

    fn run(ctx: *anyopaque, _: *reactive.Graph, _: core.Id) error{OutOfMemory}!void {
        const n: *ViewNode = @ptrCast(@alignCast(ctx));
        n.dirty = true;
        n.app.wantFrame();
        n.app.views_version +%= 1;
    }
};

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
    const node = try gpa.create(ViewNode);
    errdefer gpa.destroy(node);
    const memory = try Memory.create(gpa);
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
                heed(cx.app, T.mounted(@ptrCast(@alignCast(p)), cx));
            }
        }.f else null,
    };
    node.node = try app.graph.observer(node, ViewNode.run);
    errdefer app.graph.remove(node.node);
    const id = try app.views.insert(gpa, node);
    memory.view = id;
    app.wantFrame();
    app.views_version +%= 1;
    return .{ .id = id };
}

/// Releases a view. Its `deinit` is called when the last frame that displays it, including exit
/// animations, is no longer shown. Views created with `App.view` must be released by the caller
/// after they are removed from the tree.
pub fn release(app: *App, v: anytype) void {
    app.releaseId(v.id);
}

pub fn releaseId(app: *App, id: core.Id) void {
    {
        const node = (app.views.get(id) orelse return).*;
        if (node.holds > 0 and !app.closing) {
            if (!node.gone) app.leaveTree(node);
            node.gone = true;
            app.views_version +%= 1;
            return;
        }
    }
    const node = app.views.remove(id).?;
    var mounted = node.mounted;
    node.mounted = .empty;
    var mit = mounted.valueIterator();
    while (mit.next()) |e| app.releaseId(e.id);
    mounted.deinit(app.gpa);
    app.graph.remove(node.node);
    app.cancelWithin(@intFromPtr(node.ptr), node.size);
    app.unwatchWithin(@intFromPtr(node.ptr), node.size);
    const r: Released = .{ .window = node.owner_window, .memory = node.memory, .view = .{ .states = node.states, .ptr = node.ptr, .destroy = node.destroy } };
    node.asked.deinit(app.gpa);
    app.gpa.destroy(node);
    app.views_version +%= 1;
    app.freeLater(r);
}

/// Takes a view out of the app's life, with those mounted in it, while boxes that leave still
/// show them: nothing calls into them any more.
fn leaveTree(app: *App, node: *ViewNode) void {
    node.leaving = true;
    app.cancelWithin(@intFromPtr(node.ptr), node.size);
    app.unwatchWithin(@intFromPtr(node.ptr), node.size);
    var it = node.mounted.valueIterator();
    while (it.next()) |e| if (app.views.get(e.id)) |n| app.leaveTree(n.*);
}

/// What waits for a window to draw without it: a released view, or a tree of one done leaving.
const Released = struct {
    /// The window that showed it, 0 for none.
    window: u64,
    memory: *Memory,
    view: ?struct {
        states: std.AutoHashMapUnmanaged(MountedKey, StateEntry),
        ptr: *anyopaque,
        destroy: *const fn (app: *App, ptr: *anyopaque) void,
    } = null,

    fn free(r: Released, app: *App) void {
        if (r.view) |v| {
            var states = v.states;
            var sit = states.valueIterator();
            while (sit.next()) |e| e.destroy(app, e.ptr);
            states.deinit(app.gpa);
            v.destroy(app, v.ptr);
        }
        r.memory.retire(app);
    }
};

fn freeLater(app: *App, r: Released) void {
    if (app.closing or (r.window == 0 and app.busy == 0)) return r.free(app);
    app.released.append(app.gpa, r) catch r.free(app);
}

/// Frees what window `wid` showed before the frame it just drew, or before it closed; with 0,
/// what no window showed.
pub fn freeReleased(app: *App, wid: u64) void {
    var i: usize = 0;
    // One's `deinit` may release more, which joins the end.
    while (i < app.released.items.len) {
        const w = app.released.items[i].window;
        if (w == wid or w == 0) app.released.orderedRemove(i).free(app) else i += 1;
    }
}

/// Ends what `busy` counted.
pub fn rest(app: *App) void {
    app.busy -= 1;
    if (app.busy == 0) app.freeReleased(0);
}

/// The frame's hook for view elements.
pub fn viewResolver(app: *App) element.Frame.Views {
    return .{ .ctx = app, .f = resolve, .left = lastTree, .hold = hold, .invalidate = invalidate };
}

/// The last tree of a view that boxes that leave show.
fn lastTree(ctx: *anyopaque, id: u64) ?*Element {
    const app: *App = @ptrCast(@alignCast(ctx));
    const n = (app.views.get(@fromBackingInt(id)) orelse return null).*;
    return if (n.leaving) n.root else null;
}

fn invalidate(ctx: *anyopaque, id: u64) void {
    const app: *App = @ptrCast(@alignCast(ctx));
    const n = (app.views.get(@fromBackingInt(id)) orelse return).*;
    n.dirty = true;
    app.views_version +%= 1;
}

fn hold(ctx: *anyopaque, id: u64) ?element.Presence.Hold {
    const app: *App = @ptrCast(@alignCast(ctx));
    const node = (app.views.get(@fromBackingInt(id)) orelse return null).*;
    node.memory.holds += 1;
    node.holds += 1;
    return .{ .ptr = node.memory, .ctx = app, .drop = drop };
}

fn drop(ctx: *anyopaque, ptr: *anyopaque) void {
    const app: *App = @ptrCast(@alignCast(ctx));
    const m: *Memory = @ptrCast(@alignCast(ptr));
    m.holds -= 1;
    const node = if (app.views.get(m.view)) |n| n.* else null;
    if (m.holds == 0 and m.retired) app.freeLater(.{ .window = if (node) |n| n.owner_window else 0, .memory = m });
    const n = node orelse return;
    n.holds -= 1;
    if (n.holds == 0 and n.gone) app.releaseId(m.view);
}

fn resolve(ctx: *anyopaque, id: u64) element.Frame.Error!?*Element {
    const app: *App = @ptrCast(@alignCast(ctx));
    const view_id: core.Id = @fromBackingInt(id);
    if (app.active_window) |w| if (w.innerWindows()) |all| if (app.views.get(view_id)) |n| {
        const parent = app.views.get(@fromBackingInt(w.frame.view_now));
        n.*.inner = if (all.of(view_id) != null) view_id else if (parent) |p| p.*.inner else .none;
    };
    return app.rootOf(view_id);
}

/// An element that shows view `id`, for the tree of view `shown`.
pub fn viewIn(app: *App, shown: core.Id, id: core.Id) error{OutOfMemory}!*Element {
    const el = try app.views.get(shown).?.*.memory.arena.allocator().create(Element);
    el.* = .{ .kind = .view, .key = .of("inner windows"), .data = .{ .view = .{ .id = @backingInt(id) } } };
    return el;
}

/// The window view `id` shows in, where it is drawn in `window`.
fn innerOf(app: *App, window: ?*Window, id: core.Id) ?*InnerWindows.Inner {
    const all = (window orelse return null).innerWindows() orelse return null;
    return all.of((app.views.get(id) orelse return null).*.inner);
}

/// The tree a window of the view shows: one whose tree is another view, as one that returns a
/// list, shows that one's.
pub fn shownRoot(app: *App, id: core.Id) error{OutOfMemory}!?struct { view: core.Id, root: *Element } {
    var shown = id;
    while (true) {
        const root = try app.rootOf(shown) orelse return null;
        if (root.kind != .view) return .{ .view = shown, .root = root };
        shown = @fromBackingInt(root.data.view.id);
    }
}

/// What stands in for one type's states when there is no memory for them.
const StandIn = struct {
    release: *const fn (app: *App) void,
    used: bool = false,
    next: ?*StandIn = null,
};

fn releaseStandIns(app: *App) void {
    while (app.stand_ins) |s| {
        app.stand_ins = s.next;
        s.next = null;
        s.used = false;
        s.release(app);
    }
}

/// The view's tree, rendering it first if it changed.
pub fn rootOf(app: *App, id: core.Id) error{OutOfMemory}!?*Element {
    const node = (app.views.get(id) orelse return null).*;
    if (node.leaving) return null;
    if (app.active_window) |w| app.claimView(id, w.id);
    if (node.mount) |f| {
        node.mount = null;
        var cx: EventCx = .{ .app = app, .graph = &app.graph, .window = app.active_window, .view = node.host orelse id };
        f(node.ptr, &cx);
        // It may have released itself.
        if (app.views.get(id) == null or node.gone) return null;
    }
    if (node.dirty or node.root == null or app.graph.stale(node.node)) {
        // Leaving boxes of the last tree still show: it stays, with the state it points at.
        const leaving: ?*Memory = if (node.memory.holds > 0) node.memory else null;
        if (leaving) |old| {
            const fresh = try Memory.create(app.gpa);
            fresh.view = id;
            old.retire(app);
            node.memory = fresh;
        } else _ = node.memory.arena.reset(.retain_capacity);
        // The last tree is gone with its memory, until this render makes the next.
        node.root = null;
        node.mount_gen +%= 1;
        node.asked.begin();
        var b: ui.Build = .{ .arena = node.memory.arena.allocator(), .stack_top = if (builtin.mode == .debug) @frameAddress() else 0 };
        var cx: RenderCx = .{ .app = app, .graph = &app.graph, .build = &b, .view = id, .owner = node.host orelse id };
        const prev = app.graph.begin(node.node);
        const root = node.render(node.ptr, &cx);
        const ended = app.graph.end(prev);
        app.releaseStandIns();
        try ended;
        if (b.failed) {
            node.root = null;
            return error.OutOfMemory;
        }
        var mit = node.mounted.iterator();
        while (mit.next()) |kv| {
            if (kv.value_ptr.gen != node.mount_gen) {
                const child_id = kv.value_ptr.id;
                node.mounted.removeByPtr(kv.key_ptr);
                if (leaving) |old| if (app.views.get(child_id)) |child| {
                    if (old.dropped.append(app.gpa, child_id)) {
                        app.leaveTree(child.*);
                        continue;
                    } else |_| {}
                };
                app.releaseId(child_id);
            }
        }
        var sit = node.states.iterator();
        while (sit.next()) |kv| {
            if (kv.value_ptr.gen != node.mount_gen) {
                const e = kv.value_ptr.*;
                node.states.removeByPtr(kv.key_ptr);
                if (leaving) |old| {
                    old.deferred.append(app.gpa, e) catch e.destroy(app, e.ptr);
                } else e.destroy(app, e.ptr);
            }
        }
        node.root = root;
        node.dirty = false;
        app.views_version +%= 1;
    }
    return node.root;
}

const testing = std.testing;
const Headless = @import("Headless.zig");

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
        return ui.div(cx, .{}).child(ui.textf(cx, .{ .style = .{ .width = .px(20 + n), .font_size = .px(10) } }, "{d}", .{n}));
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

const Toasts = struct {
    /// Which of three toasts show, one bit each.
    shown: reactive.Signal(u8) = .init(0b111),
    /// A page shown in a parent that swaps pages out, then in.
    page: reactive.Signal(u8) = .init(0),

    const fade = [_]style.Style.Keyframe{
        .{ .at = 0, .style = .{ .opacity = 1 } },
        .{ .at = 1, .style = .{ .opacity = 0 } },
    };
    const leave: style.Style = .{ .animation = &.{.{ .keyframes = &fade, .ms = 100, .ease = .{ .easing = .linear }, .fill = .both }} };
    const toast: style.Style = .{ .width = .px(50), .height = .px(20) };

    pub fn render(self: *Toasts, cx: *RenderCx) *Element {
        const list = ui.col(cx, .{ .key = .of("list") });
        const bits = self.shown.get(cx);
        for (0..3) |i| if (bits & (@as(u8, 1) << @intCast(i)) != 0) {
            list.add(ui.div(cx, .{ .key = .of(i), .class = &.{&toast}, .leave = &leave, .focus = .of(i) }));
        };
        const pages = ui.div(cx, .{ .key = .of("pages"), .presence = .out_in });
        pages.add(ui.div(cx, .{ .key = .of(self.page.get(cx)), .class = &.{&toast}, .leave = &leave }));
        return ui.div(cx, .{}).child(list).child(pages);
    }
};

fn boxesUnder(h: *Headless, key: []const u8) []const *Element {
    const root = h.window.frame.hits.items[0].el;
    var it = root.iterator();
    while (it.next()) |c| if (c.key == Element.Key.of(key)) {
        return if (c.shown) |s| s.* else &.{};
    };
    return &.{};
}

fn childCount(h: *Headless, key: []const u8) usize {
    const root = h.window.frame.hits.items[0].el;
    var it = root.iterator();
    while (it.next()) |c| if (c.key == Element.Key.of(key)) {
        var n: usize = 0;
        var ci = c.iterator();
        while (ci.next()) |_| n += 1;
        return n;
    };
    return 0;
}

test "a dropped box with a leave style stays until its animation ends, and takes no input" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Toasts, .{});
    const t = v.get(app).?;
    var h: Headless = .init(app, v, .{ 100, 200 });
    defer h.deinit();
    try h.settle();
    try testing.expectEqual(@as(usize, 3), childCount(&h, "list"));

    t.shown.set(app, 0b101);
    try h.settle();
    const kept = boxesUnder(&h, "list");
    try testing.expectEqual(@as(usize, 3), kept.len);
    try testing.expectEqual(@as(f32, 20), kept[1].bounds.y);
    try testing.expect(!kept[1].computed.pointer_events);
    try testing.expectEqual(Element.Key.none, kept[1].focusKey());
    try testing.expect(kept[0].computed.pointer_events);
    try testing.expect(h.window.needsFrame());

    // While it leaves and nothing else changes, only what moves is styled.
    const motion = h.window.frame.passes.get(.motion);
    try h.advance(50);
    try testing.expectEqual(@as(f32, 0.5), boxesUnder(&h, "list")[1].computed.opacity);
    try testing.expect(h.window.frame.passes.get(.motion) > motion);
    try h.advance(60);
    try testing.expectEqual(@as(usize, 2), childCount(&h, "list"));
    try testing.expectEqual(@as(usize, 0), boxesUnder(&h, "list").len);
    try testing.expect(!h.window.needsFrame());

    // Back while leaving: the leave stops, and the box is shown once.
    t.shown.set(app, 0b100);
    try h.settle();
    try testing.expectEqual(@as(usize, 2), childCount(&h, "list"));
    t.shown.set(app, 0b101);
    try h.settle();
    try testing.expectEqual(@as(usize, 2), childCount(&h, "list"));
    try testing.expectEqual(@as(usize, 0), boxesUnder(&h, "list").len);
    try h.advance(200);
    try testing.expectEqual(@as(usize, 2), childCount(&h, "list"));
}

/// A view that notes its `deinit`, in `Gone.count`.
const Gone = struct {
    app: *App,
    ms: ?i64 = null,
    ticks: u32 = 0,
    scroll: element.Scroll = .{},
    leave: ?*const style.Style = null,
    var count: u32 = 0;

    pub fn deinit(_: *Gone, _: *App) void {
        count += 1;
    }

    pub fn render(self: *Gone, cx: *RenderCx) *Element {
        return ui.div(cx, .{ .key = .of("gone"), .leave = self.leave, .scroll = &self.scroll, .style = .{ .width = .px(30), .height = .px(10), .overflow_y = .auto } })
            .child(ui.div(cx, .{ .style = .{ .height = .px(50) } }));
    }

    fn again(self: *Gone) void {
        self.ticks += 1;
        _ = self.app.after(self.ms.?, self, again) catch {};
    }
};

test "a mounted view leaves with the box it is in, or by itself, and is released once gone" {
    const Holder = struct {
        app: *App,
        open: reactive.Signal(bool) = .init(true),
        /// Whether the view itself has the leave style, or the box around it.
        own: bool,

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            const list = ui.div(cx, .{ .key = .of("list") });
            const root = ui.div(cx, .{}).child(list);
            if (!self.open.get(cx)) return root;
            const child = cx.mount(.of("child"), Gone, .{ .app = self.app, .leave = if (self.own) &Toasts.leave else null });
            list.add(if (self.own) child else ui.div(cx, .{ .class = &.{&Toasts.toast}, .leave = &Toasts.leave }).child(child));
            return root;
        }
    };
    for ([_]bool{ false, true }) |own| {
        Gone.count = 0;
        const app = try App.create(testing.allocator, .{});
        defer app.destroy();
        const v = try app.view(Holder, .{ .app = app, .own = own });
        var h: Headless = .init(app, v, .{ 100, 200 });
        defer h.deinit();
        try h.settle();
        v.get(app).?.open.set(app, false);
        try h.settle();
        try h.advance(50);
        const kept = boxesUnder(&h, "list");
        try testing.expectEqual(@as(usize, 1), kept.len);
        // It still shows, at half, with what it was made of.
        try testing.expectEqual(@as(f32, 0.5), kept[0].computed.opacity);
        const shown = if (own) kept[0] else kept[0].first.?.data.view.resolved.?;
        try testing.expectEqual(@as(f32, 30), shown.bounds.w);
        try testing.expectEqual(@as(u32, 0), Gone.count);
        try h.advance(60);
        try testing.expectEqual(@as(usize, 0), childCount(&h, "list"));
        try testing.expectEqual(@as(u32, 1), Gone.count);
    }
}

test "a view released between frames is kept until the window that showed it draws again" {
    Gone.count = 0;
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const a = try app.view(Gone, .{ .app = app });
    const b = try app.view(Gone, .{ .app = app });
    var ha: Headless = .init(app, a, .{ 100, 100 });
    defer ha.deinit();
    var hb: Headless = .init(app, b, .{ 100, 100 });
    defer hb.deinit();
    try ha.settle();
    try hb.settle();
    app.release(a);
    try testing.expectEqual(null, a.get(app));
    // Another window's frame does not free what this one still shows.
    app.requestFrame();
    try hb.settle();
    try testing.expectEqual(@as(u32, 0), Gone.count);
    try ha.move(5, 5);
    try testing.expectEqual(@as(u32, 1), Gone.count);
    // Its frame forgot the tree: keys find nothing in it.
    try ha.press("escape tab");

    // One no window showed goes at once.
    app.release(try app.view(Gone, .{ .app = app }));
    try testing.expectEqual(@as(u32, 2), Gone.count);
}

test "a timer that schedules itself at once runs once a round" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Gone, .{ .app = app, .ms = 0 });
    const g = v.get(app).?;
    g.again();
    app.runTimers(0);
    try testing.expectEqual(@as(u32, 2), g.ticks);
    app.runTimers(0);
    try testing.expectEqual(@as(u32, 3), g.ticks);
}

test "a store's deinit may cancel timers, stop watchers and release views" {
    const Store = struct {
        n: reactive.Signal(u32) = .init(0),
        timer: TimerId = undefined,
        watched: Watch = undefined,
        held: View(Gone) = undefined,

        fn tick(_: *@This()) void {}
        fn seen(_: *@This(), _: u32, _: u32) void {}
        pub fn deinit(self: *@This(), a: *App) void {
            a.cancel(self.timer);
            a.unwatch(self.watched);
            a.release(self.held);
        }
    };
    Gone.count = 0;
    {
        const app = try App.create(testing.allocator, .{});
        defer app.destroy();
        const s = try app.global(Store);
        s.timer = try app.after(100, s, Store.tick);
        s.watched = try app.watch(&s.n, s, Store.seen);
        s.held = try app.view(Gone, .{ .app = app });
    }
    try testing.expectEqual(@as(u32, 1), Gone.count);
}

test "persistent child view survives leave animation and regains focus when re-shown" {
    const PersistentModal = struct {
        const box: style.Style = .{ .width = .px(80), .height = .px(40), .opacity = 1 };
        const btn: style.Style = .{ .width = .px(20), .height = .px(20) };
        pub fn render(_: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{
                .key = .of("modal"),
                .focus = .of("modal_focus"),
                .class = &.{&box},
                .leave = &Toasts.leave,
            }).child(ui.div(cx, .{ .focus = .of("modal_btn"), .class = &.{&btn} }));
        }
    };
    const Host = struct {
        show: reactive.Signal(bool) = .init(true),
        modal: View(PersistentModal),
        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{ .style = .{ .width = .px(100), .height = .px(100) } })
                .child(if (self.show.get(cx)) self.modal.element(cx) else null);
        }
    };

    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const modal = try app.view(PersistentModal, .{});
    const host = try app.view(Host, .{ .modal = modal });
    var h: Headless = .init(app, host, .{ 100, 100 });
    defer h.deinit();
    try h.settle();

    // Initially focusable.
    try h.press("tab");
    try testing.expectEqual(Element.Key.of("modal_focus"), h.window.input.focused);

    // Hide the persistent modal: plays leave animation inertly while preserving declared fields.
    host.get(app).?.show.set(app, false);
    try h.settle();
    try h.advance(50);
    try testing.expectEqual(@as(usize, 3), h.window.frame.hits.items.len);
    const leaving_el = h.window.frame.hits.items[1].el;
    try testing.expect(leaving_el.leaving);
    try testing.expectEqual(@as(f32, 0.5), leaving_el.computed.opacity);
    try testing.expect(!leaving_el.computed.pointer_events);
    try testing.expectEqual(@as(?u32, @as(u32, 0)), h.window.frame.hitTest(10, 10));
    h.window.input.blur();
    try h.press("tab");
    try testing.expectEqual(Element.Key.none, h.window.input.focused);

    // Finish leave animation, then re-show: original classes & focus keys work cleanly with no UAF.
    try h.advance(100);
    try testing.expectEqual(@as(usize, 1), h.window.frame.hits.items.len);
    host.get(app).?.show.set(app, true);
    try h.settle();
    try testing.expectEqual(@as(usize, 3), h.window.frame.hits.items.len);
    const shown_el = h.window.frame.hits.items[1].el;
    try testing.expect(!shown_el.leaving);
    try testing.expectEqual(@as(f32, 1), shown_el.computed.opacity);
    try testing.expectEqual(&PersistentModal.box, shown_el.class[0]);
    try testing.expectEqual(@as(usize, 1), shown_el.class.len);
    try h.press("tab");
    try testing.expectEqual(Element.Key.of("modal_focus"), h.window.input.focused);
    try h.press("tab");
    try testing.expectEqual(Element.Key.of("modal_btn"), h.window.input.focused);

    // Interrupt mid-leave by re-showing before completion: restores normal styling and focus.
    host.get(app).?.show.set(app, false);
    try h.settle();
    try h.advance(50);
    host.get(app).?.show.set(app, true);
    try h.settle();
    try testing.expectEqual(@as(usize, 3), h.window.frame.hits.items.len);
    try testing.expect(!h.window.frame.hits.items[1].el.leaving);
    try testing.expectEqual(@as(f32, 1), h.window.frame.hits.items[1].el.computed.opacity);
    h.window.input.blur();
    try h.press("tab");
    try testing.expectEqual(Element.Key.of("modal_focus"), h.window.input.focused);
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

test "an out_in parent shows its new child once the old one has left" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const v = try app.view(Toasts, .{});
    const t = v.get(app).?;
    var h: Headless = .init(app, v, .{ 100, 200 });
    defer h.deinit();
    try h.settle();
    t.page.set(app, 1);
    try h.settle();
    const during = boxesUnder(&h, "pages");
    try testing.expectEqual(@as(usize, 1), during.len);
    try testing.expectEqual(Element.Key.of(@as(u8, 0)), during[0].key);
    try h.advance(110);
    try testing.expectEqual(@as(usize, 1), childCount(&h, "pages"));
    try testing.expectEqual(@as(usize, 0), boxesUnder(&h, "pages").len);
    const pages = blk: {
        var it = h.window.frame.hits.items[0].el.iterator();
        _ = it.next();
        break :blk it.next().?;
    };
    try testing.expectEqual(Element.Key.of(@as(u8, 1)), pages.first.?.key);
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
            .style = .{ .display = .flex, .padding = .{ .left = .px(if (self.padded) 30 else 10), .right = .px(10) }, .border = .{ .width = .all(2) } },
            .on_resize = .on(cx, self, resized, .{}),
        });
        for (0..self.cells) |_| row.add(ui.div(cx, .{ .class = &.{&cell} }));
        return ui.div(cx, .{}).child(row);
    }
};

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
            .child(ui.textf(cx, .{}, "{d}", .{self.total}));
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

test "the text cache's budget is the app's to set" {
    const app = try App.create(testing.allocator, .{ .text_cache = .{ .max = 100, .idle = 10 } });
    defer app.destroy();
    try testing.expectEqual(@as(usize, 100), app.texts.max_entries);
    try testing.expectEqual(@as(usize, 10), app.texts.idle_entries);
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
        h.window.dirty = true;
        try h.settle();
        full.clearRetainingCapacity();
        try Board.fingerprint(&h, &full.writer);
        try testing.expectEqualStrings(full.written(), retained.written());
    }
    try testing.expect(f.passes.get(.retained) > 20);
    try testing.expect(f.passes.get(.motion) > 10);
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
                .{ .text = "boxed code", .background = .hex("#ff0000"), .box = .{ .padding = .{ 6, 1 }, .border = .hex("#00ff00"), .radius = .px(4) } },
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
            .child(ui.icon(cx, .{ .class = &.{&check} }, &check_icon, 24))
            .child(ui.icon(cx, .{ .class = &.{&ring}, .style = .{ .stroke_dashoffset = 100 * (1 - self.done.get(cx)) } }, &check_icon, 24));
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

test "default system font option initializes App without bundled fonts" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    try testing.expect(app.fonts.families.items.len >= 1);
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

test "every window draws what the app asks for, and openWindow queues a window for the loop" {
    const app = try App.create(testing.allocator, .{});
    defer app.destroy();
    const a = try app.view(Drawer, .{});
    const b = try app.view(Drawer, .{});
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
    const c = try app.view(Drawer, .{});
    var hc: Headless = .init(app, c, .{ 100, 100 });
    defer hc.deinit();
    try testing.expect(!hc.window.wantsFreeze());

    var title_buf = "second".*;
    const d = try app.openWindow(Drawer, .{}, .{ .title = &title_buf, .size = .{ 320, 240 } });
    title_buf[0] = 'X';
    try testing.expectEqual(@as(usize, 1), app.opening.items.len);
    try testing.expectEqualStrings("second", app.opening.items[0].title);
    try testing.expectEqual(d.id, app.opening.items[0].root);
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
                    ui.div(cx, .{ .key = .of("menu"), .overlay = .{ .gap = 4, .margin = 8 }, .style = menu, .on_dismiss = .on0(cx, self, dismiss), .on_mouse_down = .on0(cx, self, press) })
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
    try n.body.set(app.gpa, "a long line of words that cannot fit in two hundred pixels");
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

/// What a pointer and a caret meet: inputs, links, fixed boxes and overlays, some of them in
/// boxes that are turned, scaled or scrolled.
const Places = struct {
    tabbed: text.Field = .{},
    notes: text.Field = .{},
    link: u32 = 0,
    scroll: element.Scroll = .{},

    pub fn deinit(self: *Places, app: *App) void {
        self.tabbed.deinit(app.gpa);
        self.notes.deinit(app.gpa);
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
                ui.div(cx, .{ .key = .of("menu"), .overlay = .{ .anchor = .parent, .side = .bottom, .alignment = .start, .gap = 0 }, .style = .{ .width = .px(50), .height = .px(20) } }),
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
    try p.tabbed.set(app.gpa, "a\t\u{65e5}b");
    try p.notes.set(app.gpa, "several words that do not fit on one line of a narrow box");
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

test "a mounted view whose box would leave goes at once when what holds the box goes" {
    const Rowed = struct {
        app: *App,
        row: bool = true,
        inner: bool = true,
        /// Whether the view has a box that would leave too.
        own: bool,

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            const root = ui.div(cx, .{ .key = .of("list") });
            if (!self.row) return root;
            const row = ui.div(cx, .{ .key = .of("row") });
            _ = root.child(row);
            if (self.inner) _ = row.child(ui.div(cx, .{ .key = .of("box"), .class = &.{&Toasts.toast}, .leave = &Toasts.leave }).child(cx.mount(.of("child"), Gone, .{ .app = self.app, .leave = if (self.own) &Toasts.leave else null })));
            return root;
        }
    };
    // As a view of its own in another, which alone renders again.
    const Outer = struct {
        page: View(Rowed),

        pub fn render(self: *@This(), cx: *RenderCx) *Element {
            return ui.div(cx, .{}).child(ui.viewElement(cx, .of("page"), @backingInt(self.page.id)));
        }
    };
    for ([_][2]bool{ .{ false, false }, .{ true, false }, .{ false, true }, .{ true, true } }) |c| {
        const left_before, const own = c;
        Gone.count = 0;
        const app = try App.create(testing.allocator, .{});
        defer app.destroy();
        const v = try app.view(Rowed, .{ .app = app, .own = own });
        const p = v.get(app).?;
        const outer = try app.view(Outer, .{ .page = v });
        var h: Headless = .init(app, outer, .{ 100, 200 });
        defer h.deinit();
        try h.settle();
        if (left_before) {
            // One left by itself before, in its own time.
            p.inner = false;
            v.notify(app);
            try h.settle();
            try h.advance(500);
            try testing.expectEqual(@as(u32, 1), Gone.count);
            p.inner = true;
            v.notify(app);
            try h.settle();
            Gone.count = 0;
        }
        p.row = false;
        v.notify(app);
        try h.settle();
        try h.advance(500);
        try testing.expectEqual(@as(u32, 1), Gone.count);
    }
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
