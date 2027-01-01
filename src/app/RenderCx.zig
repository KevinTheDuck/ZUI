//! The context passed to `render`. Signals read with it subscribe the view, and elements created
//! with it are allocated in the arena of the view.

const std = @import("std");
const core = @import("core");
const element = @import("element");
const image_mod = @import("image");
const style = @import("style");
const reactive = @import("reactive");
const App = @import("App.zig");
const views = @import("views.zig");
const binding = @import("binding.zig");
const ui = element.ui;
const Element = element.Element;

const RenderCx = @This();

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
    return binding.bind(cx.app, cx.owner, cx.build.arena, E, ptr, f, args) catch {
        cx.build.failed = true;
        return .ignore;
    };
}

/// What `ActionHandler.on` calls: a handler for the action type `f` takes.
pub fn bindAction(cx: *RenderCx, ptr: anytype, comptime f: anytype, args: anytype) element.ActionHandler {
    const T = binding.ActionOf(f);
    const Bound = binding.Binding(f, *const T, @TypeOf(args)).Bound(@TypeOf(ptr));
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
    const D = binding.DropOf(f);
    const Bound = binding.Binding(f, *const D, @TypeOf(args)).Bound(@TypeOf(ptr));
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
    var mk: views.MountedKey = .{ .key = cx.scoped(key), .type_id = App.typeId(T) };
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
        const nth = node.asked.next(cx.app.gpa, cx.scope, App.typeId(T), @returnAddress()) catch return cx.standIn(T);
        if (nth.moved) std.log.scoped(.zui).warn("a state of type {s} got another's place among those of its type: give those after a conditional one a key", .{@typeName(T)});
        break :blk @fromBackingInt(std.hash.Wyhash.hash(cx.scope, std.mem.asBytes(&nth.n)) | 1 << 63);
    };
    const sk: views.MountedKey = .{ .key = k, .type_id = App.typeId(T) };
    if (node.states.getPtr(sk)) |entry| {
        entry.gen = node.mount_gen;
        return @ptrCast(@alignCast(entry.ptr));
    }
    const ptr = cx.app.gpa.create(T) catch return cx.standIn(T);
    ptr.* = .{};
    node.states.put(cx.app.gpa, sk, .{ .ptr = ptr, .destroy = views.stateDestroyer(T), .gen = node.mount_gen }) catch {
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
        var link: views.StandIn = .{ .release = clear };

        fn clear(app: *App) void {
            views.endState(app, &value);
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

/// Returns a length in logical pixels, for code that computes sizes: `cx.pixels(.rem(2))`. `em` is
/// `rem`, and a percentage is 0. Subscribes the view to what the length depends on.
pub fn pixels(cx: *RenderCx, len: style.Len) f32 {
    const c = switch (len) {
        .calc => |c| c,
        else => return 0,
    };
    if (c.d != 0 or c.token != null) _ = cx.app.themed.get(cx);
    const rem = if (c.em == 0 and c.rem == 0) 16 else if (cx.app.active_window) |w| w.rem_signal.get(cx) else 16;
    return style.Computed.pixels(len, rem, .{
        .theme = &cx.app.shown,
        .arena = cx.build.arena,
        .viewport = if (c.vw == 0 and c.vh == 0) .{ 0, 0 } else cx.windowSize(),
        .root_font_size = rem,
    });
}

/// Returns the value being dragged in this window if its type is `T`, otherwise null. Use it to
/// display a custom preview at the pointer, with `.drag_ghost = false` on the dragged element:
///
///   if (cx.dragged(CardRef)) |c| ui.div(cx, .{ .overlay = .{ .anchor = .pointer, .gap = .px(8) } }).child(...)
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
pub fn windowActions(cx: *RenderCx) App.WindowActions {
    if (cx.app.innerOf(cx.app.active_window, cx.view) != null) return .{ .minimize = false };
    return if (@import("platform").web) .{ .minimize = false, .maximize = false, .close = false } else .{};
}

pub fn isFullScreen(cx: *RenderCx) bool {
    return if (cx.app.active_window) |w| w.full_screen.get(cx) else false;
}
